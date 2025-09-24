;; skill-based-time-multipliers
;; Dynamic time credit multipliers based on skill rarity and community demand

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u300))
(define-constant ERR-SKILL-NOT-FOUND (err u301))
(define-constant ERR-INVALID-MULTIPLIER (err u302))
(define-constant ERR-SKILL-ALREADY-EXISTS (err u303))
(define-constant ERR-INVALID-PROVIDER (err u304))
(define-constant ERR-PROVIDER-NOT-FOUND (err u305))
(define-constant MAX-MULTIPLIER u500) ;; 5.00x maximum
(define-constant MIN-MULTIPLIER u50)  ;; 0.50x minimum
(define-constant BASE-MULTIPLIER u100) ;; 1.00x base
(define-constant DEMAND-ADJUSTMENT-PERIOD u1008) ;; ~1 week in blocks

;; data maps and vars
(define-map skill-definitions
  { skill-id: (string-ascii 50) }
  {
    name: (string-ascii 100),
    description: (string-ascii 200),
    base-multiplier: uint, ;; stored as percentage (100 = 1.0x)
    current-multiplier: uint,
    total-providers: uint,
    total-hours-completed: uint,
    total-requests: uint,
    last-adjustment: uint
  }
)

(define-map skill-providers
  { skill-id: (string-ascii 50), provider: principal }
  {
    certified: bool,
    hours-completed: uint,
    average-rating: uint,
    total-services: uint,
    certification-date: uint
  }
)

(define-map provider-skills
  { provider: principal }
  {
    skills: (list 20 (string-ascii 50)),
    total-skills: uint
  }
)

(define-map skill-demand-tracking
  { skill-id: (string-ascii 50) }
  {
    weekly-requests: uint,
    weekly-completions: uint,
    demand-ratio: uint, ;; requests/completions * 100
    last-week-start: uint
  }
)

(define-data-var total-skills uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (min-uint (a uint) (b uint))
  (if (<= a b) a b)
)

(define-private (max-uint (a uint) (b uint))
  (if (>= a b) a b)
)

(define-private (skill-exists (skill-id (string-ascii 50)))
  (is-some (map-get? skill-definitions { skill-id: skill-id }))
)

(define-private (calculate-demand-multiplier (requests uint) (completions uint))
  (if (is-eq completions u0)
    MAX-MULTIPLIER ;; High demand, no supply
    (let (
      (demand-ratio (/ (* requests u100) completions))
    )
      (if (>= demand-ratio u200) ;; 2:1 ratio or higher
        (min-uint MAX-MULTIPLIER (+ BASE-MULTIPLIER (* (- demand-ratio u100) u2)))
        (if (<= demand-ratio u50) ;; 1:2 ratio or lower
          (max-uint MIN-MULTIPLIER (- BASE-MULTIPLIER (* (- u100 demand-ratio) u1)))
          BASE-MULTIPLIER ;; Balanced
        )
      )
    )
  )
)

(define-private (update-skill-multiplier (skill-id (string-ascii 50)))
  (match (map-get? skill-definitions { skill-id: skill-id })
    skill-info
    (match (map-get? skill-demand-tracking { skill-id: skill-id })
      demand-info
      (let (
        (new-multiplier (calculate-demand-multiplier 
                          (get weekly-requests demand-info)
                          (get weekly-completions demand-info)))
        (updated-skill (merge skill-info { 
          current-multiplier: new-multiplier,
          last-adjustment: stacks-block-height 
        }))
      )
        (map-set skill-definitions { skill-id: skill-id } updated-skill)
        (ok new-multiplier)
      )
      (ok (get current-multiplier skill-info))
    )
    (err ERR-SKILL-NOT-FOUND)
  )
)

(define-private (is-provider-certified (skill-id (string-ascii 50)) (provider principal))
  (match (map-get? skill-providers { skill-id: skill-id, provider: provider })
    provider-info (get certified provider-info)
    false
  )
)

;; public functions
(define-public (create-skill (skill-id (string-ascii 50)) (name (string-ascii 100)) (description (string-ascii 200)) (base-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (not (skill-exists skill-id)) ERR-SKILL-ALREADY-EXISTS)
    (asserts! (and (>= base-multiplier MIN-MULTIPLIER) (<= base-multiplier MAX-MULTIPLIER)) ERR-INVALID-MULTIPLIER)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    
    (map-set skill-definitions
      { skill-id: skill-id }
      {
        name: name,
        description: description,
        base-multiplier: base-multiplier,
        current-multiplier: base-multiplier,
        total-providers: u0,
        total-hours-completed: u0,
        total-requests: u0,
        last-adjustment: stacks-block-height
      }
    )
    
    (map-set skill-demand-tracking
      { skill-id: skill-id }
      {
        weekly-requests: u0,
        weekly-completions: u0,
        demand-ratio: u100,
        last-week-start: stacks-block-height
      }
    )
    
    (var-set total-skills (+ (var-get total-skills) u1))
    (ok true)
  )
)

