;; title: siltation-and-flow-monitoring
;; version: 1.0.0
;; summary: Real-time telemetry monitoring system for culvert siltation and flow rate tracking
;; description: This contract processes sensor data to track turbidity, flow rates, and automatically
;;              triggers alerts when measurements exceed safety thresholds indicating blockage risks.

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INVALID-READING (err u201))
(define-constant ERR-SENSOR-NOT-FOUND (err u202))
(define-constant ERR-CULVERT-NOT-FOUND (err u203))
(define-constant ERR-ALERT-NOT-FOUND (err u204))
(define-constant ERR-INVALID-THRESHOLD (err u205))

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Data variables for system-wide monitoring
(define-data-var reading-id-nonce uint u0)
(define-data-var alert-id-nonce uint u0)
(define-data-var total-readings uint u0)
(define-data-var total-alerts uint u0)

;; Default threshold values (can be customized per culvert)
(define-constant DEFAULT-TURBIDITY-THRESHOLD u1000) ;; NTU units
(define-constant DEFAULT-FLOW-THRESHOLD u50) ;; percentage of capacity
(define-constant HIGH-TURBIDITY-THRESHOLD u2000)
(define-constant CRITICAL-FLOW-THRESHOLD u25)

;; Alert severity levels
(define-constant SEVERITY-INFO u1)
(define-constant SEVERITY-WARNING u2)
(define-constant SEVERITY-CRITICAL u3)

;; Sensor registration for each culvert
(define-map sensors
  { culvert-id: uint }
  {
    sensor-id: (string-ascii 50),
    installed-by: principal,
    installation-block: uint,
    is-active: bool,
    turbidity-threshold: uint,
    flow-threshold: uint,
    last-calibration-block: uint
  }
)

;; Telemetry readings storage
(define-map telemetry-readings
  { reading-id: uint }
  {
    culvert-id: uint,
    turbidity-ntu: uint,
    flow-rate-percent: uint,
    temperature-celsius: int,
    timestamp-block: uint,
    recorded-by: principal,
    sensor-id: (string-ascii 50)
  }
)

;; Alert records
(define-map alerts
  { alert-id: uint }
  {
    culvert-id: uint,
    alert-type: (string-ascii 50),
    severity: uint,
    triggered-block: uint,
    reading-id: uint,
    acknowledged: bool,
    acknowledged-by: (optional principal),
    resolved: bool,
    resolved-block: uint
  }
)

;; Track readings count per culvert
(define-map culvert-reading-count
  { culvert-id: uint }
  { count: uint }
)

;; Track active alerts per culvert
(define-map culvert-active-alerts
  { culvert-id: uint }
  { count: uint }
)

;; Historical trends (average values over time windows)
(define-map trend-data
  { culvert-id: uint, window-start-block: uint }
  {
    avg-turbidity: uint,
    avg-flow-rate: uint,
    reading-count: uint,
    max-turbidity: uint,
    min-flow-rate: uint
  }
)

;; Authorized data reporters (IoT sensors, monitoring stations)
(define-map authorized-reporters
  { reporter: principal }
  { authorized: bool, registration-block: uint }
)

;; Public functions

;; Register a sensor for a culvert
(define-public (register-sensor
    (culvert-id uint)
    (sensor-id (string-ascii 50))
    (turbidity-threshold uint)
    (flow-threshold uint))
  (begin
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (var-get contract-owner))
      (is-authorized-reporter tx-sender))
      ERR-NOT-AUTHORIZED)
    
    ;; Validate thresholds
    (asserts! (and (> turbidity-threshold u0) (> flow-threshold u0)) ERR-INVALID-THRESHOLD)
    
    ;; Register sensor
    (map-set sensors
      { culvert-id: culvert-id }
      {
        sensor-id: sensor-id,
        installed-by: tx-sender,
        installation-block: stacks-block-height,
        is-active: true,
        turbidity-threshold: turbidity-threshold,
        flow-threshold: flow-threshold,
        last-calibration-block: stacks-block-height
      }
    )
    
    ;; Initialize reading count
    (map-set culvert-reading-count
      { culvert-id: culvert-id }
      { count: u0 }
    )
    
    ;; Initialize alert count
    (map-set culvert-active-alerts
      { culvert-id: culvert-id }
      { count: u0 }
    )
    
    (ok true)
  )
)

