;; Cosmic Ray Detection Network Contract
;; This contract manages a network of cosmic ray detectors and their measurements

;; Constants
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_DETECTOR (err u101))
(define-constant ERR_INVALID_MEASUREMENT (err u102))
(define-constant ERR_DETECTOR_EXISTS (err u103))
(define-constant ERR_DETECTOR_NOT_FOUND (err u104))
(define-constant MIN_ENERGY_THRESHOLD u100)
(define-constant MAX_ENERGY_THRESHOLD u10000000)
(define-constant REWARD_AMOUNT u1000)

;; Data structures
(define-map detectors
  { detector-id: uint }
  {
    station-name: (string-ascii 64),
    location: (string-ascii 128),
    altitude: uint,
    detector-type: (string-ascii 32),
    operator: principal,
    active: bool,
    installation-date: uint,
    last-calibration: uint
  }
)

(define-map cosmic-ray-measurements
  { measurement-id: uint }
  {
    detector-id: uint,
    timestamp: uint,
    energy-level: uint,
    flux-intensity: uint,
    particle-type: (string-ascii 16),
    zenith-angle: uint,
    azimuth-angle: uint,
    quality-score: uint,
    validated: bool
  }
)

(define-map detector-statistics
  { detector-id: uint }
  {
    total-measurements: uint,
    last-measurement: uint,
    average-energy: uint,
    max-energy: uint,
    uptime-percentage: uint
  }
)

(define-map operator-rewards
  { operator: principal }
  {
    total-rewards: uint,
    measurements-contributed: uint,
    quality-bonus: uint,
    last-reward: uint
  }
)

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var next-detector-id uint u1)
(define-data-var next-measurement-id uint u1)
(define-data-var total-active-detectors uint u0)
(define-data-var network-status (string-ascii 32) "operational")
(define-data-var min-quality-threshold uint u70)

;; Private functions
(define-private (is-valid-energy (energy uint))
  (and (>= energy MIN_ENERGY_THRESHOLD) (<= energy MAX_ENERGY_THRESHOLD))
)

(define-private (calculate-quality-score (energy uint) (flux uint))
  (let ((base-score u50))
    (+ base-score 
       (if (> energy u1000000) u30 u0)
       (if (> flux u100) u20 u0)
    )
  )
)

(define-private (update-detector-stats (detector-id uint) (energy uint))
  (let ((current-stats (default-to
    { total-measurements: u0, last-measurement: u0, average-energy: u0, max-energy: u0, uptime-percentage: u100 }
    (map-get? detector-statistics { detector-id: detector-id }))))
    (map-set detector-statistics
      { detector-id: detector-id }
      {
        total-measurements: (+ (get total-measurements current-stats) u1),
        last-measurement: block-height,
        average-energy: (/ (+ (* (get average-energy current-stats) (get total-measurements current-stats)) energy)
                          (+ (get total-measurements current-stats) u1)),
        max-energy: (if (> energy (get max-energy current-stats)) energy (get max-energy current-stats)),
        uptime-percentage: (get uptime-percentage current-stats)
      }
    )
  )
)

(define-private (reward-operator (operator principal) (quality uint))
  (let ((current-rewards (default-to
    { total-rewards: u0, measurements-contributed: u0, quality-bonus: u0, last-reward: u0 }
    (map-get? operator-rewards { operator: operator }))))
    (let ((quality-bonus (if (> quality u80) u500 u0)))
      (map-set operator-rewards
        { operator: operator }
        {
          total-rewards: (+ (get total-rewards current-rewards) REWARD_AMOUNT quality-bonus),
          measurements-contributed: (+ (get measurements-contributed current-rewards) u1),
          quality-bonus: (+ (get quality-bonus current-rewards) quality-bonus),
          last-reward: block-height
        }
      )
    )
  )
)

;; Public functions
(define-public (register-detector (station-name (string-ascii 64)) (location (string-ascii 128)) (altitude uint) (detector-type (string-ascii 32)))
  (let ((detector-id (var-get next-detector-id)))
    (asserts! (is-none (map-get? detectors { detector-id: detector-id })) ERR_DETECTOR_EXISTS)
    (map-set detectors
      { detector-id: detector-id }
      {
        station-name: station-name,
        location: location,
        altitude: altitude,
        detector-type: detector-type,
        operator: tx-sender,
        active: true,
        installation-date: block-height,
        last-calibration: block-height
      }
    )
    (var-set next-detector-id (+ detector-id u1))
    (var-set total-active-detectors (+ (var-get total-active-detectors) u1))
    (ok detector-id)
  )
)

