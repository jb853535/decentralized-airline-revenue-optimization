;; Inventory Allocation Coordinator Contract
;; Coordinate airline seat inventory allocation and booking class management,
;; optimize seat mix, manage overbooking strategies, balance capacity utilization,
;; and maximize flight profitability

;; ===========================
;; CONSTANTS
;; ===========================

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_FLIGHT_NOT_FOUND (err u201))
(define-constant ERR_INVALID_CAPACITY (err u202))
(define-constant ERR_INVENTORY_LOCKED (err u203))
(define-constant ERR_INSUFFICIENT_SEATS (err u204))
(define-constant ERR_BOOKING_CLASS_NOT_FOUND (err u205))
(define-constant ERR_INVALID_OVERBOOKING (err u206))
(define-constant ERR_ALLOCATION_EXCEEDED (err u207))

;; Contract owner
(define-constant CONTRACT_OWNER tx-sender)

;; Booking class types
(define-constant FIRST_CLASS "FIRST")
(define-constant BUSINESS_CLASS "BUSINESS")
(define-constant PREMIUM_ECONOMY "PREMIUM_ECO")
(define-constant ECONOMY_CLASS "ECONOMY")

;; Overbooking limits
(define-constant MAX_OVERBOOKING_PCT u115) ;; Maximum 115% of capacity
(define-constant MIN_OVERBOOKING_PCT u100) ;; Minimum 100% (no overbooking)
(define-constant DEFAULT_OVERBOOKING_PCT u108) ;; Default 8% overbooking

;; ===========================
;; DATA STRUCTURES
;; ===========================

;; Flight inventory structure
(define-map flight-inventory
  { flight-id: (string-ascii 20) }
  {
    airline: principal,
    total-capacity: uint,
    available-seats: uint,
    reserved-seats: uint,
    overbooking-limit: uint,
    inventory-locked: bool,
    last-updated: uint
  }
)

;; Booking class allocation
(define-map booking-classes
  { flight-id: (string-ascii 20), class-code: (string-ascii 12) }
  {
    allocated-seats: uint,
    booked-seats: uint,
    available-seats: uint,
    price-multiplier: uint, ;; percentage of base price
    upgrade-priority: uint, ;; 1=highest, 4=lowest
    revenue-contribution: uint
  }
)

;; Overbooking strategy
(define-map overbooking-strategy
  { flight-id: (string-ascii 20) }
  {
    enabled: bool,
    target-load-factor: uint, ;; percentage
    risk-tolerance: uint, ;; 1-10 scale
    historical-no-show-rate: uint, ;; percentage
    compensation-budget: uint,
    denied-boarding-limit: uint
  }
)

;; Seat allocation rules
(define-map allocation-rules
  { flight-id: (string-ascii 20) }
  {
    first-class-pct: uint,
    business-class-pct: uint,
    premium-economy-pct: uint,
    economy-class-pct: uint,
    flexible-allocation: bool,
    upgrade-threshold: uint ;; demand percentage to trigger upgrades
  }
)

;; Inventory performance metrics
(define-map performance-metrics
  { flight-id: (string-ascii 20) }
  {
    load-factor: uint,
    revenue-per-seat: uint,
    upgrade-revenue: uint,
    denied-boardings: uint,
    no-show-rate: uint,
    profitability-index: uint
  }
)

;; Authorized airlines for inventory management
(define-map authorized-inventory-managers principal bool)

;; Booking transactions log
(define-map booking-transactions
  { flight-id: (string-ascii 20), transaction-id: uint }
  {
    passenger-id: (string-ascii 50),
    booking-class: (string-ascii 12),
    seat-count: uint,
    booking-time: uint,
    status: (string-ascii 20) ;; "confirmed", "waitlist", "cancelled"
  }
)

;; Transaction counter for unique IDs
(define-data-var transaction-counter uint u0)

;; ===========================
;; PRIVATE FUNCTIONS
;; ===========================

;; Calculate load factor percentage
(define-private (calculate-load-factor (booked uint) (capacity uint))
  (if (> capacity u0)
    (/ (* booked u100) capacity)
    u0
  )
)

;; Calculate optimal overbooking limit
(define-private (calculate-overbooking-limit (capacity uint) (no-show-rate uint) (risk-tolerance uint))
  (let (
    (base-overbooking (+ u100 (/ (* no-show-rate risk-tolerance) u10)))
  )
    (if (> base-overbooking MAX_OVERBOOKING_PCT)
      MAX_OVERBOOKING_PCT
      base-overbooking
    )
  )
)

;; Check if caller is authorized
(define-private (is-authorized-manager (manager principal))
  (default-to false (map-get? authorized-inventory-managers manager))
)

