;; Aviation Radiation Monitoring Contract
;; This contract tracks radiation exposure for flight crews and passengers

;; Constants
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INVALID_FLIGHT (err u201))
(define-constant ERR_INVALID_EXPOSURE (err u202))
(define-constant ERR_FLIGHT_EXISTS (err u203))
(define-constant ERR_FLIGHT_NOT_FOUND (err u204))
(define-constant ERR_INVALID_PERSON (err u205))
(define-constant MAX_ANNUAL_DOSE_CREW u20000) ;; 20 mSv in microSv
(define-constant MAX_ANNUAL_DOSE_PASSENGER u1000) ;; 1 mSv in microSv
(define-constant ALERT_THRESHOLD u15000) ;; 15 mSv alert threshold
(define-constant SAFETY_REWARD u2000)

;; Data structures
(define-map flights
  { flight-id: uint }
  {
    flight-number: (string-ascii 16),
    airline: (string-ascii 32),
    departure: (string-ascii 32),
    destination: (string-ascii 32),
    altitude: uint,
    duration: uint,
    departure-time: uint,
    solar-activity-level: uint,
    route-type: (string-ascii 16)
  }
)

(define-map radiation-exposures
  { exposure-id: uint }
  {
    flight-id: uint,
    person-id: (string-ascii 64),
    person-type: (string-ascii 16), ;; "crew" or "passenger"
    dose-rate: uint, ;; microSv/hour
    total-dose: uint, ;; microSv
    measurement-time: uint,
    detector-location: (string-ascii 32),
    validated: bool
  }
)

(define-map person-radiation-records
  { person-id: (string-ascii 64) }
  {
    person-type: (string-ascii 16),
    total-annual-dose: uint,
    flight-hours: uint,
    last-flight: uint,
    alert-level: uint,
    medical-clearance: bool,
    registration-date: uint
  }
)

(define-map safety-alerts
  { alert-id: uint }
  {
    alert-type: (string-ascii 32),
    severity: uint,
    message: (string-ascii 256),
    timestamp: uint,
    affected-flights: uint,
    acknowledged: bool
  }
)

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var next-flight-id uint u1)
(define-data-var next-exposure-id uint u1)
(define-data-var next-alert-id uint u1)
(define-data-var monitoring-active bool true)
(define-data-var current-solar-activity uint u1) ;; 1-5 scale
(define-data-var total-flights-monitored uint u0)

;; Private functions
(define-private (is-valid-dose (dose uint))
  (and (>= dose u0) (<= dose u50000)) ;; Max 50 mSv reasonable limit
)

(define-private (calculate-safety-classification (avg-dose uint))
  (if (<= avg-dose u5000)
    "low"
    (if (<= avg-dose u15000)
      "moderate"
      "high"
    )
  )
)

(define-private (update-person-annual-dose (person-id (string-ascii 64)) (additional-dose uint))
  (let ((current-record (default-to
    { person-type: "passenger", total-annual-dose: u0, flight-hours: u0, last-flight: u0, 
      alert-level: u0, medical-clearance: true, registration-date: block-height }
    (map-get? person-radiation-records { person-id: person-id }))))
    (let ((new-annual-dose (+ (get total-annual-dose current-record) additional-dose)))
      (map-set person-radiation-records
        { person-id: person-id }
        (merge current-record {
          total-annual-dose: new-annual-dose,
          last-flight: block-height,
          alert-level: (if (> new-annual-dose ALERT_THRESHOLD) u3 
                        (if (> new-annual-dose u10000) u2 u1))
        })
      )
      new-annual-dose
    )
  )
)

(define-private (check-dose-limits (person-id (string-ascii 64)) (person-type (string-ascii 16)) (dose uint))
  (let ((limit (if (is-eq person-type "crew") MAX_ANNUAL_DOSE_CREW MAX_ANNUAL_DOSE_PASSENGER)))
    (<= dose limit)
  )
)

(define-private (issue-safety-alert (alert-type (string-ascii 32)) (severity uint) (message (string-ascii 256)))
  (let ((alert-id (var-get next-alert-id)))
    (map-set safety-alerts
      { alert-id: alert-id }
      {
        alert-type: alert-type,
        severity: severity,
        message: message,
        timestamp: block-height,
        affected-flights: u0,
        acknowledged: false
      }
    )
    (var-set next-alert-id (+ alert-id u1))
    alert-id
  )
)

;; Public functions
(define-public (register-flight (flight-number (string-ascii 16)) (airline (string-ascii 32)) (departure (string-ascii 32)) (destination (string-ascii 32)) (altitude uint) (duration uint) (route-type (string-ascii 16)))
  (let ((flight-id (var-get next-flight-id)))
    (map-set flights
      { flight-id: flight-id }
      {
        flight-number: flight-number,
        airline: airline,
        departure: departure,
        destination: destination,
        altitude: altitude,
        duration: duration,
        departure-time: block-height,
        solar-activity-level: (var-get current-solar-activity),
        route-type: route-type
      }
    )
    (var-set next-flight-id (+ flight-id u1))
    (var-set total-flights-monitored (+ (var-get total-flights-monitored) u1))
    (ok flight-id)
  )
)

