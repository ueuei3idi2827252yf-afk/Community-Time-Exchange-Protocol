;; time-credit-accounting
;; Automated time credit tracking and exchange for community services

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INSUFFICIENT-BALANCE (err u101))
(define-constant ERR-INVALID-AMOUNT (err u102))
(define-constant ERR-ALREADY-REGISTERED (err u103))
(define-constant ERR-NOT-REGISTERED (err u104))
(define-constant ERR-INVALID-RECIPIENT (err u105))

;; data maps and vars
(define-map credit-balances principal uint)
(define-map member-registry principal bool)
(define-map transaction-history 
  { transaction-id: uint }
  {
    from: principal,
    to: principal,
    amount: uint,
    timestamp: uint,
    description: (string-ascii 200)
  }
)
(define-data-var transaction-counter uint u0)
(define-data-var total-credits uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (is-registered (user principal))
  (default-to false (map-get? member-registry user))
)

(define-private (get-balance (user principal))
  (default-to u0 (map-get? credit-balances user))
)

(define-private (set-balance (user principal) (amount uint))
  (map-set credit-balances user amount)
)

(define-private (is-valid-transfer (from principal) (to principal) (amount uint))
  (and 
    (> amount u0)
    (is-registered from)
    (is-registered to)
    (>= (get-balance from) amount)
    (not (is-eq from to))
  )
)

(define-private (record-transaction (from principal) (to principal) (amount uint) (desc (string-ascii 200)))
  (let (
    (tx-id (+ (var-get transaction-counter) u1))
  )
    (var-set transaction-counter tx-id)
    (map-set transaction-history 
      { transaction-id: tx-id }
      {
        from: from,
        to: to,
        amount: amount,
        timestamp: stacks-block-height,
        description: desc
      }
    )
    (ok tx-id)
  )
)

;; public functions
(define-public (register-member)
  (begin
    (asserts! (not (is-registered tx-sender)) ERR-ALREADY-REGISTERED)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (map-set member-registry tx-sender true)
    (set-balance tx-sender u0)
    (ok true)
  )
)

(define-public (issue-credits (recipient principal) (amount uint) (description (string-ascii 200)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (is-registered recipient) ERR-NOT-REGISTERED)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    
    (let (
      (current-balance (get-balance recipient))
      (new-balance (+ current-balance amount))
    )
      (set-balance recipient new-balance)
      (var-set total-credits (+ (var-get total-credits) amount))
      (unwrap-panic (record-transaction CONTRACT-OWNER recipient amount description))
      (ok new-balance)
    )
  )
)

(define-public (transfer-credits (recipient principal) (amount uint) (description (string-ascii 200)))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-valid-transfer tx-sender recipient amount) ERR-INVALID-RECIPIENT)
    
    (let (
      (sender-balance (get-balance tx-sender))
      (recipient-balance (get-balance recipient))
      (new-sender-balance (- sender-balance amount))
      (new-recipient-balance (+ recipient-balance amount))
    )
      (set-balance tx-sender new-sender-balance)
      (set-balance recipient new-recipient-balance)
      (unwrap-panic (record-transaction tx-sender recipient amount description))
      (ok { sender-balance: new-sender-balance, recipient-balance: new-recipient-balance })
    )
  )
)

(define-public (burn-credits (amount uint) (description (string-ascii 200)))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= (get-balance tx-sender) amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    
    (let (
      (current-balance (get-balance tx-sender))
      (new-balance (- current-balance amount))
    )
      (set-balance tx-sender new-balance)
      (var-set total-credits (- (var-get total-credits) amount))
      (unwrap-panic (record-transaction tx-sender CONTRACT-OWNER amount description))
      (ok new-balance)
    )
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
(define-read-only (get-credit-balance (user principal))
  (get-balance user)
)

(define-read-only (is-member-registered (user principal))
  (is-registered user)
)

(define-read-only (get-total-credits)
  (var-get total-credits)
)

(define-read-only (get-transaction-count)
  (var-get transaction-counter)
)

(define-read-only (get-transaction (tx-id uint))
  (map-get? transaction-history { transaction-id: tx-id })
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)
