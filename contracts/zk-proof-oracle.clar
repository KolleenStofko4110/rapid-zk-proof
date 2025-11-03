;; zk-proof-oracle
;; Feeds and aggregates off-chain data for zk-proof.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-invalid-proof (err u102))
(define-constant err-proof-not-found (err u103))
(define-constant err-proof-expired (err u104))
(define-constant err-already-verified (err u105))
(define-constant err-oracle-not-registered (err u106))
(define-constant err-insufficient-consensus (err u107))
(define-constant err-invalid-data (err u108))
(define-constant err-paused (err u109))
(define-constant err-already-submitted (err u110))

;; Consensus threshold (percentage)
(define-constant consensus-threshold u66) ;; 66% agreement required

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var next-proof-id uint u1)
(define-data-var total-proofs-verified uint u0)
(define-data-var minimum-oracle-stake uint u1000000) ;; 1 STX
(define-data-var oracle-count uint u0)

;; Data Maps
(define-map proofs
  uint
  {
    submitter: principal,
    proof-hash: (buff 32),
    proof-data: (buff 256),
    public-inputs: (buff 128),
    verified: bool,
    verification-count: uint,
    rejection-count: uint,
    created-at: uint,
    expires-at: uint,
    proof-type: (string-ascii 32)
  }
)

(define-map oracles
  principal
  {
    stake-amount: uint,
    reputation-score: uint,
    total-verifications: uint,
    correct-verifications: uint,
    registered-at: uint,
    active: bool
  }
)

(define-map oracle-votes
  { proof-id: uint, oracle: principal }
  { vote: bool, timestamp: uint }
)

(define-map proof-results
  uint
  {
    final-result: bool,
    verification-time: uint,
    participating-oracles: uint
  }
)

(define-map data-feeds
  { feed-id: (string-ascii 64) }
  {
    value: (buff 128),
    timestamp: uint,
    oracle: principal
  }
)

;; Authorization
(define-read-only (is-contract-owner (caller principal))
  (is-eq caller contract-owner)
)

(define-read-only (is-registered-oracle (oracle principal))
  (match (map-get? oracles oracle)
    oracle-info (get active oracle-info)
    false
  )
)

;; Admin Functions
(define-public (set-contract-paused (paused bool))
  (begin
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    (ok (var-set contract-paused paused))
  )
)

(define-public (set-minimum-oracle-stake (stake uint))
  (begin
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    (ok (var-set minimum-oracle-stake stake))
  )
)

;; Oracle Registration
(define-public (register-oracle (stake-amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= stake-amount (var-get minimum-oracle-stake)) err-not-authorized)
    (asserts! (is-none (map-get? oracles tx-sender)) err-already-submitted)
    
    (map-set oracles tx-sender {
      stake-amount: stake-amount,
      reputation-score: u100,
      total-verifications: u0,
      correct-verifications: u0,
      registered-at: stacks-block-height,
      active: true
    })
    
    (var-set oracle-count (+ (var-get oracle-count) u1))
    (ok true)
  )
)

(define-public (deactivate-oracle)
  (let
    (
      (oracle-info (unwrap! (map-get? oracles tx-sender) err-oracle-not-registered))
    )
    (map-set oracles tx-sender (merge oracle-info { active: false }))
    (var-set oracle-count (- (var-get oracle-count) u1))
    (ok true)
  )
)

(define-public (increase-oracle-stake (additional-stake uint))
  (let
    (
      (oracle-info (unwrap! (map-get? oracles tx-sender) err-oracle-not-registered))
      (new-stake (+ (get stake-amount oracle-info) additional-stake))
    )
    (map-set oracles tx-sender (merge oracle-info { stake-amount: new-stake }))
    (ok new-stake)
  )
)

;; Read-Only Functions
(define-read-only (get-proof-details (proof-id uint))
  (map-get? proofs proof-id)
)

(define-read-only (get-proof-result (proof-id uint))
  (map-get? proof-results proof-id)
)

(define-read-only (get-oracle-info (oracle principal))
  (map-get? oracles oracle)
)

(define-read-only (get-oracle-vote (proof-id uint) (oracle principal))
  (map-get? oracle-votes { proof-id: proof-id, oracle: oracle })
)

(define-read-only (get-data-feed (feed-id (string-ascii 64)))
  (map-get? data-feeds { feed-id: feed-id })
)

(define-read-only (get-total-proofs-verified)
  (var-get total-proofs-verified)
)

(define-read-only (get-oracle-count)
  (var-get oracle-count)
)

(define-read-only (calculate-consensus (proof-id uint))
  (match (map-get? proofs proof-id)
    proof-info
      (let
        (
          (total-votes (+ (get verification-count proof-info) (get rejection-count proof-info)))
          (approve-percentage (if (> total-votes u0)
            (/ (* (get verification-count proof-info) u100) total-votes)
            u0
          ))
        )
        approve-percentage
      )
    u0
  )
)

