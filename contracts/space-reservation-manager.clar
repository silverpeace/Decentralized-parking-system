;; Space Reservation Manager Contract
;; Manages parking space listings, reservations, and payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-space-not-found (err u102))
(define-constant err-space-unavailable (err u103))
(define-constant err-invalid-price (err u104))
(define-constant err-invalid-time (err u105))
(define-constant err-reservation-not-found (err u106))
(define-constant err-insufficient-payment (err u107))
(define-constant err-already-rated (err u108))
(define-constant err-cannot-rate-own (err u109))

;; Data Variables
(define-data-var space-nonce uint u0)
(define-data-var reservation-nonce uint u0)
(define-data-var platform-fee-percent uint u5) ;; 5% platform fee

;; Data Maps

;; Parking space listings
(define-map parking-spaces
  uint
  {
    owner: principal,
    location: (string-ascii 200),
    description: (string-ascii 300),
    hourly-rate: uint,
    daily-rate: uint,
    available: bool,
    total-bookings: uint,
    total-earnings: uint,
    rating-sum: uint,
    rating-count: uint,
    created-at: uint
  }
)

;; Reservations with time slots
(define-map reservations
  uint
  {
    space-id: uint,
    renter: principal,
    start-time: uint,
    end-time: uint,
    total-cost: uint,
    paid: bool,
    completed: bool,
    cancelled: bool,
    created-at: uint
  }
)

;; User ratings (space owners and renters)
(define-map user-ratings
  principal
  {
    rating-sum: uint,
    rating-count: uint,
    total-reservations: uint
  }
)

;; Track who rated whom to prevent duplicate ratings
(define-map rating-records
  { rater: principal, rated: principal, reservation-id: uint }
  bool
)

;; Disputes
(define-map disputes
  uint
  {
    reservation-id: uint,
    complainant: principal,
    reason: (string-ascii 500),
    resolved: bool,
    resolution: (optional (string-ascii 500)),
    created-at: uint
  }
)

;; Track active reservations by space to prevent double-booking
(define-map active-reservations-by-space
  { space-id: uint, time-slot: uint }
  uint
)

;; Read-only functions

;; Get parking space details
(define-read-only (get-parking-space (space-id uint))
  (map-get? parking-spaces space-id)
)

;; Get reservation details
(define-read-only (get-reservation (reservation-id uint))
  (map-get? reservations reservation-id)
)

;; Get user rating information
(define-read-only (get-user-rating (user principal))
  (match (map-get? user-ratings user)
    rating-data
      (if (> (get rating-count rating-data) u0)
        (some {
          average-rating: (/ (get rating-sum rating-data) (get rating-count rating-data)),
          total-ratings: (get rating-count rating-data),
          total-reservations: (get total-reservations rating-data)
        })
        none
      )
    none
  )
)

;; Calculate average rating for a space
(define-read-only (get-space-average-rating (space-id uint))
  (match (map-get? parking-spaces space-id)
    space-data
      (if (> (get rating-count space-data) u0)
        (ok (/ (get rating-sum space-data) (get rating-count space-data)))
        (ok u0)
      )
    (err err-space-not-found)
  )
)

;; Check if time slot is available
(define-read-only (is-time-slot-available (space-id uint) (start-time uint) (end-time uint))
  (let
    (
      (time-slot start-time)
    )
    (is-none (map-get? active-reservations-by-space { space-id: space-id, time-slot: time-slot }))
  )
)

;; Get total spaces listed
(define-read-only (get-total-spaces)
  (var-get space-nonce)
)

;; Get total reservations
(define-read-only (get-total-reservations)
  (var-get reservation-nonce)
)

;; Calculate reservation cost
(define-read-only (calculate-cost (space-id uint) (start-time uint) (end-time uint))
  (match (map-get? parking-spaces space-id)
    space-data
      (let
        (
          (duration (- end-time start-time))
          (hours (/ duration u3600)) ;; Convert seconds to hours
          (days (/ hours u24))
        )
        (if (>= hours u24)
          (ok (* days (get daily-rate space-data)))
          (ok (* hours (get hourly-rate space-data)))
        )
      )
    (err err-space-not-found)
  )
)