;; Calculate revenue contribution for booking class
(define-private (calculate-class-revenue (seats uint) (price-multiplier uint) (base-price uint))
  (/ (* (* seats price-multiplier) base-price) u100)
)

;; Get next transaction ID
(define-private (get-next-transaction-id)
  (let (
    (current-counter (var-get transaction-counter))
  )
    (var-set transaction-counter (+ current-counter u1))
    current-counter
  )
)

;; ===========================
;; PUBLIC FUNCTIONS
;; ===========================

;; Initialize flight inventory allocation
(define-public (initialize-flight-inventory
  (flight-id (string-ascii 20))
  (total-capacity uint)
  (first-pct uint)
  (business-pct uint)
  (premium-eco-pct uint)
  (economy-pct uint)
)
  (begin
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-authorized-manager tx-sender)) ERR_UNAUTHORIZED)
    
    ;; Validate capacity and percentages
    (asserts! (> total-capacity u0) ERR_INVALID_CAPACITY)
    (asserts! (is-eq (+ first-pct business-pct premium-eco-pct economy-pct) u100) ERR_INVALID_CAPACITY)
    
    ;; Initialize flight inventory
    (map-set flight-inventory
      { flight-id: flight-id }
      {
        airline: tx-sender,
        total-capacity: total-capacity,
        available-seats: total-capacity,
        reserved-seats: u0,
        overbooking-limit: (/ (* total-capacity DEFAULT_OVERBOOKING_PCT) u100),
        inventory-locked: false,
        last-updated: block-height
      }
    )
    
    ;; Initialize booking classes
    (let (
      (first-seats (/ (* total-capacity first-pct) u100))
      (business-seats (/ (* total-capacity business-pct) u100))
      (premium-seats (/ (* total-capacity premium-eco-pct) u100))
      (economy-seats (/ (* total-capacity economy-pct) u100))
    )
      ;; First class
      (map-set booking-classes
        { flight-id: flight-id, class-code: FIRST_CLASS }
        {
          allocated-seats: first-seats,
          booked-seats: u0,
          available-seats: first-seats,
          price-multiplier: u300,
          upgrade-priority: u1,
          revenue-contribution: u0
        }
      )
      
      ;; Business class
      (map-set booking-classes
        { flight-id: flight-id, class-code: BUSINESS_CLASS }
        {
          allocated-seats: business-seats,
          booked-seats: u0,
          available-seats: business-seats,
          price-multiplier: u200,
          upgrade-priority: u2,
          revenue-contribution: u0
        }
      )
      
      ;; Premium economy
      (map-set booking-classes
        { flight-id: flight-id, class-code: PREMIUM_ECONOMY }
        {
          allocated-seats: premium-seats,
          booked-seats: u0,
          available-seats: premium-seats,
          price-multiplier: u150,
          upgrade-priority: u3,
          revenue-contribution: u0
        }
      )
      
      ;; Economy class
      (map-set booking-classes
        { flight-id: flight-id, class-code: ECONOMY_CLASS }
        {
          allocated-seats: economy-seats,
          booked-seats: u0,
          available-seats: economy-seats,
          price-multiplier: u100,
          upgrade-priority: u4,
          revenue-contribution: u0
        }
      )
    )
    
    ;; Initialize allocation rules
    (map-set allocation-rules
      { flight-id: flight-id }
      {
        first-class-pct: first-pct,
        business-class-pct: business-pct,
        premium-economy-pct: premium-eco-pct,
        economy-class-pct: economy-pct,
        flexible-allocation: true,
        upgrade-threshold: u85
      }
    )
    
    ;; Initialize overbooking strategy
    (map-set overbooking-strategy
      { flight-id: flight-id }
      {
        enabled: true,
        target-load-factor: u95,
        risk-tolerance: u5,
        historical-no-show-rate: u8,
        compensation-budget: u10000,
        denied-boarding-limit: u5
      }
    )
    
    ;; Initialize performance metrics
    (map-set performance-metrics
      { flight-id: flight-id }
      {
        load-factor: u0,
        revenue-per-seat: u0,
        upgrade-revenue: u0,
        denied-boardings: u0,
        no-show-rate: u0,
        profitability-index: u0
      }
    )
    
    (ok flight-id)
  )
)

