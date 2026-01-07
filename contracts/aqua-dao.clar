;; title: aqua-dao
;; version: 1.0.0
;; summary: Tokenized Water Rights DAO for Fair Farm Allocation
;; description: A decentralized autonomous organization that manages tokenized water rights,
;;              ensuring fair allocation and distribution of water resources across farms.

;; === FUNGIBLE TOKEN DEFINITION ===
(define-fungible-token aqua-token)

;; === CONSTANTS ===
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-proposal-not-found (err u105))
(define-constant err-voting-ended (err u106))
(define-constant err-voting-active (err u107))
(define-constant err-already-voted (err u108))
(define-constant err-insufficient-tokens (err u109))
(define-constant err-farm-not-registered (err u110))
(define-constant err-farm-already-registered (err u111))
(define-constant err-invalid-proposal (err u112))
(define-constant err-quorum-not-met (err u113))

;; Governance constants
(define-constant min-proposal-threshold u1000) ;; Minimum tokens to create proposal
(define-constant voting-period u144) ;; ~24 hours in blocks (10min blocks)
(define-constant quorum-threshold u5000) ;; Minimum participation for valid vote
(define-constant proposal-deposit u100) ;; Tokens required to submit proposal

;; === DATA VARIABLES ===
(define-data-var contract-initialized bool false)
(define-data-var total-water-rights uint u0)
(define-data-var next-proposal-id uint u1)
(define-data-var emergency-mode bool false)
(define-data-var current-season uint u1) ;; 1=Spring, 2=Summer, 3=Fall, 4=Winter

;; === DATA MAPS ===

;; Farm registration and information
(define-map farms
  { farm-id: principal }
  {
    name: (string-ascii 64),
    location: (string-ascii 128),
    size-acres: uint,
    crop-type: (string-ascii 32),
    registered-at: uint,
    status: (string-ascii 16), ;; "active", "inactive", "suspended"
    water-efficiency-score: uint ;; 0-100 rating
  }
)

;; Water rights allocation per farm
(define-map water-allocations
  { farm-id: principal, season: uint }
  {
    allocated-amount: uint,
    used-amount: uint,
    last-updated: uint,
    allocation-type: (string-ascii 16) ;; "regular", "emergency", "bonus"
  }
)

;; Governance proposals
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 128),
    description: (string-ascii 512),
    proposal-type: (string-ascii 32), ;; "allocation", "emergency", "parameter"
    target-farm: (optional principal),
    requested-amount: uint,
    created-at: uint,
    voting-ends-at: uint,
    status: (string-ascii 16), ;; "active", "passed", "rejected", "executed"
    yes-votes: uint,
    no-votes: uint,
    total-voters: uint
  }
)

;; Individual votes on proposals
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool, ;; true = yes, false = no
    weight: uint,
    voted-at: uint
  }
)

;; Water usage tracking
(define-map water-usage-history
  { farm-id: principal, season: uint, week: uint }
  {
    amount-used: uint,
    efficiency-rating: uint,
    recorded-at: uint
  }
)

;; Emergency water reserves
(define-map emergency-reserves
  { season: uint }
  {
    total-reserve: uint,
    allocated-reserve: uint,
    last-updated: uint
  }
)

;; === PUBLIC FUNCTIONS ===

;; Initialize contract with initial parameters
(define-public (initialize-contract (initial-water-supply uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (var-get contract-initialized)) err-unauthorized)
    
    ;; Mint initial water tokens to contract owner
    (try! (ft-mint? aqua-token initial-water-supply contract-owner))
    
    ;; Set initial emergency reserves for current season
    (map-set emergency-reserves
      { season: (var-get current-season) }
      {
        total-reserve: (/ initial-water-supply u10), ;; 10% of supply as emergency
        allocated-reserve: u0,
        last-updated: burn-block-height
      }
    )
    
    (var-set total-water-rights initial-water-supply)
    (var-set contract-initialized true)
    (ok true)
  )
)

