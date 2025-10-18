;; Flight Pricing Optimizer Contract
;; Optimize airline flight pricing and revenue strategies, analyze demand patterns,
;; adjust fares dynamically, coordinate with distribution channels, and maximize
;; revenue per available seat mile

;; ===========================
;; CONSTANTS
;; ===========================

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_FLIGHT_NOT_FOUND (err u101))
(define-constant ERR_INVALID_PRICE (err u102))
(define-constant ERR_PRICING_LOCKED (err u103))
(define-constant ERR_INVALID_DEMAND (err u104))
(define-constant ERR_INVALID_PERCENTAGE (err u105))
(define-constant ERR_FLIGHT_DEPARTED (err u106))

;; Contract owner
(define-constant CONTRACT_OWNER tx-sender)

;; Pricing constraints
(define-constant MAX_PRICE_INCREASE u200) ;; 200% maximum increase
(define-constant MIN_PRICE_DECREASE u50)  ;; 50% minimum (cannot go below 50% of base)
(define-constant DEMAND_THRESHOLD_HIGH u80) ;; 80% demand considered high
(define-constant DEMAND_THRESHOLD_LOW u30)  ;; 30% demand considered low

;; ===========================
;; DATA STRUCTURES
;; ===========================

;; Flight information structure
(define-map flights
  { flight-id: (string-ascii 20) }
  {
    airline: principal,
    route: (string-ascii 50),
    departure-time: uint,
    base-price: uint,
    current-price: uint,
    capacity: uint,
    booked-seats: uint,
    pricing-locked: bool,
    revenue-target: uint,
    last-update: uint
  }
)

;; Pricing strategy for each flight
(define-map pricing-strategies
  { flight-id: (string-ascii 20) }
  {
    dynamic-enabled: bool,
    competitor-factor: uint, ;; percentage influence of competitor prices
    demand-sensitivity: uint, ;; how much demand affects pricing (1-100)
    seasonal-multiplier: uint, ;; seasonal pricing multiplier (percentage)
    channel-markup: uint ;; distribution channel markup percentage
  }
)

;; Demand analytics for flights
(define-map demand-analytics
  { flight-id: (string-ascii 20) }
  {
    current-demand: uint, ;; percentage 0-100
    historical-avg: uint,
    trend: (string-ascii 20), ;; "increasing", "decreasing", "stable"
    booking-velocity: uint, ;; bookings per hour
    price-elasticity: uint ;; how demand responds to price changes
  }
)

;; Revenue tracking
(define-map revenue-metrics
  { flight-id: (string-ascii 20) }
  {
    total-revenue: uint,
    revenue-per-seat: uint,
    load-factor: uint, ;; percentage of seats filled
    yield: uint, ;; revenue per available seat mile
    competitive-index: uint ;; how competitive our pricing is (1-100)
  }
)

;; Authorized airlines
(define-map authorized-airlines principal bool)

;; Pricing history for analytics
(define-map pricing-history
  { flight-id: (string-ascii 20), timestamp: uint }
  {
    price: uint,
    demand: uint,
    reason: (string-ascii 50)
  }
)

;; ===========================
;; PRIVATE FUNCTIONS
;; ===========================

;; Calculate demand percentage
(define-private (calculate-demand-percentage (booked uint) (capacity uint))
  (if (> capacity u0)
    (/ (* booked u100) capacity)
    u0
  )
)

;; Calculate dynamic price based on demand
(define-private (calculate-dynamic-price (base-price uint) (demand-pct uint) (sensitivity uint))
  (let (
    (price-adjustment (if (>= demand-pct DEMAND_THRESHOLD_HIGH)
      ;; High demand - increase price
      (+ u100 (/ (* (- demand-pct DEMAND_THRESHOLD_HIGH) sensitivity) u100))
      ;; Low/normal demand - potentially decrease price
      (if (<= demand-pct DEMAND_THRESHOLD_LOW)
        (- u100 (/ (* (- DEMAND_THRESHOLD_LOW demand-pct) sensitivity) u200))
        u100
      )
    ))
  )
    ;; Apply constraints
    (let (
      (constrained-adjustment (if (> price-adjustment MAX_PRICE_INCREASE)
        MAX_PRICE_INCREASE
        (if (< price-adjustment MIN_PRICE_DECREASE)
          MIN_PRICE_DECREASE
          price-adjustment
        )
      ))
    )
      (/ (* base-price constrained-adjustment) u100)
    )
  )
)

