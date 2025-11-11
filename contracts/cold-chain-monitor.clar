;; Decentralized Pharmaceutical Cold Chain Network
;; Cold Chain Monitor Contract
;; Records temperature data, validates storage conditions, triggers alerts, and manages quality certificates

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-shipment-not-found (err u102))
(define-constant err-invalid-temperature (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-certificate-not-found (err u106))
(define-constant err-already-certified (err u107))

;; Status constants
(define-constant status-in-transit u1)
(define-constant status-delivered u2)
(define-constant status-violated u3)
(define-constant status-certified u4)

;; Data Variables
(define-data-var shipment-nonce uint u0)
(define-data-var reading-nonce uint u0)
(define-data-var alert-nonce uint u0)
(define-data-var certificate-nonce uint u0)

;; Data Maps

;; Shipment registry
(define-map shipments
  { shipment-id: uint }
  {
    product-name: (string-ascii 100),
    batch-number: (string-ascii 50),
    origin: (string-ascii 100),
    destination: (string-ascii 100),
    min-temp: int,
    max-temp: int,
    shipper: principal,
    receiver: principal,
    status: uint,
    created-at: uint,
    delivered-at: (optional uint)
  }
)

;; Temperature readings
(define-map temperature-readings
  { reading-id: uint }
  {
    shipment-id: uint,
    temperature: int,
    location: (string-ascii 100),
    recorded-by: principal,
    timestamp: uint,
    is-valid: bool
  }
)

;; Alerts for temperature violations
(define-map alerts
  { alert-id: uint }
  {
    shipment-id: uint,
    reading-id: uint,
    violation-type: (string-ascii 50),
    severity: uint,
    resolved: bool,
    created-at: uint
  }
)

;; Quality certificates
(define-map certificates
  { certificate-id: uint }
  {
    shipment-id: uint,
    issued-by: principal,
    compliant: bool,
    notes: (string-ascii 200),
    issued-at: uint
  }
)

;; Authorized facilities
(define-map authorized-facilities
  { facility: principal }
  { authorized: bool }
)

;; Shipment reading count
(define-map shipment-reading-count
  { shipment-id: uint }
  { count: uint }
)

;; Public Functions

;; Register a new pharmaceutical shipment
(define-public (register-shipment
  (product-name (string-ascii 100))
  (batch-number (string-ascii 50))
  (origin (string-ascii 100))
  (destination (string-ascii 100))
  (min-temp int)
  (max-temp int)
  (receiver principal))
  (let
    (
      (shipment-id (+ (var-get shipment-nonce) u1))
    )
    (asserts! (is-authorized-facility tx-sender) err-not-authorized)
    (asserts! (< min-temp max-temp) err-invalid-temperature)
    
    (map-set shipments
      { shipment-id: shipment-id }
      {
        product-name: product-name,
        batch-number: batch-number,
        origin: origin,
        destination: destination,
        min-temp: min-temp,
        max-temp: max-temp,
        shipper: tx-sender,
        receiver: receiver,
        status: status-in-transit,
        created-at: stacks-block-height,
        delivered-at: none
      }
    )
    
    (var-set shipment-nonce shipment-id)
    (ok shipment-id)
  )
)

;; Record temperature reading
(define-public (record-temperature
  (shipment-id uint)
  (temperature int)
  (location (string-ascii 100)))
  (let
    (
      (reading-id (+ (var-get reading-nonce) u1))
      (shipment (unwrap! (map-get? shipments { shipment-id: shipment-id }) err-shipment-not-found))
      (min-temp (get min-temp shipment))
      (max-temp (get max-temp shipment))
      (is-valid (and (>= temperature min-temp) (<= temperature max-temp)))
    )
    (asserts! (is-authorized-facility tx-sender) err-not-authorized)
    (asserts! (is-eq (get status shipment) status-in-transit) err-invalid-status)
    
    ;; Store temperature reading
    (map-set temperature-readings
      { reading-id: reading-id }
      {
        shipment-id: shipment-id,
        temperature: temperature,
        location: location,
        recorded-by: tx-sender,
        timestamp: stacks-block-height,
        is-valid: is-valid
      }
    )
    
    ;; Update reading count
    (map-set shipment-reading-count
      { shipment-id: shipment-id }
      { count: (+ (get-reading-count shipment-id) u1) }
    )
    
    (var-set reading-nonce reading-id)
    
    ;; Create alert if temperature violation detected
    (if (not is-valid)
      (begin
        (unwrap-panic (create-alert shipment-id reading-id temperature min-temp max-temp))
        (map-set shipments
          { shipment-id: shipment-id }
          (merge shipment { status: status-violated })
        )
        (ok reading-id)
      )
      (ok reading-id)
    )
  )
)

;; Create alert for temperature violation
(define-private (create-alert
  (shipment-id uint)
  (reading-id uint)
  (temperature int)
  (min-temp int)
  (max-temp int))
  (let
    (
      (alert-id (+ (var-get alert-nonce) u1))
      (violation-type (if (< temperature min-temp) "BELOW_MINIMUM" "ABOVE_MAXIMUM"))
      (severity (calculate-severity temperature min-temp max-temp))
    )
    (map-set alerts
      { alert-id: alert-id }
      {
        shipment-id: shipment-id,
        reading-id: reading-id,
        violation-type: violation-type,
        severity: severity,
        resolved: false,
        created-at: stacks-block-height
      }
    )
    (var-set alert-nonce alert-id)
    (ok alert-id)
  )
)

;; Calculate violation severity (1-5 scale)
(define-private (calculate-severity (temperature int) (min-temp int) (max-temp int))
  (let
    (
      (below-diff (if (< temperature min-temp) (- min-temp temperature) 0))
      (above-diff (if (> temperature max-temp) (- temperature max-temp) 0))
      (max-diff (if (> below-diff above-diff) below-diff above-diff))
    )
    (if (> max-diff 10) u5
      (if (> max-diff 7) u4
        (if (> max-diff 5) u3
          (if (> max-diff 2) u2 u1)
        )
      )
    )
  )
)

;; Mark shipment as delivered
(define-public (mark-delivered (shipment-id uint))
  (let
    (
      (shipment (unwrap! (map-get? shipments { shipment-id: shipment-id }) err-shipment-not-found))
    )
    (asserts! (or (is-eq tx-sender (get receiver shipment)) (is-eq tx-sender contract-owner)) err-not-authorized)
    (asserts! (is-eq (get status shipment) status-in-transit) err-invalid-status)
    
    (map-set shipments
      { shipment-id: shipment-id }
      (merge shipment {
        status: status-delivered,
        delivered-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Issue quality certificate
(define-public (issue-certificate
  (shipment-id uint)
  (compliant bool)
  (notes (string-ascii 200)))
  (let
    (
      (certificate-id (+ (var-get certificate-nonce) u1))
      (shipment (unwrap! (map-get? shipments { shipment-id: shipment-id }) err-shipment-not-found))
    )
    (asserts! (is-authorized-facility tx-sender) err-not-authorized)
    (asserts! (is-eq (get status shipment) status-delivered) err-invalid-status)
    
    (map-set certificates
      { certificate-id: certificate-id }
      {
        shipment-id: shipment-id,
        issued-by: tx-sender,
        compliant: compliant,
        notes: notes,
        issued-at: stacks-block-height
      }
    )
    
    (if compliant
      (map-set shipments
        { shipment-id: shipment-id }
        (merge shipment { status: status-certified })
      )
      true
    )
    
    (var-set certificate-nonce certificate-id)
    (ok certificate-id)
  )
)

;; Resolve alert
(define-public (resolve-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? alerts { alert-id: alert-id }) err-certificate-not-found))
    )
    (asserts! (is-authorized-facility tx-sender) err-not-authorized)
    
    (map-set alerts
      { alert-id: alert-id }
      (merge alert { resolved: true })
    )
    (ok true)
  )
)

;; Authorize facility
(define-public (authorize-facility (facility principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-facilities
      { facility: facility }
      { authorized: true }
    )
    (ok true)
  )
)

;; Revoke facility authorization
(define-public (revoke-facility (facility principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-facilities
      { facility: facility }
      { authorized: false }
    )
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-shipment (shipment-id uint))
  (map-get? shipments { shipment-id: shipment-id })
)

(define-read-only (get-temperature-reading (reading-id uint))
  (map-get? temperature-readings { reading-id: reading-id })
)

(define-read-only (get-alert (alert-id uint))
  (map-get? alerts { alert-id: alert-id })
)

(define-read-only (get-certificate (certificate-id uint))
  (map-get? certificates { certificate-id: certificate-id })
)

(define-read-only (is-authorized-facility (facility principal))
  (default-to false (get authorized (map-get? authorized-facilities { facility: facility })))
)

(define-read-only (get-reading-count (shipment-id uint))
  (default-to u0 (get count (map-get? shipment-reading-count { shipment-id: shipment-id })))
)

(define-read-only (get-shipment-nonce)
  (var-get shipment-nonce)
)

(define-read-only (get-reading-nonce)
  (var-get reading-nonce)
)

(define-read-only (get-alert-nonce)
  (var-get alert-nonce)
)

(define-read-only (get-certificate-nonce)
  (var-get certificate-nonce)
)

;; title: cold-chain-monitor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

