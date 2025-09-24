;; service-quality-verification
;; Community-based verification of completed services and time credit validation

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-SERVICE-NOT-FOUND (err u201))
(define-constant ERR-ALREADY-VERIFIED (err u202))
(define-constant ERR-ALREADY-VOTED (err u203))
(define-constant ERR-INSUFFICIENT-VOTES (err u204))
(define-constant ERR-VERIFICATION-EXPIRED (err u205))
(define-constant ERR-INVALID-RATING (err u206))
(define-constant ERR-NOT-AUTHORIZED-VOTER (err u207))
(define-constant ERR-SERVICE-DISPUTED (err u208))
(define-constant VERIFICATION-PERIOD u144) ;; ~1 day in blocks
(define-constant MIN-VOTES-REQUIRED u3)
(define-constant QUALITY-THRESHOLD u7) ;; out of 10

;; data maps and vars
(define-map service-claims
  { claim-id: uint }
  {
    provider: principal,
    requester: principal,
    hours-worked: uint,
    skill-category: (string-ascii 50),
    description: (string-ascii 200),
    timestamp: uint,
    status: (string-ascii 20), ;; pending, verified, rejected, disputed
    verification-deadline: uint
  }
)

(define-map service-votes
  { claim-id: uint, voter: principal }
  {
    quality-rating: uint, ;; 1-10
    accuracy-vote: bool, ;; true if accurate, false if disputed
    timestamp: uint,
    comments: (string-ascii 100)
  }
)

(define-map vote-summary
  { claim-id: uint }
  {
    total-votes: uint,
    average-rating: uint,
    accuracy-votes: uint,
    dispute-votes: uint
  }
)

(define-map authorized-verifiers principal bool)
(define-data-var claim-counter uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (is-authorized-verifier (user principal))
  (default-to false (map-get? authorized-verifiers user))
)

(define-private (calculate-average-rating (total-rating uint) (vote-count uint))
  (if (> vote-count u0)
    (/ total-rating vote-count)
    u0
  )
)

(define-private (has-sufficient-votes (claim-id uint))
  (let (
    (summary (default-to { total-votes: u0, average-rating: u0, accuracy-votes: u0, dispute-votes: u0 }
                         (map-get? vote-summary { claim-id: claim-id })))
  )
    (>= (get total-votes summary) MIN-VOTES-REQUIRED)
  )
)

(define-private (is-verification-expired (claim-id uint))
  (match (map-get? service-claims { claim-id: claim-id })
    claim (> stacks-block-height (get verification-deadline claim))
    true
  )
)

(define-private (update-vote-summary (claim-id uint) (rating uint) (is-accurate bool))
  (let (
    (current-summary (default-to { total-votes: u0, average-rating: u0, accuracy-votes: u0, dispute-votes: u0 }
                                 (map-get? vote-summary { claim-id: claim-id })))
    (new-vote-count (+ (get total-votes current-summary) u1))
    (new-total-rating (+ (* (get average-rating current-summary) (get total-votes current-summary)) rating))
    (new-average (calculate-average-rating new-total-rating new-vote-count))
    (new-accuracy-votes (if is-accurate (+ (get accuracy-votes current-summary) u1) (get accuracy-votes current-summary)))
    (new-dispute-votes (if is-accurate (get dispute-votes current-summary) (+ (get dispute-votes current-summary) u1)))
  )
    (map-set vote-summary 
      { claim-id: claim-id }
      {
        total-votes: new-vote-count,
        average-rating: new-average,
        accuracy-votes: new-accuracy-votes,
        dispute-votes: new-dispute-votes
      }
    )
    (ok true)
  )
)