;; Public functions

;; List a new parking space
(define-public (list-parking-space
    (location (string-ascii 200))
    (description (string-ascii 300))
    (hourly-rate uint)
    (daily-rate uint)
  )
  (let
    (
      (new-space-id (+ (var-get space-nonce) u1))
      (owner tx-sender)
    )
    (asserts! (> hourly-rate u0) err-invalid-price)
    (asserts! (> daily-rate u0) err-invalid-price)
    
    (map-set parking-spaces new-space-id {
      owner: owner,
      location: location,
      description: description,
      hourly-rate: hourly-rate,
      daily-rate: daily-rate,
      available: true,
      total-bookings: u0,
      total-earnings: u0,
      rating-sum: u0,
      rating-count: u0,
      created-at: stacks-block-height
    })
    
    (var-set space-nonce new-space-id)
    (ok new-space-id)
  )
)

;; Update space availability
(define-public (update-space-availability (space-id uint) (available bool))
  (let
    (
      (space-data (unwrap! (map-get? parking-spaces space-id) err-space-not-found))
    )
    (asserts! (is-eq tx-sender (get owner space-data)) err-not-authorized)
    (map-set parking-spaces space-id
      (merge space-data { available: available })
    )
    (ok true)
  )
)

;; Make a reservation
(define-public (make-reservation
    (space-id uint)
    (start-time uint)
    (end-time uint)
  )
  (let
    (
      (renter tx-sender)
      (new-reservation-id (+ (var-get reservation-nonce) u1))
      (space-data (unwrap! (map-get? parking-spaces space-id) err-space-not-found))
      (cost (unwrap! (calculate-cost space-id start-time end-time) err-invalid-time))
    )
    ;; Validations
    (asserts! (get available space-data) err-space-unavailable)
    (asserts! (> end-time start-time) err-invalid-time)
    (asserts! (> end-time stacks-block-height) err-invalid-time)
    (asserts! (is-time-slot-available space-id start-time end-time) err-space-unavailable)
    
    ;; Create reservation
    (map-set reservations new-reservation-id {
      space-id: space-id,
      renter: renter,
      start-time: start-time,
      end-time: end-time,
      total-cost: cost,
      paid: false,
      completed: false,
      cancelled: false,
      created-at: stacks-block-height
    })
    
    ;; Mark time slot as reserved
    (map-set active-reservations-by-space
      { space-id: space-id, time-slot: start-time }
      new-reservation-id
    )
    
    (var-set reservation-nonce new-reservation-id)
    (ok new-reservation-id)
  )
)

;; Process payment for reservation
(define-public (pay-reservation (reservation-id uint) (payment uint))
  (let
    (
      (reservation-data (unwrap! (map-get? reservations reservation-id) err-reservation-not-found))
      (space-data (unwrap! (map-get? parking-spaces (get space-id reservation-data)) err-space-not-found))
      (total-cost (get total-cost reservation-data))
      (platform-fee (/ (* total-cost (var-get platform-fee-percent)) u100))
      (owner-payment (- total-cost platform-fee))
    )
    (asserts! (is-eq tx-sender (get renter reservation-data)) err-not-authorized)
    (asserts! (not (get paid reservation-data)) err-not-authorized)
    (asserts! (>= payment total-cost) err-insufficient-payment)
    
    ;; Update reservation as paid
    (map-set reservations reservation-id
      (merge reservation-data { paid: true })
    )
    
    ;; Update space earnings and bookings
    (map-set parking-spaces (get space-id reservation-data)
      (merge space-data {
        total-bookings: (+ (get total-bookings space-data) u1),
        total-earnings: (+ (get total-earnings space-data) owner-payment)
      })
    )
    
    ;; Update renter stats
    (match (map-get? user-ratings (get renter reservation-data))
      user-data
        (map-set user-ratings (get renter reservation-data)
          (merge user-data {
            total-reservations: (+ (get total-reservations user-data) u1)
          })
        )
      (map-set user-ratings (get renter reservation-data) {
        rating-sum: u0,
        rating-count: u0,
        total-reservations: u1
      })
    )
    
    (ok true)
  )
)

