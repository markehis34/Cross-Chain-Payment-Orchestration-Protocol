;; Cross-Chain Payment Orchestration Protocol
;; A decentralized system for orchestrating payments across multiple blockchain networks

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_PAYMENT_NOT_FOUND (err u101))
(define-constant ERR_PAYMENT_ALREADY_EXISTS (err u102))
(define-constant ERR_INSUFFICIENT_FUNDS (err u103))
(define-constant ERR_PAYMENT_EXPIRED (err u104))
(define-constant ERR_PAYMENT_ALREADY_EXECUTED (err u105))
(define-constant ERR_INVALID_PROOF (err u106))
(define-constant ERR_CHAIN_NOT_SUPPORTED (err u107))
(define-constant ERR_INVALID_AMOUNT (err u108))

;; Payment timeout in sequence numbers (24 hours worth of activity)
(define-constant PAYMENT_TIMEOUT u144)

;; Global sequence counter for time simulation
(define-data-var global-sequence uint u0)

;; Data structures
(define-map payments
  { payment-id: (buff 32) }
  {
    sender: principal,
    recipient: principal,
    source-chain: (string-ascii 20),
    destination-chain: (string-ascii 20),
    amount: uint,
    token-contract: (optional principal),
    status: (string-ascii 20),
    created-at: uint,
    expires-at: uint,
    proof-hash: (optional (buff 32)),
    nonce: uint
  }
)

(define-map payment-proofs
  { proof-hash: (buff 32) }
  {
    merkle-root: (buff 32),
    merkle-proof: (list 10 (buff 32)),
    transaction-hash: (buff 32),
    chain-id: (string-ascii 20)
  }
)

(define-map supported-chains
  { chain-id: (string-ascii 20) }
  {
    enabled: bool,
    validator-threshold: uint,
    fee-rate: uint
  }
)

(define-map chain-validators
  { chain-id: (string-ascii 20), validator: principal }
  { active: bool, stake: uint }
)

(define-map user-nonces
  { user: principal }
  { nonce: uint }
)

;; Payment escrow balances
(define-map escrow-balances
  { user: principal, token: (optional principal) }
  { balance: uint }
)

;; Global state
(define-data-var total-payments uint u0)
(define-data-var protocol-fee-rate uint u250) ;; 2.5% in basis points

;; Initialize supported chains
(map-set supported-chains 
  { chain-id: "stacks-mainnet" }
  { enabled: true, validator-threshold: u3, fee-rate: u100 }
)

(map-set supported-chains 
  { chain-id: "ethereum" }
  { enabled: true, validator-threshold: u5, fee-rate: u200 }
)

(map-set supported-chains 
  { chain-id: "bitcoin" }
  { enabled: true, validator-threshold: u7, fee-rate: u300 }
)

;; Helper functions
(define-private (get-current-time)
  (var-get global-sequence)
)

(define-private (increment-time)
  (let ((current-time (var-get global-sequence)))
    (var-set global-sequence (+ current-time u1))
    (+ current-time u1)
  )
)

(define-private (get-user-nonce (user principal))
  (default-to u0 (get nonce (map-get? user-nonces { user: user })))
)

(define-private (increment-user-nonce (user principal))
  (let ((current-nonce (get-user-nonce user)))
    (map-set user-nonces 
      { user: user } 
      { nonce: (+ current-nonce u1) }
    )
    (+ current-nonce u1)
  )
)

(define-private (generate-payment-id (sender principal) (nonce uint))
  (keccak256 (concat 
    (concat 
      (unwrap-panic (to-consensus-buff? sender))
      (unwrap-panic (to-consensus-buff? nonce))
    )
    (unwrap-panic (to-consensus-buff? (get-current-time)))
  ))
)

(define-private (is-chain-supported (chain-identifier (string-ascii 20)))
  (match (map-get? supported-chains { chain-id: chain-identifier })
    chain-info (get enabled chain-info)
    false
  )
)