;; Core Proof Functions
(define-public (submit-proof
    (proof-hash (buff 32))
    (proof-data (buff 256))
    (public-inputs (buff 128))
    (expires-at uint)
    (proof-type (string-ascii 32))
  )
  (let
    (
      (proof-id (var-get next-proof-id))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (> expires-at current-block) err-proof-expired)
    
    (map-set proofs proof-id {
      submitter: tx-sender,
      proof-hash: proof-hash,
      proof-data: proof-data,
      public-inputs: public-inputs,
      verified: false,
      verification-count: u0,
      rejection-count: u0,
      created-at: current-block,
      expires-at: expires-at,
      proof-type: proof-type
    })
    
    (var-set next-proof-id (+ proof-id u1))
    (ok proof-id)
  )
)

(define-public (submit-oracle-vote (proof-id uint) (approve bool))
  (let
    (
      (proof (unwrap! (map-get? proofs proof-id) err-proof-not-found))
      (oracle-info (unwrap! (map-get? oracles tx-sender) err-oracle-not-registered))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (get active oracle-info) err-not-authorized)
    (asserts! (not (get verified proof)) err-already-verified)
    (asserts! (<= current-block (get expires-at proof)) err-proof-expired)
    (asserts! (is-none (map-get? oracle-votes { proof-id: proof-id, oracle: tx-sender })) err-already-submitted)
    
    ;; Record vote
    (map-set oracle-votes
      { proof-id: proof-id, oracle: tx-sender }
      { vote: approve, timestamp: current-block }
    )
    
    ;; Update proof counts
    (map-set proofs proof-id
      (merge proof {
        verification-count: (if approve
          (+ (get verification-count proof) u1)
          (get verification-count proof)
        ),
        rejection-count: (if approve
          (get rejection-count proof)
          (+ (get rejection-count proof) u1)
        )
      })
    )
    
    ;; Update oracle stats
    (map-set oracles tx-sender
      (merge oracle-info {
        total-verifications: (+ (get total-verifications oracle-info) u1)
      })
    )
    
    (ok true)
  )
)

(define-public (finalize-proof (proof-id uint))
  (let
    (
      (proof (unwrap! (map-get? proofs proof-id) err-proof-not-found))
      (consensus-pct (calculate-consensus proof-id))
      (proof-approved (>= consensus-pct consensus-threshold))
      (total-votes (+ (get verification-count proof) (get rejection-count proof)))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (not (get verified proof)) err-already-verified)
    (asserts! (>= total-votes u3) err-insufficient-consensus) ;; Minimum 3 votes
    
    ;; Mark proof as verified
    (map-set proofs proof-id (merge proof { verified: true }))
    
    ;; Store result
    (map-set proof-results proof-id {
      final-result: proof-approved,
      verification-time: stacks-block-height,
      participating-oracles: total-votes
    })
    
    ;; Update global stats
    (if proof-approved
      (var-set total-proofs-verified (+ (var-get total-proofs-verified) u1))
      true
    )
    
    (ok proof-approved)
  )
)

;; Data Feed Functions
(define-public (update-data-feed
    (feed-id (string-ascii 64))
    (value (buff 128))
  )
  (let
    (
      (oracle-info (unwrap! (map-get? oracles tx-sender) err-oracle-not-registered))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (get active oracle-info) err-not-authorized)
    
    (map-set data-feeds
      { feed-id: feed-id }
      {
        value: value,
        timestamp: stacks-block-height,
        oracle: tx-sender
      }
    )
    
    (ok true)
  )
)

;; Batch Operations
(define-public (batch-submit-votes (votes (list 10 { proof-id: uint, approve: bool })))
  (begin
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-registered-oracle tx-sender) err-oracle-not-registered)
    (ok (map submit-vote-internal votes))
  )
)

(define-private (submit-vote-internal (vote-data { proof-id: uint, approve: bool }))
  (match (submit-oracle-vote (get proof-id vote-data) (get approve vote-data))
    success true
    error false
  )
)

;; Reputation Management
(define-public (update-oracle-reputation (oracle principal) (correct bool))
  (let
    (
      (oracle-info (unwrap! (map-get? oracles oracle) err-oracle-not-registered))
      (current-score (get reputation-score oracle-info))
      (new-score (if correct
        (+ current-score u1)
        (if (> current-score u0) (- current-score u1) u0)
      ))
      (new-correct-count (if correct
        (+ (get correct-verifications oracle-info) u1)
        (get correct-verifications oracle-info)
      ))
    )
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    
    (map-set oracles oracle
      (merge oracle-info {
        reputation-score: new-score,
        correct-verifications: new-correct-count
      })
    )
    
    (ok new-score)
  )
)

;; Statistics
(define-read-only (get-oracle-statistics)
  {
    total-oracles: (var-get oracle-count),
    total-proofs-verified: (var-get total-proofs-verified),
    minimum-stake: (var-get minimum-oracle-stake),
    consensus-threshold: consensus-threshold
  }
)

;; title: zk-proof-oracle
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