;; Allocate seats to booking class
(define-public (allocate-seats
  (flight-id (string-ascii 20))
  (booking-class (string-ascii 12))
  (seat-count uint)
  (passenger-id (string-ascii 50))
)
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
    (class-info (unwrap! (map-get? booking-classes { flight-id: flight-id, class-code: booking-class }) ERR_BOOKING_CLASS_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline inventory))
                  (is-authorized-manager tx-sender)) ERR_UNAUTHORIZED)
    
    ;; Check if inventory is locked
    (asserts! (not (get inventory-locked inventory)) ERR_INVENTORY_LOCKED)
    
    ;; Validate seat availability
    (asserts! (>= (get available-seats class-info) seat-count) ERR_INSUFFICIENT_SEATS)
    (asserts! (>= (get available-seats inventory) seat-count) ERR_INSUFFICIENT_SEATS)
    
    ;; Update booking class allocation
    (map-set booking-classes
      { flight-id: flight-id, class-code: booking-class }
      (merge class-info {
        booked-seats: (+ (get booked-seats class-info) seat-count),
        available-seats: (- (get available-seats class-info) seat-count)
      })
    )
    
    ;; Update flight inventory
    (map-set flight-inventory
      { flight-id: flight-id }
      (merge inventory {
        available-seats: (- (get available-seats inventory) seat-count),
        reserved-seats: (+ (get reserved-seats inventory) seat-count),
        last-updated: block-height
      })
    )
    
    ;; Log the booking transaction
    (let (
      (transaction-id (get-next-transaction-id))
    )
      (map-set booking-transactions
        { flight-id: flight-id, transaction-id: transaction-id }
        {
          passenger-id: passenger-id,
          booking-class: booking-class,
          seat-count: seat-count,
          booking-time: block-height,
          status: "confirmed"
        }
      )
      
      (ok transaction-id)
    )
  )
)

;; Reallocate seats between booking classes
(define-public (reallocate-seats
  (flight-id (string-ascii 20))
  (from-class (string-ascii 12))
  (to-class (string-ascii 12))
  (seat-count uint)
)
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
    (from-class-info (unwrap! (map-get? booking-classes { flight-id: flight-id, class-code: from-class }) ERR_BOOKING_CLASS_NOT_FOUND))
    (to-class-info (unwrap! (map-get? booking-classes { flight-id: flight-id, class-code: to-class }) ERR_BOOKING_CLASS_NOT_FOUND))
    (rules (unwrap! (map-get? allocation-rules { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline inventory))) ERR_UNAUTHORIZED)
    
    ;; Check if flexible allocation is enabled
    (asserts! (get flexible-allocation rules) ERR_INVENTORY_LOCKED)
    
    ;; Validate seat availability in source class
    (asserts! (>= (get available-seats from-class-info) seat-count) ERR_INSUFFICIENT_SEATS)
    
    ;; Update source class
    (map-set booking-classes
      { flight-id: flight-id, class-code: from-class }
      (merge from-class-info {
        allocated-seats: (- (get allocated-seats from-class-info) seat-count),
        available-seats: (- (get available-seats from-class-info) seat-count)
      })
    )
    
    ;; Update destination class
    (map-set booking-classes
      { flight-id: flight-id, class-code: to-class }
      (merge to-class-info {
        allocated-seats: (+ (get allocated-seats to-class-info) seat-count),
        available-seats: (+ (get available-seats to-class-info) seat-count)
      })
    )
    
    (ok seat-count)
  )
)

;; Configure overbooking strategy
(define-public (configure-overbooking
  (flight-id (string-ascii 20))
  (enabled bool)
  (target-load-factor uint)
  (risk-tolerance uint)
  (no-show-rate uint)
)
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline inventory))) ERR_UNAUTHORIZED)
    
    ;; Validate parameters
    (asserts! (<= target-load-factor u100) ERR_INVALID_OVERBOOKING)
    (asserts! (<= risk-tolerance u10) ERR_INVALID_OVERBOOKING)
    (asserts! (<= no-show-rate u50) ERR_INVALID_OVERBOOKING)
    
    ;; Calculate new overbooking limit
    (let (
      (new-limit (if enabled
        (calculate-overbooking-limit
          (get total-capacity inventory)
          no-show-rate
          risk-tolerance
        )
        (get total-capacity inventory)
      ))
    )
      ;; Update overbooking strategy
      (map-set overbooking-strategy
        { flight-id: flight-id }
        {
          enabled: enabled,
          target-load-factor: target-load-factor,
          risk-tolerance: risk-tolerance,
          historical-no-show-rate: no-show-rate,
          compensation-budget: u10000,
          denied-boarding-limit: u5
        }
      )
      
      ;; Update inventory overbooking limit
      (map-set flight-inventory
        { flight-id: flight-id }
        (merge inventory { overbooking-limit: new-limit })
      )
      
      (ok new-limit)
    )
  )
)