(define-public (record-radiation-exposure (flight-id uint) (person-id (string-ascii 64)) (person-type (string-ascii 16)) (dose-rate uint) (total-dose uint) (detector-location (string-ascii 32)))
  (let ((exposure-id (var-get next-exposure-id))
        (flight-info (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND)))
    (asserts! (var-get monitoring-active) ERR_UNAUTHORIZED)
    (asserts! (is-valid-dose total-dose) ERR_INVALID_EXPOSURE)
    (asserts! (or (is-eq person-type "crew") (is-eq person-type "passenger")) ERR_INVALID_PERSON)
    
    (let ((new-annual-dose (update-person-annual-dose person-id total-dose)))
      (asserts! (check-dose-limits person-id person-type new-annual-dose) ERR_INVALID_EXPOSURE)
      
      (map-set radiation-exposures
        { exposure-id: exposure-id }
        {
          flight-id: flight-id,
          person-id: person-id,
          person-type: person-type,
          dose-rate: dose-rate,
          total-dose: total-dose,
          measurement-time: block-height,
          detector-location: detector-location,
          validated: false
        }
      )
      
      ;; Issue alert if dose is high
      (if (> total-dose ALERT_THRESHOLD)
        (issue-safety-alert "high-dose" u3 "High radiation dose detected")
        u0
      )
      
      (var-set next-exposure-id (+ exposure-id u1))
      (ok exposure-id)
    )
  )
)

(define-public (register-person (person-id (string-ascii 64)) (person-type (string-ascii 16)))
  (asserts! (or (is-eq person-type "crew") (is-eq person-type "passenger")) ERR_INVALID_PERSON)
  (asserts! (is-none (map-get? person-radiation-records { person-id: person-id })) ERR_INVALID_PERSON)
  (map-set person-radiation-records
    { person-id: person-id }
    {
      person-type: person-type,
      total-annual-dose: u0,
      flight-hours: u0,
      last-flight: u0,
      alert-level: u0,
      medical-clearance: true,
      registration-date: block-height
    }
  )
  (ok true)
)

(define-public (validate-exposure (exposure-id uint))
  (let ((exposure (unwrap! (map-get? radiation-exposures { exposure-id: exposure-id }) ERR_INVALID_EXPOSURE)))
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
    (map-set radiation-exposures
      { exposure-id: exposure-id }
      (merge exposure { validated: true })
    )
    (ok true)
  )
)

(define-public (acknowledge-alert (alert-id uint))
  (let ((alert (unwrap! (map-get? safety-alerts { alert-id: alert-id }) ERR_INVALID_EXPOSURE)))
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
    (map-set safety-alerts
      { alert-id: alert-id }
      (merge alert { acknowledged: true })
    )
    (ok true)
  )
)

(define-public (set-monitoring-status (active bool))
  (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
  (var-set monitoring-active active)
  (ok true)
)

(define-public (update-medical-clearance (person-id (string-ascii 64)) (clearance bool))
  (let ((person-record (unwrap! (map-get? person-radiation-records { person-id: person-id }) ERR_INVALID_PERSON)))
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
    (map-set person-radiation-records
      { person-id: person-id }
      (merge person-record { medical-clearance: clearance })
    )
    (ok true)
  )
)

(define-public (set-solar-activity (level uint))
  (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
  (asserts! (and (>= level u1) (<= level u5)) ERR_INVALID_EXPOSURE)
  (var-set current-solar-activity level)
  (if (> level u3)
    (issue-safety-alert "solar-event" level "High solar activity detected")
    u0
  )
  (ok true)
)

;; Read-only functions
(define-read-only (get-flight (flight-id uint))
  (map-get? flights { flight-id: flight-id })
)

(define-read-only (get-exposure (exposure-id uint))
  (map-get? radiation-exposures { exposure-id: exposure-id })
)

(define-read-only (get-person-record (person-id (string-ascii 64)))
  (map-get? person-radiation-records { person-id: person-id })
)

(define-read-only (get-safety-alert (alert-id uint))
  (map-get? safety-alerts { alert-id: alert-id })
)

(define-read-only (get-monitoring-status)
  {
    active: (var-get monitoring-active),
    solar-activity: (var-get current-solar-activity),
    total-flights: (var-get total-flights-monitored),
    total-exposures: (- (var-get next-exposure-id) u1),
    total-alerts: (- (var-get next-alert-id) u1)
  }
)

(define-read-only (is-person-cleared-to-fly (person-id (string-ascii 64)))
  (match (map-get? person-radiation-records { person-id: person-id })
    person-record (and (get medical-clearance person-record)
                      (< (get total-annual-dose person-record) 
                         (if (is-eq (get person-type person-record) "crew")
                           MAX_ANNUAL_DOSE_CREW
                           MAX_ANNUAL_DOSE_PASSENGER)))
    false
  )
)

(define-read-only (get-current-solar-activity)
  (var-get current-solar-activity)
)

(define-read-only (get-contract-owner)
  (var-get contract-owner)
)