;; Register a new farm in the system
(define-public (register-farm
    (name (string-ascii 64))
    (location (string-ascii 128))
    (size-acres uint)
    (crop-type (string-ascii 32))
    (efficiency-score uint))
  (begin
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (is-none (map-get? farms { farm-id: tx-sender })) err-farm-already-registered)
    (asserts! (<= efficiency-score u100) err-invalid-amount)
    (asserts! (> size-acres u0) err-invalid-amount)
    
    (map-set farms
      { farm-id: tx-sender }
      {
        name: name,
        location: location,
        size-acres: size-acres,
        crop-type: crop-type,
        registered-at: burn-block-height,
        status: "active",
        water-efficiency-score: efficiency-score
      }
    )
    
    ;; Grant initial water allocation based on farm size and efficiency
    (let ((initial-allocation (* size-acres (+ u10 (/ efficiency-score u10)))))
      (map-set water-allocations
        { farm-id: tx-sender, season: (var-get current-season) }
        {
          allocated-amount: initial-allocation,
          used-amount: u0,
          last-updated: burn-block-height,
          allocation-type: "regular"
        }
      )
      
      ;; Mint initial water tokens to farm
      (try! (ft-mint? aqua-token initial-allocation tx-sender))
    )
    
    (ok true)
  )
)

;; Create a new governance proposal
(define-public (create-proposal
    (title (string-ascii 128))
    (description (string-ascii 512))
    (proposal-type (string-ascii 32))
    (target-farm (optional principal))
    (requested-amount uint))
  (let (
    (proposer-balance (ft-get-balance aqua-token tx-sender))
    (proposal-id (var-get next-proposal-id))
  )
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (>= proposer-balance min-proposal-threshold) err-insufficient-tokens)
    (asserts! (> requested-amount u0) err-invalid-amount)
    
    ;; Lock proposal deposit
    (try! (ft-transfer? aqua-token proposal-deposit tx-sender (as-contract tx-sender)))
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        proposer: tx-sender,
        title: title,
        description: description,
        proposal-type: proposal-type,
        target-farm: target-farm,
        requested-amount: requested-amount,
        created-at: burn-block-height,
        voting-ends-at: (+ burn-block-height voting-period),
        status: "active",
        yes-votes: u0,
        no-votes: u0,
        total-voters: u0
      }
    )
    
    (var-set next-proposal-id (+ proposal-id u1))
    (ok proposal-id)
  )
)

;; Vote on an active proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
    (voter-balance (ft-get-balance aqua-token tx-sender))
    (existing-vote (map-get? votes { proposal-id: proposal-id, voter: tx-sender }))
  )
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (is-eq (get status proposal) "active") err-voting-ended)
    (asserts! (<= burn-block-height (get voting-ends-at proposal)) err-voting-ended)
    (asserts! (is-none existing-vote) err-already-voted)
    (asserts! (> voter-balance u0) err-insufficient-tokens)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        vote: vote,
        weight: voter-balance,
        voted-at: burn-block-height
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal
        {
          yes-votes: (if vote (+ (get yes-votes proposal) voter-balance) (get yes-votes proposal)),
          no-votes: (if vote (get no-votes proposal) (+ (get no-votes proposal) voter-balance)),
          total-voters: (+ (get total-voters proposal) u1)
        }
      )
    )
    
    (ok true)
  )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
    (total-votes (+ (get yes-votes proposal) (get no-votes proposal)))
  )
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (is-eq (get status proposal) "active") err-invalid-proposal)
    (asserts! (> burn-block-height (get voting-ends-at proposal)) err-voting-active)
    (asserts! (>= total-votes quorum-threshold) err-quorum-not-met)
    
    ;; Check if proposal passed (yes votes > no votes)
    (if (> (get yes-votes proposal) (get no-votes proposal))
      (begin
        ;; Execute proposal based on type
        (try! (if (is-eq (get proposal-type proposal) "allocation")
          (execute-allocation-proposal proposal)
          (if (is-eq (get proposal-type proposal) "emergency")
            (execute-emergency-proposal proposal)
            (ok true) ;; Other proposal types
          )
        ))
        
        ;; Mark proposal as executed
        (map-set proposals
          { proposal-id: proposal-id }
          (merge proposal { status: "executed" })
        )
        
        ;; Return deposit to proposer
        (try! (as-contract (ft-transfer? aqua-token proposal-deposit tx-sender (get proposer proposal))))
        (ok true)
      )
      (begin
        ;; Mark proposal as rejected
        (map-set proposals
          { proposal-id: proposal-id }
          (merge proposal { status: "rejected" })
        )
        ;; Keep deposit (penalty for failed proposal)
        (ok false)
      )
    )
  )
)