;; Submit a telemetry reading
(define-public (submit-reading
    (culvert-id uint)
    (turbidity-ntu uint)
    (flow-rate-percent uint)
    (temperature-celsius int)
    (sensor-id (string-ascii 50)))
  (let
    (
      (new-reading-id (+ (var-get reading-id-nonce) u1))
      (sensor (unwrap! (map-get? sensors { culvert-id: culvert-id }) ERR-SENSOR-NOT-FOUND))
      (reading-count-data (default-to { count: u0 } (map-get? culvert-reading-count { culvert-id: culvert-id })))
    )
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (var-get contract-owner))
      (is-authorized-reporter tx-sender))
      ERR-NOT-AUTHORIZED)
    
    ;; Validate reading values
    (asserts! (<= flow-rate-percent u100) ERR-INVALID-READING)
    (asserts! (get is-active sensor) ERR-SENSOR-NOT-FOUND)
    
    ;; Store reading
    (map-set telemetry-readings
      { reading-id: new-reading-id }
      {
        culvert-id: culvert-id,
        turbidity-ntu: turbidity-ntu,
        flow-rate-percent: flow-rate-percent,
        temperature-celsius: temperature-celsius,
        timestamp-block: stacks-block-height,
        recorded-by: tx-sender,
        sensor-id: sensor-id
      }
    )
    
    ;; Update counters
    (var-set reading-id-nonce new-reading-id)
    (var-set total-readings (+ (var-get total-readings) u1))
    
    (map-set culvert-reading-count
      { culvert-id: culvert-id }
      { count: (+ (get count reading-count-data) u1) }
    )
    
    ;; Check thresholds and trigger alerts if needed
    (try! (check-and-create-alerts culvert-id new-reading-id turbidity-ntu flow-rate-percent))
    
    (ok new-reading-id)
  )
)

;; Acknowledge an alert
(define-public (acknowledge-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND))
    )
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (var-get contract-owner))
      (is-authorized-reporter tx-sender))
      ERR-NOT-AUTHORIZED)
    
    ;; Update alert
    (map-set alerts
      { alert-id: alert-id }
      (merge alert {
        acknowledged: true,
        acknowledged-by: (some tx-sender)
      })
    )
    
    (ok true)
  )
)

;; Resolve an alert
(define-public (resolve-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND))
      (active-alerts (default-to { count: u0 } (map-get? culvert-active-alerts { culvert-id: (get culvert-id alert) })))
    )
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (var-get contract-owner))
      (is-authorized-reporter tx-sender))
      ERR-NOT-AUTHORIZED)
    
    ;; Update alert
    (map-set alerts
      { alert-id: alert-id }
      (merge alert {
        resolved: true,
        resolved-block: stacks-block-height
      })
    )
    
    ;; Decrease active alert count
    (map-set culvert-active-alerts
      { culvert-id: (get culvert-id alert) }
      { count: (if (> (get count active-alerts) u0) (- (get count active-alerts) u1) u0) }
    )
    
    (ok true)
  )
)

;; Update sensor thresholds
(define-public (update-sensor-thresholds
    (culvert-id uint)
    (new-turbidity-threshold uint)
    (new-flow-threshold uint))
  (let
    (
      (sensor (unwrap! (map-get? sensors { culvert-id: culvert-id }) ERR-SENSOR-NOT-FOUND))
    )
    ;; Check authorization
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    
    ;; Validate thresholds
    (asserts! (and (> new-turbidity-threshold u0) (> new-flow-threshold u0)) ERR-INVALID-THRESHOLD)
    
    ;; Update sensor
    (map-set sensors
      { culvert-id: culvert-id }
      (merge sensor {
        turbidity-threshold: new-turbidity-threshold,
        flow-threshold: new-flow-threshold
      })
    )
    
    (ok true)
  )
)

;; Calibrate sensor
(define-public (calibrate-sensor (culvert-id uint))
  (let
    (
      (sensor (unwrap! (map-get? sensors { culvert-id: culvert-id }) ERR-SENSOR-NOT-FOUND))
    )
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (var-get contract-owner))
      (is-authorized-reporter tx-sender))
      ERR-NOT-AUTHORIZED)
    
    ;; Update calibration timestamp
    (map-set sensors
      { culvert-id: culvert-id }
      (merge sensor { last-calibration-block: stacks-block-height })
    )
    
    (ok true)
  )
)

;; Deactivate sensor
(define-public (deactivate-sensor (culvert-id uint))
  (let
    (
      (sensor (unwrap! (map-get? sensors { culvert-id: culvert-id }) ERR-SENSOR-NOT-FOUND))
    )
    ;; Check authorization
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    
    (map-set sensors
      { culvert-id: culvert-id }
      (merge sensor { is-active: false })
    )
    
    (ok true)
  )
)

