;; title: culvert-registry
;; version: 1.0.0
;; summary: Comprehensive culvert infrastructure registry with geometry, condition tracking, and inspection management
;; description: This contract maintains a complete inventory of culverts with detailed specifications,
;;              condition assessments, maintenance history, and scheduled inspection intervals.

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-CULVERT-NOT-FOUND (err u101))
(define-constant ERR-CULVERT-EXISTS (err u102))
(define-constant ERR-INVALID-CONDITION (err u103))
(define-constant ERR-INVALID-DIMENSIONS (err u104))
(define-constant ERR-INVALID-INTERVAL (err u105))

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Data variables
(define-data-var culvert-id-nonce uint u0)
(define-data-var total-culverts uint u0)

;; Condition rating scale: 1 (Critical) to 5 (Excellent)
(define-constant MIN-CONDITION u1)
(define-constant MAX-CONDITION u5)

;; Material types
(define-constant MATERIAL-CONCRETE u1)
(define-constant MATERIAL-STEEL u2)
(define-constant MATERIAL-PLASTIC u3)
(define-constant MATERIAL-MASONRY u4)

;; Culvert registry data structure
(define-map culverts
  { culvert-id: uint }
  {
    owner: principal,
    latitude: int,
    longitude: int,
    diameter-cm: uint,
    length-meters: uint,
    material-type: uint,
    condition-rating: uint,
    upstream-catchment-area: uint,
    inspection-interval-days: uint,
    last-inspection-block: uint,
    installation-block: uint,
    is-active: bool
  }
)

;; Maintenance history tracking
(define-map maintenance-history
  { culvert-id: uint, maintenance-id: uint }
  {
    maintenance-type: (string-ascii 50),
    performed-by: principal,
    stacks-block-height: uint,
    condition-before: uint,
    condition-after: uint,
    notes: (string-ascii 200)
  }
)

;; Track maintenance count per culvert
(define-map culvert-maintenance-count
  { culvert-id: uint }
  { count: uint }
)

;; Authorized inspectors
(define-map authorized-inspectors
  { inspector: principal }
  { authorized: bool, registration-block: uint }
)

;; Public functions

;; Register a new culvert in the system
(define-public (register-culvert 
    (latitude int)
    (longitude int)
    (diameter-cm uint)
    (length-meters uint)
    (material-type uint)
    (condition-rating uint)
    (upstream-catchment-area uint)
    (inspection-interval-days uint))
  (let
    (
      (new-id (+ (var-get culvert-id-nonce) u1))
    )
    ;; Validate inputs
    (asserts! (and (> diameter-cm u0) (> length-meters u0)) ERR-INVALID-DIMENSIONS)
    (asserts! (and (>= condition-rating MIN-CONDITION) (<= condition-rating MAX-CONDITION)) ERR-INVALID-CONDITION)
    (asserts! (> inspection-interval-days u0) ERR-INVALID-INTERVAL)
    
    ;; Create culvert entry
    (map-set culverts
      { culvert-id: new-id }
      {
        owner: tx-sender,
        latitude: latitude,
        longitude: longitude,
        diameter-cm: diameter-cm,
        length-meters: length-meters,
        material-type: material-type,
        condition-rating: condition-rating,
        upstream-catchment-area: upstream-catchment-area,
        inspection-interval-days: inspection-interval-days,
        last-inspection-block: stacks-block-height,
        installation-block: stacks-block-height,
        is-active: true
      }
    )
    
    ;; Initialize maintenance count
    (map-set culvert-maintenance-count
      { culvert-id: new-id }
      { count: u0 }
    )
    
    ;; Update counters
    (var-set culvert-id-nonce new-id)
    (var-set total-culverts (+ (var-get total-culverts) u1))
    
    (ok new-id)
  )
)