;; Transfer water rights between farms
(define-public (transfer-water-rights (recipient principal) (amount uint))
  (begin
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (not (var-get emergency-mode)) err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Verify both parties are registered farms
    (asserts! (is-some (map-get? farms { farm-id: tx-sender })) err-farm-not-registered)
    (asserts! (is-some (map-get? farms { farm-id: recipient })) err-farm-not-registered)
    
    ;; Transfer tokens
    (try! (ft-transfer? aqua-token amount tx-sender recipient))
    (ok true)
  )
)

;; Record water usage for tracking and efficiency
(define-public (record-water-usage (amount uint) (week uint))
  (let (
    (farm-info (unwrap! (map-get? farms { farm-id: tx-sender }) err-farm-not-registered))
    (current-allocation (map-get? water-allocations { farm-id: tx-sender, season: (var-get current-season) }))
  )
    (asserts! (var-get contract-initialized) err-unauthorized)
    (asserts! (is-eq (get status farm-info) "active") err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Record usage
    (map-set water-usage-history
      { farm-id: tx-sender, season: (var-get current-season), week: week }
      {
        amount-used: amount,
        efficiency-rating: (calculate-efficiency-rating amount (get size-acres farm-info)),
        recorded-at: burn-block-height
      }
    )
    
    ;; Update allocation used amount
    (match current-allocation
      some-allocation
      (begin
        (map-set water-allocations
          { farm-id: tx-sender, season: (var-get current-season) }
          (merge some-allocation
            {
              used-amount: (+ (get used-amount some-allocation) amount),
              last-updated: burn-block-height
            }
          )
        )
        true
      )
      true ;; No current allocation found, just record usage
    )
    
    (ok true)
  )
)

;; Emergency water allocation during droughts
(define-public (emergency-water-allocation (farm-id principal) (amount uint))
  (let (
    (reserve (unwrap! (map-get? emergency-reserves { season: (var-get current-season) }) err-not-found))
    (farm-info (unwrap! (map-get? farms { farm-id: farm-id }) err-farm-not-registered))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (var-get emergency-mode) err-unauthorized)
    (asserts! (<= amount (- (get total-reserve reserve) (get allocated-reserve reserve))) err-insufficient-balance)
    
    ;; Allocate from emergency reserve
    (map-set emergency-reserves
      { season: (var-get current-season) }
      (merge reserve
        {
          allocated-reserve: (+ (get allocated-reserve reserve) amount),
          last-updated: burn-block-height
        }
      )
    )
    
    ;; Create emergency allocation
    (map-set water-allocations
      { farm-id: farm-id, season: (var-get current-season) }
      {
        allocated-amount: amount,
        used-amount: u0,
        last-updated: burn-block-height,
        allocation-type: "emergency"
      }
    )
    
    ;; Mint emergency tokens
    (try! (ft-mint? aqua-token amount farm-id))
    (ok true)
  )
)

;; Administrative functions
(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))
  )
)

(define-public (advance-season)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (let ((next-season (if (is-eq (var-get current-season) u4) u1 (+ (var-get current-season) u1))))
      (var-set current-season next-season)
      
      ;; Initialize emergency reserves for new season
      (map-set emergency-reserves
        { season: next-season }
        {
          total-reserve: (/ (ft-get-supply aqua-token) u10),
          allocated-reserve: u0,
          last-updated: burn-block-height
        }
      )
      (ok next-season)
    )
  )
)