;; Calculate revenue per available seat mile (RASM)
(define-private (calculate-rasm (revenue uint) (capacity uint) (miles uint))
  (if (and (> capacity u0) (> miles u0))
    (/ revenue (* capacity miles))
    u0
  )
)

;; Check if caller is authorized airline
(define-private (is-authorized-airline (airline principal))
  (default-to false (map-get? authorized-airlines airline))
)

;; ===========================
;; PUBLIC FUNCTIONS
;; ===========================

;; Initialize a new flight with pricing parameters
(define-public (initialize-flight
  (flight-id (string-ascii 20))
  (route (string-ascii 50))
  (departure-time uint)
  (base-price uint)
  (capacity uint)
  (revenue-target uint)
)
  (begin
    ;; Verify caller is authorized
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER) 
                  (is-authorized-airline tx-sender)) ERR_UNAUTHORIZED)
    
    ;; Validate inputs
    (asserts! (> base-price u0) ERR_INVALID_PRICE)
    (asserts! (> capacity u0) ERR_INVALID_DEMAND)
    (asserts! (> departure-time block-height) ERR_FLIGHT_DEPARTED)
    
    ;; Store flight information
    (map-set flights
      { flight-id: flight-id }
      {
        airline: tx-sender,
        route: route,
        departure-time: departure-time,
        base-price: base-price,
        current-price: base-price,
        capacity: capacity,
        booked-seats: u0,
        pricing-locked: false,
        revenue-target: revenue-target,
        last-update: block-height
      }
    )
    
    ;; Initialize default pricing strategy
    (map-set pricing-strategies
      { flight-id: flight-id }
      {
        dynamic-enabled: true,
        competitor-factor: u20,
        demand-sensitivity: u50,
        seasonal-multiplier: u100,
        channel-markup: u10
      }
    )
    
    ;; Initialize demand analytics
    (map-set demand-analytics
      { flight-id: flight-id }
      {
        current-demand: u0,
        historical-avg: u0,
        trend: "stable",
        booking-velocity: u0,
        price-elasticity: u50
      }
    )
    
    ;; Initialize revenue metrics
    (map-set revenue-metrics
      { flight-id: flight-id }
      {
        total-revenue: u0,
        revenue-per-seat: u0,
        load-factor: u0,
        yield: u0,
        competitive-index: u50
      }
    )
    
    (ok flight-id)
  )
)