(define-public (submit-measurement (detector-id uint) (energy-level uint) (flux-intensity uint) (particle-type (string-ascii 16)) (zenith-angle uint) (azimuth-angle uint))
  (let ((measurement-id (var-get next-measurement-id))
        (detector-info (unwrap! (map-get? detectors { detector-id: detector-id }) ERR_DETECTOR_NOT_FOUND)))
    (asserts! (get active detector-info) ERR_INVALID_DETECTOR)
    (asserts! (is-eq (get operator detector-info) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-valid-energy energy-level) ERR_INVALID_MEASUREMENT)
    (asserts! (and (<= zenith-angle u180) (<= azimuth-angle u360)) ERR_INVALID_MEASUREMENT)
    
    (let ((quality-score (calculate-quality-score energy-level flux-intensity)))
      (map-set cosmic-ray-measurements
        { measurement-id: measurement-id }
        {
          detector-id: detector-id,
          timestamp: block-height,
          energy-level: energy-level,
          flux-intensity: flux-intensity,
          particle-type: particle-type,
          zenith-angle: zenith-angle,
          azimuth-angle: azimuth-angle,
          quality-score: quality-score,
          validated: (>= quality-score (var-get min-quality-threshold))
        }
      )
      (update-detector-stats detector-id energy-level)
      (reward-operator tx-sender quality-score)
      (var-set next-measurement-id (+ measurement-id u1))
      (ok measurement-id)
    )
  )
)

(define-public (validate-measurement (measurement-id uint))
  (let ((measurement (unwrap! (map-get? cosmic-ray-measurements { measurement-id: measurement-id }) ERR_INVALID_MEASUREMENT)))
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
    (map-set cosmic-ray-measurements
      { measurement-id: measurement-id }
      (merge measurement { validated: true })
    )
    (ok true)
  )
)

(define-public (deactivate-detector (detector-id uint))
  (let ((detector-info (unwrap! (map-get? detectors { detector-id: detector-id }) ERR_DETECTOR_NOT_FOUND)))
    (asserts! (or (is-eq tx-sender (var-get contract-owner)) (is-eq tx-sender (get operator detector-info))) ERR_UNAUTHORIZED)
    (map-set detectors
      { detector-id: detector-id }
      (merge detector-info { active: false })
    )
    (var-set total-active-detectors (- (var-get total-active-detectors) u1))
    (ok true)
  )
)

(define-public (update-calibration (detector-id uint))
  (let ((detector-info (unwrap! (map-get? detectors { detector-id: detector-id }) ERR_DETECTOR_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get operator detector-info)) ERR_UNAUTHORIZED)
    (map-set detectors
      { detector-id: detector-id }
      (merge detector-info { last-calibration: block-height })
    )
    (ok true)
  )
)

(define-public (set-network-status (status (string-ascii 32)))
  (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
  (var-set network-status status)
  (ok true)
)

(define-public (set-quality-threshold (threshold uint))
  (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
  (asserts! (and (>= threshold u0) (<= threshold u100)) ERR_INVALID_MEASUREMENT)
  (var-set min-quality-threshold threshold)
  (ok true)
)

;; Read-only functions
(define-read-only (get-detector (detector-id uint))
  (map-get? detectors { detector-id: detector-id })
)

(define-read-only (get-measurement (measurement-id uint))
  (map-get? cosmic-ray-measurements { measurement-id: measurement-id })
)

(define-read-only (get-detector-stats (detector-id uint))
  (map-get? detector-statistics { detector-id: detector-id })
)

(define-read-only (get-operator-rewards (operator principal))
  (map-get? operator-rewards { operator: operator })
)

(define-read-only (get-network-info)
  {
    total-detectors: (- (var-get next-detector-id) u1),
    active-detectors: (var-get total-active-detectors),
    total-measurements: (- (var-get next-measurement-id) u1),
    network-status: (var-get network-status),
    quality-threshold: (var-get min-quality-threshold)
  }
)

(define-read-only (is-detector-active (detector-id uint))
  (match (map-get? detectors { detector-id: detector-id })
    detector-info (get active detector-info)
    false
  )
)

(define-read-only (get-contract-owner)
  (var-get contract-owner)
)