(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get protocol-fee-rate)) u10000)
)

;; Public functions

;; Initialize a cross-chain payment
(define-public (initiate-payment 
  (recipient principal)
  (source-chain (string-ascii 20))
  (destination-chain (string-ascii 20))
  (amount uint)
  (token-contract (optional principal))
)
  (let (
    (sender tx-sender)
    (nonce (increment-user-nonce sender))
    (payment-id (generate-payment-id sender nonce))
    (current-time (increment-time))
    (expires-at (+ current-time PAYMENT_TIMEOUT))
    (fee (calculate-fee amount))
    (total-amount (+ amount fee))
  )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (is-chain-supported source-chain) ERR_CHAIN_NOT_SUPPORTED)
    (asserts! (is-chain-supported destination-chain) ERR_CHAIN_NOT_SUPPORTED)
    (asserts! (is-none (map-get? payments { payment-id: payment-id })) ERR_PAYMENT_ALREADY_EXISTS)

    ;; Handle STX or token transfer to escrow
    (if (is-none token-contract)
      ;; STX payment
      (try! (stx-transfer? total-amount sender (as-contract tx-sender)))
      ;; Token payment (would need token contract interface)
      (begin
        ;; For demonstration - in practice would call token contract
        (try! (stx-transfer? total-amount sender (as-contract tx-sender)))
      )
    )

    ;; Create payment record
    (map-set payments 
      { payment-id: payment-id }
      {
        sender: sender,
        recipient: recipient,
        source-chain: source-chain,
        destination-chain: destination-chain,
        amount: amount,
        token-contract: token-contract,
        status: "initiated",
        created-at: current-time,
        expires-at: expires-at,
        proof-hash: none,
        nonce: nonce
      }
    )

    ;; Update escrow balance
    (let ((current-balance (default-to u0 (get balance (map-get? escrow-balances { user: sender, token: token-contract })))))
      (map-set escrow-balances 
        { user: sender, token: token-contract }
        { balance: (+ current-balance total-amount) }
      )
    )

    (var-set total-payments (+ (var-get total-payments) u1))
    (ok payment-id)
  )
)