;; Update flight booking and recalculate pricing
(define-public (update-booking
  (flight-id (string-ascii 20))
  (new-booking-count uint)
)
  (let (
    (flight-data (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
    (pricing-strategy (unwrap! (map-get? pricing-strategies { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline flight-data))) ERR_UNAUTHORIZED)
    
    ;; Check if pricing is locked
    (asserts! (not (get pricing-locked flight-data)) ERR_PRICING_LOCKED)
    
    ;; Validate booking count
    (asserts! (<= new-booking-count (get capacity flight-data)) ERR_INVALID_DEMAND)
    
    ;; Calculate new demand percentage
    (let (
      (demand-pct (calculate-demand-percentage new-booking-count (get capacity flight-data)))
      (new-price (if (get dynamic-enabled pricing-strategy)
        (calculate-dynamic-price
          (get base-price flight-data)
          demand-pct
          (get demand-sensitivity pricing-strategy)
        )
        (get current-price flight-data)
      ))
    )
      ;; Update flight data
      (map-set flights
        { flight-id: flight-id }
        (merge flight-data {
          booked-seats: new-booking-count,
          current-price: new-price,
          last-update: block-height
        })
      )
      
      ;; Update demand analytics
      (map-set demand-analytics
        { flight-id: flight-id }
        (merge (unwrap-panic (map-get? demand-analytics { flight-id: flight-id })) {
          current-demand: demand-pct
        })
      )
      
      ;; Update revenue metrics
      (let (
        (current-revenue (* new-booking-count new-price))
        (load-factor demand-pct)
        (revenue-per-seat (if (> new-booking-count u0) (/ current-revenue new-booking-count) u0))
      )
        (map-set revenue-metrics
          { flight-id: flight-id }
          (merge (unwrap-panic (map-get? revenue-metrics { flight-id: flight-id })) {
            total-revenue: current-revenue,
            revenue-per-seat: revenue-per-seat,
            load-factor: load-factor
          })
        )
      )
      
      ;; Record pricing history
      (map-set pricing-history
        { flight-id: flight-id, timestamp: block-height }
        {
          price: new-price,
          demand: demand-pct,
          reason: "booking-update"
        }
      )
      
      (ok new-price)
    )
  )
)

;; Manually adjust flight pricing
(define-public (adjust-flight-price
  (flight-id (string-ascii 20))
  (new-price uint)
  (reason (string-ascii 50))
)
  (let (
    (flight-data (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline flight-data))) ERR_UNAUTHORIZED)
    
    ;; Validate price
    (asserts! (> new-price u0) ERR_INVALID_PRICE)
    (asserts! (not (get pricing-locked flight-data)) ERR_PRICING_LOCKED)
    
    ;; Update flight price
    (map-set flights
      { flight-id: flight-id }
      (merge flight-data {
        current-price: new-price,
        last-update: block-height
      })
    )
    
    ;; Record pricing history
    (map-set pricing-history
      { flight-id: flight-id, timestamp: block-height }
      {
        price: new-price,
        demand: (calculate-demand-percentage 
                 (get booked-seats flight-data) 
                 (get capacity flight-data)),
        reason: reason
      }
    )
    
    (ok new-price)
  )
)

;; Configure pricing strategy for a flight
(define-public (configure-pricing-strategy
  (flight-id (string-ascii 20))
  (dynamic-enabled bool)
  (competitor-factor uint)
  (demand-sensitivity uint)
  (seasonal-multiplier uint)
  (channel-markup uint)
)
  (let (
    (flight-data (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline flight-data))) ERR_UNAUTHORIZED)
    
    ;; Validate percentages
    (asserts! (<= competitor-factor u100) ERR_INVALID_PERCENTAGE)
    (asserts! (<= demand-sensitivity u100) ERR_INVALID_PERCENTAGE)
    (asserts! (<= channel-markup u100) ERR_INVALID_PERCENTAGE)
    
    ;; Update pricing strategy
    (map-set pricing-strategies
      { flight-id: flight-id }
      {
        dynamic-enabled: dynamic-enabled,
        competitor-factor: competitor-factor,
        demand-sensitivity: demand-sensitivity,
        seasonal-multiplier: seasonal-multiplier,
        channel-markup: channel-markup
      }
    )
    
    (ok true)
  )
)

;; Authorize an airline to use the pricing system
(define-public (authorize-airline (airline principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-airlines airline true)
    (ok airline)
  )
)

;; Lock pricing for a flight (prevent further changes)
(define-public (lock-flight-pricing (flight-id (string-ascii 20)))
  (let (
    (flight-data (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline flight-data))) ERR_UNAUTHORIZED)
    
    (map-set flights
      { flight-id: flight-id }
      (merge flight-data { pricing-locked: true })
    )
    
    (ok true)
  )
)

;; ===========================
;; READ-ONLY FUNCTIONS
;; ===========================

;; Get flight information
(define-read-only (get-flight-info (flight-id (string-ascii 20)))
  (map-get? flights { flight-id: flight-id })
)

;; Get pricing strategy
(define-read-only (get-pricing-strategy (flight-id (string-ascii 20)))
  (map-get? pricing-strategies { flight-id: flight-id })
)

;; Get demand analytics
(define-read-only (get-demand-analytics (flight-id (string-ascii 20)))
  (map-get? demand-analytics { flight-id: flight-id })
)

;; Get revenue metrics
(define-read-only (get-revenue-metrics (flight-id (string-ascii 20)))
  (map-get? revenue-metrics { flight-id: flight-id })
)

;; Calculate optimal price for given demand
(define-read-only (calculate-optimal-price
  (flight-id (string-ascii 20))
  (projected-demand uint)
)
  (let (
    (flight-data (unwrap! (map-get? flights { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
    (pricing-strategy (unwrap! (map-get? pricing-strategies { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    (ok (calculate-dynamic-price
      (get base-price flight-data)
      projected-demand
      (get demand-sensitivity pricing-strategy)
    ))
  )
)

;; Check if airline is authorized
(define-read-only (is-airline-authorized (airline principal))
  (default-to false (map-get? authorized-airlines airline))
)