;; public functions
(define-public (submit-service-claim (requester principal) (hours-worked uint) (skill-category (string-ascii 50)) (description (string-ascii 200)))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (> hours-worked u0) ERR-UNAUTHORIZED)
    
    (let (
      (claim-id (+ (var-get claim-counter) u1))
      (deadline (+ stacks-block-height VERIFICATION-PERIOD))
    )
      (var-set claim-counter claim-id)
      (map-set service-claims
        { claim-id: claim-id }
        {
          provider: tx-sender,
          requester: requester,
          hours-worked: hours-worked,
          skill-category: skill-category,
          description: description,
          timestamp: stacks-block-height,
          status: "pending",
          verification-deadline: deadline
        }
      )
      (ok claim-id)
    )
  )
)

(define-public (vote-on-service (claim-id uint) (quality-rating uint) (is-accurate bool) (comments (string-ascii 100)))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-authorized-verifier tx-sender) ERR-NOT-AUTHORIZED-VOTER)
    (asserts! (and (>= quality-rating u1) (<= quality-rating u10)) ERR-INVALID-RATING)
    (asserts! (is-none (map-get? service-votes { claim-id: claim-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    (asserts! (not (is-verification-expired claim-id)) ERR-VERIFICATION-EXPIRED)
    
    (match (map-get? service-claims { claim-id: claim-id })
      claim 
      (begin
        (asserts! (is-eq (get status claim) "pending") ERR-ALREADY-VERIFIED)
        
        (map-set service-votes
          { claim-id: claim-id, voter: tx-sender }
          {
            quality-rating: quality-rating,
            accuracy-vote: is-accurate,
            timestamp: stacks-block-height,
            comments: comments
          }
        )
        
        (unwrap-panic (update-vote-summary claim-id quality-rating is-accurate))
        (ok true)
      )
      ERR-SERVICE-NOT-FOUND
    )
  )
)

(define-public (finalize-verification (claim-id uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (has-sufficient-votes claim-id) ERR-INSUFFICIENT-VOTES)
    
    (match (map-get? service-claims { claim-id: claim-id })
      claim
      (let (
        (summary (unwrap-panic (map-get? vote-summary { claim-id: claim-id })))
        (is-quality-sufficient (>= (get average-rating summary) QUALITY-THRESHOLD))
        (has-majority-accuracy (> (get accuracy-votes summary) (get dispute-votes summary)))
        (new-status (if (and is-quality-sufficient has-majority-accuracy) "verified" "rejected"))
      )
        (asserts! (is-eq (get status claim) "pending") ERR-ALREADY-VERIFIED)
        
        (map-set service-claims
          { claim-id: claim-id }
          (merge claim { status: new-status })
        )
        
        (ok { 
          status: new-status, 
          average-rating: (get average-rating summary),
          total-votes: (get total-votes summary)
        })
      )
      ERR-SERVICE-NOT-FOUND
    )
  )
)

(define-public (dispute-service (claim-id uint) (reason (string-ascii 200)))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    
    (match (map-get? service-claims { claim-id: claim-id })
      claim
      (begin
        (asserts! (or (is-eq tx-sender (get requester claim)) (is-eq tx-sender CONTRACT-OWNER)) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status claim) "pending") ERR-ALREADY-VERIFIED)
        
        (map-set service-claims
          { claim-id: claim-id }
          (merge claim { status: "disputed" })
        )
        (ok true)
      )
      ERR-SERVICE-NOT-FOUND
    )
  )
)

(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set authorized-verifiers verifier true)
    (ok true)
  )
)

(define-public (revoke-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set authorized-verifiers verifier false)
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; read-only functions
(define-read-only (get-service-claim (claim-id uint))
  (map-get? service-claims { claim-id: claim-id })
)

(define-read-only (get-vote-summary (claim-id uint))
  (map-get? vote-summary { claim-id: claim-id })
)

(define-read-only (get-user-vote (claim-id uint) (voter principal))
  (map-get? service-votes { claim-id: claim-id, voter: voter })
)

(define-read-only (get-total-claims)
  (var-get claim-counter)
)

(define-read-only (is-verifier-authorized (verifier principal))
  (is-authorized-verifier verifier)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)