;; Complete a reservation
(define-public (complete-reservation (reservation-id uint))
  (let
    (
      (reservation-data (unwrap! (map-get? reservations reservation-id) err-reservation-not-found))
    )
    (asserts!
      (or
        (is-eq tx-sender (get renter reservation-data))
        (is-eq tx-sender contract-owner)
      )
      err-not-authorized
    )
    (asserts! (get paid reservation-data) err-not-authorized)
    
    (map-set reservations reservation-id
      (merge reservation-data { completed: true })
    )
    (ok true)
  )
)

;; Rate a user after reservation
(define-public (rate-user (rated-user principal) (reservation-id uint) (rating uint))
  (let
    (
      (rater tx-sender)
    )
    (asserts! (not (is-eq rater rated-user)) err-cannot-rate-own)
    (asserts! (and (>= rating u1) (<= rating u5)) (err u110)) ;; Rating must be 1-5
    (asserts!
      (is-none (map-get? rating-records { rater: rater, rated: rated-user, reservation-id: reservation-id }))
      err-already-rated
    )
    
    ;; Update user rating
    (match (map-get? user-ratings rated-user)
      user-data
        (map-set user-ratings rated-user
          (merge user-data {
            rating-sum: (+ (get rating-sum user-data) rating),
            rating-count: (+ (get rating-count user-data) u1)
          })
        )
      (map-set user-ratings rated-user {
        rating-sum: rating,
        rating-count: u1,
        total-reservations: u0
      })
    )
    
    ;; Record the rating to prevent duplicates
    (map-set rating-records
      { rater: rater, rated: rated-user, reservation-id: reservation-id }
      true
    )
    
    (ok true)
  )
)

;; Rate a parking space
(define-public (rate-parking-space (space-id uint) (rating uint))
  (let
    (
      (space-data (unwrap! (map-get? parking-spaces space-id) err-space-not-found))
    )
    (asserts! (and (>= rating u1) (<= rating u5)) (err u110)) ;; Rating must be 1-5
    
    (map-set parking-spaces space-id
      (merge space-data {
        rating-sum: (+ (get rating-sum space-data) rating),
        rating-count: (+ (get rating-count space-data) u1)
      })
    )
    (ok true)
  )
)

;; File a dispute
(define-public (file-dispute (reservation-id uint) (reason (string-ascii 500)))
  (let
    (
      (complainant tx-sender)
      (dispute-id (+ (var-get reservation-nonce) u1000000)) ;; Offset for disputes
    )
    (asserts! (is-some (map-get? reservations reservation-id)) err-reservation-not-found)
    
    (map-set disputes dispute-id {
      reservation-id: reservation-id,
      complainant: complainant,
      reason: reason,
      resolved: false,
      resolution: none,
      created-at: stacks-block-height
    })
    
    (ok dispute-id)
  )
)

;; Resolve dispute (owner only)
(define-public (resolve-dispute (dispute-id uint) (resolution (string-ascii 500)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (match (map-get? disputes dispute-id)
      dispute-data
        (begin
          (map-set disputes dispute-id
            (merge dispute-data {
              resolved: true,
              resolution: (some resolution)
            })
          )
          (ok true)
        )
      (err u111) ;; Dispute not found
    )
  )
)

;; Update platform fee (owner only)
(define-public (update-platform-fee (new-fee-percent uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee-percent u20) (err u112)) ;; Max 20% fee
    (var-set platform-fee-percent new-fee-percent)
    (ok true)
  )
)

;; title: space-reservation-manager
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