;; === READ-ONLY FUNCTIONS ===

;; Get farm information
(define-read-only (get-farm-info (farm-id principal))
  (map-get? farms { farm-id: farm-id })
)

;; Get water allocation for farm and season
(define-read-only (get-water-allocation (farm-id principal) (season uint))
  (map-get? water-allocations { farm-id: farm-id, season: season })
)

;; Get current water allocation for farm
(define-read-only (get-current-allocation (farm-id principal))
  (map-get? water-allocations { farm-id: farm-id, season: (var-get current-season) })
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get vote details
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get water usage history
(define-read-only (get-usage-history (farm-id principal) (season uint) (week uint))
  (map-get? water-usage-history { farm-id: farm-id, season: season, week: week })
)

;; Get emergency reserves
(define-read-only (get-emergency-reserves (season uint))
  (map-get? emergency-reserves { season: season })
)

;; Get contract status
(define-read-only (get-contract-status)
  {
    initialized: (var-get contract-initialized),
    emergency-mode: (var-get emergency-mode),
    current-season: (var-get current-season),
    total-water-rights: (var-get total-water-rights),
    next-proposal-id: (var-get next-proposal-id),
    total-supply: (ft-get-supply aqua-token)
  }
)

;; Get user balance
(define-read-only (get-balance (user principal))
  (ft-get-balance aqua-token user)
)

;; Get total token supply
(define-read-only (get-total-supply)
  (ft-get-supply aqua-token)
)

;; === PRIVATE FUNCTIONS ===

;; Execute allocation proposal
(define-private (execute-allocation-proposal (proposal (tuple (proposer principal) (title (string-ascii 128)) (description (string-ascii 512)) (proposal-type (string-ascii 32)) (target-farm (optional principal)) (requested-amount uint) (created-at uint) (voting-ends-at uint) (status (string-ascii 16)) (yes-votes uint) (no-votes uint) (total-voters uint))))
  (let (
    (target (unwrap! (get target-farm proposal) err-invalid-proposal))
    (amount (get requested-amount proposal))
  )
    ;; Verify target farm exists
    (asserts! (is-some (map-get? farms { farm-id: target })) err-farm-not-registered)
    
    ;; Update water allocation
    (let ((current-allocation (default-to
      {
        allocated-amount: u0,
        used-amount: u0,
        last-updated: burn-block-height,
        allocation-type: "regular"
      }
      (map-get? water-allocations { farm-id: target, season: (var-get current-season) })
    )))
      (map-set water-allocations
        { farm-id: target, season: (var-get current-season) }
        (merge current-allocation
          {
            allocated-amount: (+ (get allocated-amount current-allocation) amount),
            last-updated: burn-block-height,
            allocation-type: "governance"
          }
        )
      )
      
      ;; Mint additional tokens
      (ft-mint? aqua-token amount target)
    )
  )
)

;; Execute emergency proposal
(define-private (execute-emergency-proposal (proposal (tuple (proposer principal) (title (string-ascii 128)) (description (string-ascii 512)) (proposal-type (string-ascii 32)) (target-farm (optional principal)) (requested-amount uint) (created-at uint) (voting-ends-at uint) (status (string-ascii 16)) (yes-votes uint) (no-votes uint) (total-voters uint))))
  (begin
    ;; Toggle emergency mode based on proposal
    (var-set emergency-mode true)
    (ok true)
  )
)

;; Calculate efficiency rating based on usage and farm size
(define-private (calculate-efficiency-rating (water-used uint) (farm-size uint))
  (let ((usage-per-acre (/ water-used farm-size)))
    (if (<= usage-per-acre u50) u100 ;; Very efficient
      (if (<= usage-per-acre u75) u80  ;; Good efficiency  
        (if (<= usage-per-acre u100) u60 ;; Average efficiency
          (if (<= usage-per-acre u150) u40 ;; Below average
            u20 ;; Poor efficiency
          )
        )
      )
    )
  )
)