;; Process passenger upgrade
(define-public (process-upgrade
  (flight-id (string-ascii 20))
  (passenger-id (string-ascii 50))
  (from-class (string-ascii 12))
  (to-class (string-ascii 12))
  (upgrade-fee uint)
)
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
    (from-class-info (unwrap! (map-get? booking-classes { flight-id: flight-id, class-code: from-class }) ERR_BOOKING_CLASS_NOT_FOUND))
    (to-class-info (unwrap! (map-get? booking-classes { flight-id: flight-id, class-code: to-class }) ERR_BOOKING_CLASS_NOT_FOUND))
  )
    ;; Verify authorization
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline inventory))
                  (is-authorized-manager tx-sender)) ERR_UNAUTHORIZED)
    
    ;; Check upgrade availability
    (asserts! (> (get available-seats to-class-info) u0) ERR_INSUFFICIENT_SEATS)
    
    ;; Update source class (free up seat)
    (map-set booking-classes
      { flight-id: flight-id, class-code: from-class }
      (merge from-class-info {
        booked-seats: (- (get booked-seats from-class-info) u1),
        available-seats: (+ (get available-seats from-class-info) u1)
      })
    )
    
    ;; Update destination class (assign seat)
    (map-set booking-classes
      { flight-id: flight-id, class-code: to-class }
      (merge to-class-info {
        booked-seats: (+ (get booked-seats to-class-info) u1),
        available-seats: (- (get available-seats to-class-info) u1),
        revenue-contribution: (+ (get revenue-contribution to-class-info) upgrade-fee)
      })
    )
    
    ;; Update performance metrics with upgrade revenue
    (let (
      (metrics (unwrap-panic (map-get? performance-metrics { flight-id: flight-id })))
    )
      (map-set performance-metrics
        { flight-id: flight-id }
        (merge metrics {
          upgrade-revenue: (+ (get upgrade-revenue metrics) upgrade-fee)
        })
      )
    )
    
    (ok upgrade-fee)
  )
)

;; Authorize inventory manager
(define-public (authorize-inventory-manager (manager principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-inventory-managers manager true)
    (ok manager)
  )
)

;; Lock inventory (prevent further changes)
(define-public (lock-inventory (flight-id (string-ascii 20)))
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER)
                  (is-eq tx-sender (get airline inventory))) ERR_UNAUTHORIZED)
    
    (map-set flight-inventory
      { flight-id: flight-id }
      (merge inventory { inventory-locked: true })
    )
    
    (ok true)
  )
)

;; ===========================
;; READ-ONLY FUNCTIONS
;; ===========================

;; Get flight inventory status
(define-read-only (get-flight-inventory (flight-id (string-ascii 20)))
  (map-get? flight-inventory { flight-id: flight-id })
)

;; Get booking class information
(define-read-only (get-booking-class-info
  (flight-id (string-ascii 20))
  (class-code (string-ascii 12))
)
  (map-get? booking-classes { flight-id: flight-id, class-code: class-code })
)

;; Get overbooking strategy
(define-read-only (get-overbooking-strategy (flight-id (string-ascii 20)))
  (map-get? overbooking-strategy { flight-id: flight-id })
)

;; Get allocation rules
(define-read-only (get-allocation-rules (flight-id (string-ascii 20)))
  (map-get? allocation-rules { flight-id: flight-id })
)

;; Get performance metrics
(define-read-only (get-performance-metrics (flight-id (string-ascii 20)))
  (map-get? performance-metrics { flight-id: flight-id })
)

;; Calculate current load factor
(define-read-only (calculate-current-load-factor (flight-id (string-ascii 20)))
  (let (
    (inventory (unwrap! (map-get? flight-inventory { flight-id: flight-id }) ERR_FLIGHT_NOT_FOUND))
  )
    (ok (calculate-load-factor
      (get reserved-seats inventory)
      (get total-capacity inventory)
    ))
  )
)

;; Get available seats by class
(define-read-only (get-available-seats-by-class (flight-id (string-ascii 20)))
  (let (
    (first-class (map-get? booking-classes { flight-id: flight-id, class-code: FIRST_CLASS }))
    (business-class (map-get? booking-classes { flight-id: flight-id, class-code: BUSINESS_CLASS }))
    (premium-eco (map-get? booking-classes { flight-id: flight-id, class-code: PREMIUM_ECONOMY }))
    (economy (map-get? booking-classes { flight-id: flight-id, class-code: ECONOMY_CLASS }))
  )
    (ok {
      first: (match first-class class-data (get available-seats class-data) u0),
      business: (match business-class class-data (get available-seats class-data) u0),
      premium-economy: (match premium-eco class-data (get available-seats class-data) u0),
      economy: (match economy class-data (get available-seats class-data) u0)
    })
  )
)

;; Check if manager is authorized
(define-read-only (is-manager-authorized (manager principal))
  (default-to false (map-get? authorized-inventory-managers manager))
)