;; Update culvert condition after inspection
(define-public (update-condition (culvert-id uint) (new-condition uint))
  (let
    (
      (culvert (unwrap! (map-get? culverts { culvert-id: culvert-id }) ERR-CULVERT-NOT-FOUND))
    )
    ;; Validate condition rating
    (asserts! (and (>= new-condition MIN-CONDITION) (<= new-condition MAX-CONDITION)) ERR-INVALID-CONDITION)
    
    ;; Check authorization (owner or authorized inspector)
    (asserts! (or 
      (is-eq tx-sender (get owner culvert))
      (is-authorized-inspector tx-sender)
      (is-eq tx-sender (var-get contract-owner)))
      ERR-NOT-AUTHORIZED)
    
    ;; Update condition and inspection timestamp
    (map-set culverts
      { culvert-id: culvert-id }
      (merge culvert { 
        condition-rating: new-condition,
        last-inspection-block: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Record maintenance activity
(define-public (record-maintenance
    (culvert-id uint)
    (maintenance-type (string-ascii 50))
    (condition-before uint)
    (condition-after uint)
    (notes (string-ascii 200)))
  (let
    (
      (culvert (unwrap! (map-get? culverts { culvert-id: culvert-id }) ERR-CULVERT-NOT-FOUND))
      (maintenance-count-data (unwrap! (map-get? culvert-maintenance-count { culvert-id: culvert-id }) ERR-CULVERT-NOT-FOUND))
      (new-maintenance-id (+ (get count maintenance-count-data) u1))
    )
    ;; Check authorization
    (asserts! (or 
      (is-eq tx-sender (get owner culvert))
      (is-authorized-inspector tx-sender)
      (is-eq tx-sender (var-get contract-owner)))
      ERR-NOT-AUTHORIZED)
    
    ;; Record maintenance entry
    (map-set maintenance-history
      { culvert-id: culvert-id, maintenance-id: new-maintenance-id }
      {
        maintenance-type: maintenance-type,
        performed-by: tx-sender,
        stacks-block-height: stacks-block-height,
        condition-before: condition-before,
        condition-after: condition-after,
        notes: notes
      }
    )
    
    ;; Update maintenance count
    (map-set culvert-maintenance-count
      { culvert-id: culvert-id }
      { count: new-maintenance-id }
    )
    
    ;; Update culvert condition
    (map-set culverts
      { culvert-id: culvert-id }
      (merge culvert { condition-rating: condition-after })
    )
    
    (ok new-maintenance-id)
  )
)

;; Deactivate a culvert (e.g., when removed or replaced)
(define-public (deactivate-culvert (culvert-id uint))
  (let
    (
      (culvert (unwrap! (map-get? culverts { culvert-id: culvert-id }) ERR-CULVERT-NOT-FOUND))
    )
    ;; Only owner or contract owner can deactivate
    (asserts! (or 
      (is-eq tx-sender (get owner culvert))
      (is-eq tx-sender (var-get contract-owner)))
      ERR-NOT-AUTHORIZED)
    
    (map-set culverts
      { culvert-id: culvert-id }
      (merge culvert { is-active: false })
    )
    
    (ok true)
  )
)

;; Add authorized inspector
(define-public (add-inspector (inspector principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (map-set authorized-inspectors
      { inspector: inspector }
      { authorized: true, registration-block: stacks-block-height }
    )
    (ok true)
  )
)

;; Remove authorized inspector
(define-public (remove-inspector (inspector principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (map-set authorized-inspectors
      { inspector: inspector }
      { authorized: false, registration-block: stacks-block-height }
    )
    (ok true)
  )
)

;; Transfer contract ownership
(define-public (transfer-ownership (new-owner principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (var-set contract-owner new-owner)
    (ok true)
  )
)

;; Read-only functions

;; Get culvert details
(define-read-only (get-culvert (culvert-id uint))
  (map-get? culverts { culvert-id: culvert-id })
)

;; Get maintenance history entry
(define-read-only (get-maintenance-record (culvert-id uint) (maintenance-id uint))
  (map-get? maintenance-history { culvert-id: culvert-id, maintenance-id: maintenance-id })
)

;; Get total maintenance count for a culvert
(define-read-only (get-maintenance-count (culvert-id uint))
  (default-to { count: u0 } (map-get? culvert-maintenance-count { culvert-id: culvert-id }))
)

;; Check if inspection is due
(define-read-only (is-inspection-due (culvert-id uint))
  (match (map-get? culverts { culvert-id: culvert-id })
    culvert
      (let
        (
          (blocks-since-inspection (- stacks-block-height (get last-inspection-block culvert)))
          (inspection-interval-blocks (* (get inspection-interval-days culvert) u144))
        )
        (>= blocks-since-inspection inspection-interval-blocks)
      )
    false
  )
)

;; Get total number of culverts
(define-read-only (get-total-culverts)
  (var-get total-culverts)
)

;; Check if inspector is authorized
(define-read-only (is-authorized-inspector (inspector principal))
  (default-to false
    (get authorized (map-get? authorized-inspectors { inspector: inspector }))
  )
)

;; Get contract owner
(define-read-only (get-contract-owner)
  (var-get contract-owner)
)

;; Check if culvert is active
(define-read-only (is-culvert-active (culvert-id uint))
  (default-to false
    (get is-active (map-get? culverts { culvert-id: culvert-id }))
  )
)