(define-public (register-skill-provider (skill-id (string-ascii 50)))
  (begin
    (asserts! (skill-exists skill-id) ERR-SKILL-NOT-FOUND)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? skill-providers { skill-id: skill-id, provider: tx-sender })) ERR-SKILL-ALREADY-EXISTS)
    
    (map-set skill-providers
      { skill-id: skill-id, provider: tx-sender }
      {
        certified: false,
        hours-completed: u0,
        average-rating: u0,
        total-services: u0,
        certification-date: u0
      }
    )
    
    ;; Update skill provider count
    (match (map-get? skill-definitions { skill-id: skill-id })
      skill-info
      (map-set skill-definitions
        { skill-id: skill-id }
        (merge skill-info { total-providers: (+ (get total-providers skill-info) u1) })
      )
      false
    )
    
    ;; Add skill to provider's skill list
    (let (
      (current-skills (default-to { skills: (list), total-skills: u0 }
                                  (map-get? provider-skills { provider: tx-sender })))
      (updated-skills (unwrap-panic (as-max-len? (append (get skills current-skills) skill-id) u20)))
    )
      (map-set provider-skills
        { provider: tx-sender }
        {
          skills: updated-skills,
          total-skills: (+ (get total-skills current-skills) u1)
        }
      )
    )
    
    (ok true)
  )
)

(define-public (certify-provider (skill-id (string-ascii 50)) (provider principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (skill-exists skill-id) ERR-SKILL-NOT-FOUND)
    
    (match (map-get? skill-providers { skill-id: skill-id, provider: provider })
      provider-info
      (begin
        (map-set skill-providers
          { skill-id: skill-id, provider: provider }
          (merge provider-info { 
            certified: true,
            certification-date: stacks-block-height 
          })
        )
        (ok true)
      )
      ERR-PROVIDER-NOT-FOUND
    )
  )
)

(define-public (record-service-completion (skill-id (string-ascii 50)) (provider principal) (hours uint) (rating uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED) ;; Only verification contract should call this
    (asserts! (skill-exists skill-id) ERR-SKILL-NOT-FOUND)
    (asserts! (and (>= rating u1) (<= rating u10)) ERR-INVALID-MULTIPLIER)
    
    ;; Update provider stats
    (match (map-get? skill-providers { skill-id: skill-id, provider: provider })
      provider-info
      (let (
        (new-total-services (+ (get total-services provider-info) u1))
        (new-total-hours (+ (get hours-completed provider-info) hours))
        (current-avg (get average-rating provider-info))
        (new-avg (if (is-eq (get total-services provider-info) u0)
                   rating
                   (/ (+ (* current-avg (get total-services provider-info)) rating) new-total-services)))
      )
        (map-set skill-providers
          { skill-id: skill-id, provider: provider }
          (merge provider-info {
            hours-completed: new-total-hours,
            average-rating: new-avg,
            total-services: new-total-services
          })
        )
      )
      false
    )
    
    ;; Update skill stats
    (match (map-get? skill-definitions { skill-id: skill-id })
      skill-info
      (map-set skill-definitions
        { skill-id: skill-id }
        (merge skill-info { 
          total-hours-completed: (+ (get total-hours-completed skill-info) hours) 
        })
      )
      false
    )
    
    ;; Update demand tracking
    (match (map-get? skill-demand-tracking { skill-id: skill-id })
      demand-info
      (map-set skill-demand-tracking
        { skill-id: skill-id }
        (merge demand-info { 
          weekly-completions: (+ (get weekly-completions demand-info) u1) 
        })
      )
      false
    )
    
    (ok true)
  )
)

(define-public (record-service-request (skill-id (string-ascii 50)))
  (begin
    (asserts! (skill-exists skill-id) ERR-SKILL-NOT-FOUND)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    
    ;; Update skill request count
    (match (map-get? skill-definitions { skill-id: skill-id })
      skill-info
      (map-set skill-definitions
        { skill-id: skill-id }
        (merge skill-info { 
          total-requests: (+ (get total-requests skill-info) u1) 
        })
      )
      false
    )
    
    ;; Update weekly demand tracking
    (match (map-get? skill-demand-tracking { skill-id: skill-id })
      demand-info
      (map-set skill-demand-tracking
        { skill-id: skill-id }
        (merge demand-info { 
          weekly-requests: (+ (get weekly-requests demand-info) u1) 
        })
      )
      false
    )
    
    (ok true)
  )
)

(define-public (adjust-multipliers)
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    ;; This is a simplified version - in practice, you'd iterate through skills
    ;; For demo purposes, we'll just return success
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
(define-read-only (get-skill-info (skill-id (string-ascii 50)))
  (map-get? skill-definitions { skill-id: skill-id })
)

(define-read-only (get-current-multiplier (skill-id (string-ascii 50)))
  (match (map-get? skill-definitions { skill-id: skill-id })
    skill-info (some (get current-multiplier skill-info))
    none
  )
)

(define-read-only (get-provider-info (skill-id (string-ascii 50)) (provider principal))
  (map-get? skill-providers { skill-id: skill-id, provider: provider })
)

(define-read-only (get-provider-skills (provider principal))
  (map-get? provider-skills { provider: provider })
)

(define-read-only (get-skill-demand (skill-id (string-ascii 50)))
  (map-get? skill-demand-tracking { skill-id: skill-id })
)

(define-read-only (calculate-credits-earned (skill-id (string-ascii 50)) (hours uint))
  (match (get-current-multiplier skill-id)
    multiplier (some (* hours (/ multiplier u100)))
    none
  )
)

(define-read-only (is-provider-certified-for-skill (skill-id (string-ascii 50)) (provider principal))
  (is-provider-certified skill-id provider)
)

(define-read-only (get-total-skills)
  (var-get total-skills)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)