;; Add authorized reporter
(define-public (add-reporter (reporter principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (map-set authorized-reporters
      { reporter: reporter }
      { authorized: true, registration-block: stacks-block-height }
    )
    (ok true)
  )
)

;; Remove authorized reporter
(define-public (remove-reporter (reporter principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (map-set authorized-reporters
      { reporter: reporter }
      { authorized: false, registration-block: stacks-block-height }
    )
    (ok true)
  )
)

;; Private functions

;; Check thresholds and create alerts if needed
(define-private (check-and-create-alerts
    (culvert-id uint)
    (reading-id uint)
    (turbidity uint)
    (flow-rate uint))
  (let
    (
      (sensor (unwrap! (map-get? sensors { culvert-id: culvert-id }) ERR-SENSOR-NOT-FOUND))
      (turbidity-exceeded (>= turbidity (get turbidity-threshold sensor)))
      (flow-low (< flow-rate (get flow-threshold sensor)))
      (active-alerts (default-to { count: u0 } (map-get? culvert-active-alerts { culvert-id: culvert-id })))
    )
    ;; Create turbidity alert if threshold exceeded
    (if turbidity-exceeded
      (begin
        (create-alert 
          culvert-id 
          reading-id 
          "High Turbidity Detected" 
          (if (>= turbidity HIGH-TURBIDITY-THRESHOLD) SEVERITY-CRITICAL SEVERITY-WARNING))
        true
      )
      true
    )
    
    ;; Create flow alert if threshold exceeded
    (if flow-low
      (begin
        (create-alert 
          culvert-id 
          reading-id 
          "Low Flow Rate Detected" 
          (if (<= flow-rate CRITICAL-FLOW-THRESHOLD) SEVERITY-CRITICAL SEVERITY-WARNING))
        true
      )
      true
    )
    
    (ok true)
  )
)

;; Create an alert record
(define-private (create-alert
    (culvert-id uint)
    (reading-id uint)
    (alert-type (string-ascii 50))
    (severity uint))
  (let
    (
      (new-alert-id (+ (var-get alert-id-nonce) u1))
      (active-alerts (default-to { count: u0 } (map-get? culvert-active-alerts { culvert-id: culvert-id })))
    )
    ;; Create alert
    (map-set alerts
      { alert-id: new-alert-id }
      {
        culvert-id: culvert-id,
        alert-type: alert-type,
        severity: severity,
        triggered-block: stacks-block-height,
        reading-id: reading-id,
        acknowledged: false,
        acknowledged-by: none,
        resolved: false,
        resolved-block: u0
      }
    )
    
    ;; Update counters
    (var-set alert-id-nonce new-alert-id)
    (var-set total-alerts (+ (var-get total-alerts) u1))
    
    (map-set culvert-active-alerts
      { culvert-id: culvert-id }
      { count: (+ (get count active-alerts) u1) }
    )
    
    new-alert-id
  )
)

;; Read-only functions

;; Get sensor information
(define-read-only (get-sensor (culvert-id uint))
  (map-get? sensors { culvert-id: culvert-id })
)

;; Get telemetry reading
(define-read-only (get-reading (reading-id uint))
  (map-get? telemetry-readings { reading-id: reading-id })
)

;; Get alert details
(define-read-only (get-alert (alert-id uint))
  (map-get? alerts { alert-id: alert-id })
)

;; Get reading count for a culvert
(define-read-only (get-reading-count (culvert-id uint))
  (default-to { count: u0 } (map-get? culvert-reading-count { culvert-id: culvert-id }))
)

;; Get active alert count for a culvert
(define-read-only (get-active-alerts (culvert-id uint))
  (default-to { count: u0 } (map-get? culvert-active-alerts { culvert-id: culvert-id }))
)

;; Check if reporter is authorized
(define-read-only (is-authorized-reporter (reporter principal))
  (default-to false
    (get authorized (map-get? authorized-reporters { reporter: reporter }))
  )
)

;; Get total readings count
(define-read-only (get-total-readings)
  (var-get total-readings)
)

;; Get total alerts count
(define-read-only (get-total-alerts)
  (var-get total-alerts)
)

;; Get contract owner
(define-read-only (get-contract-owner)
  (var-get contract-owner)
)

;; Check if sensor is active
(define-read-only (is-sensor-active (culvert-id uint))
  (default-to false
    (get is-active (map-get? sensors { culvert-id: culvert-id }))
  )
)