;; Submit proof of payment execution on destination chain
(define-public (submit-proof
  (payment-id (buff 32))
  (merkle-root (buff 32))
  (merkle-proof (list 10 (buff 32)))
  (transaction-hash (buff 32))
  (chain-identifier (string-ascii 20))
)
  (let (
    (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
    (proof-hash (keccak256 (concat merkle-root transaction-hash)))
  )
    (asserts! (is-eq (get status payment) "initiated") ERR_PAYMENT_ALREADY_EXECUTED)
    (asserts! (< (get-current-time) (get expires-at payment)) ERR_PAYMENT_EXPIRED)
    (asserts! (is-eq chain-identifier (get destination-chain payment)) ERR_INVALID_PROOF)

    ;; Store proof
    (map-set payment-proofs
      { proof-hash: proof-hash }
      {
        merkle-root: merkle-root,
        merkle-proof: merkle-proof,
        transaction-hash: transaction-hash,
        chain-id: chain-identifier
      }
    )

    ;; Update payment status
    (map-set payments 
      { payment-id: payment-id }
      (merge payment { 
        status: "proof-submitted",
        proof-hash: (some proof-hash)
      })
    )

    (ok true)
  )
)

;; Validate and execute payment completion
(define-public (complete-payment (payment-id (buff 32)))
  (let (
    (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
    (proof-hash (unwrap! (get proof-hash payment) ERR_INVALID_PROOF))
  )
    (asserts! (is-eq (get status payment) "proof-submitted") ERR_PAYMENT_ALREADY_EXECUTED)
    (asserts! (< (get-current-time) (get expires-at payment)) ERR_PAYMENT_EXPIRED)

    ;; In a real implementation, this would validate the merkle proof
    ;; For now, we'll simulate validation by checking if proof exists
    (asserts! (is-some (map-get? payment-proofs { proof-hash: proof-hash })) ERR_INVALID_PROOF)

    ;; Release funds to recipient
    (if (is-none (get token-contract payment))
      ;; STX payment
      (try! (as-contract (stx-transfer? (get amount payment) tx-sender (get recipient payment))))
      ;; Token payment - would call token contract
      (try! (as-contract (stx-transfer? (get amount payment) tx-sender (get recipient payment))))
    )

    ;; Update payment status
    (map-set payments 
      { payment-id: payment-id }
      (merge payment { status: "completed" })
    )

    ;; Update escrow balance
    (let (
      (sender (get sender payment))
      (token (get token-contract payment))
      (amount (get amount payment))
      (fee (calculate-fee amount))
      (current-balance (default-to u0 (get balance (map-get? escrow-balances { user: sender, token: token }))))
    )
      (map-set escrow-balances 
        { user: sender, token: token }
        { balance: (- current-balance (+ amount fee)) }
      )
    )

    (ok true)
  )
)

;; Refund expired payment
(define-public (refund-payment (payment-id (buff 32)))
  (let (
    (payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
    (sender (get sender payment))
  )
    (asserts! (or 
      (is-eq tx-sender sender)
      (is-eq tx-sender CONTRACT_OWNER)
    ) ERR_UNAUTHORIZED)
    (asserts! (>= (get-current-time) (get expires-at payment)) ERR_PAYMENT_EXPIRED)
    (asserts! (not (is-eq (get status payment) "completed")) ERR_PAYMENT_ALREADY_EXECUTED)

    ;; Refund to sender
    (let ((total-refund (+ (get amount payment) (calculate-fee (get amount payment)))))
      (if (is-none (get token-contract payment))
        ;; STX refund
        (try! (as-contract (stx-transfer? total-refund tx-sender sender)))
        ;; Token refund
        (try! (as-contract (stx-transfer? total-refund tx-sender sender)))
      )
    )

    ;; Update payment status
    (map-set payments 
      { payment-id: payment-id }
      (merge payment { status: "refunded" })
    )

    (ok true)
  )
)

;; Admin functions

;; Add or update supported chain
(define-public (update-supported-chain 
  (chain-identifier (string-ascii 20))
  (enabled bool)
  (validator-threshold uint)
  (fee-rate uint)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set supported-chains 
      { chain-id: chain-identifier }
      {
        enabled: enabled,
        validator-threshold: validator-threshold,
        fee-rate: fee-rate
      }
    )
    (ok true)
  )
)

;; Update protocol fee rate
(define-public (set-protocol-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-rate u1000) ERR_INVALID_AMOUNT) ;; Max 10%
    (var-set protocol-fee-rate new-rate)
    (ok true)
  )
)

;; Read-only functions

;; Get payment details
(define-read-only (get-payment (payment-id (buff 32)))
  (map-get? payments { payment-id: payment-id })
)

;; Get supported chain info
(define-read-only (get-chain-info (chain-identifier (string-ascii 20)))
  (map-get? supported-chains { chain-id: chain-identifier })
)

;; Get user's escrow balance
(define-read-only (get-escrow-balance (user principal) (token (optional principal)))
  (default-to u0 (get balance (map-get? escrow-balances { user: user, token: token })))
)

;; Get protocol stats
(define-read-only (get-protocol-stats)
  {
    total-payments: (var-get total-payments),
    fee-rate: (var-get protocol-fee-rate)
  }
)

;; Get user nonce
(define-read-only (get-nonce (user principal))
  (get-user-nonce user)
)

;; Check if payment is expired
(define-read-only (is-payment-expired (payment-id (buff 32)))
  (match (map-get? payments { payment-id: payment-id })
    payment (>= (get-current-time) (get expires-at payment))
    false
  )
)

;; Get current sequence time
(define-read-only (get-sequence-time)
  (get-current-time)
)