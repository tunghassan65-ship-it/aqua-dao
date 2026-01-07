;; AquaDAO - Community Water Resource Management System
;; A decentralized autonomous organization for managing shared water resources
;; including wells, pumps, and distribution systems through democratic governance

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INVALID_AMOUNT (err u101))
(define-constant ERR_MEMBER_NOT_FOUND (err u102))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u103))
(define-constant ERR_VOTING_ENDED (err u104))
(define-constant ERR_VOTING_ONGOING (err u105))
(define-constant ERR_INSUFFICIENT_STAKE (err u106))
(define-constant ERR_ASSET_NOT_FOUND (err u107))
(define-constant ERR_ALREADY_VOTED (err u108))
(define-constant ERR_NOT_MEMBER (err u109))
(define-constant ERR_EMERGENCY_ACTIVE (err u110))
(define-constant ERR_INVALID_STATUS (err u111))

(define-constant MIN_STAKE u1000000) ;; 1 STX minimum stake
(define-constant VOTING_PERIOD u144) ;; ~1 day in blocks
(define-constant QUORUM_PERCENTAGE u30) ;; 30% quorum requirement
(define-constant MAINTENANCE_FEE u100000) ;; 0.1 STX maintenance fee

;; Data Variables
(define-data-var total-members uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var asset-counter uint u0)
(define-data-var maintenance-fund uint u0)
(define-data-var emergency-mode bool false)
(define-data-var dao-inception-block uint u0)

;; Data Maps
;; Member information
(define-map members 
  principal 
  {
    stake-amount: uint,
    join-block: uint,
    voting-power: uint,
    proposals-created: uint,
    last-vote-block: uint,
    is-active: bool
  }
)

;; Governance proposals
(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposal-type: (string-ascii 20), ;; "maintenance", "infrastructure", "governance", "emergency"
    amount-requested: uint,
    start-block: uint,
    end-block: uint,
    yes-votes: uint,
    no-votes: uint,
    total-voting-power: uint,
    executed: bool,
    passed: bool
  }
)

;; Vote tracking
(define-map votes
  { proposal-id: uint, voter: principal }
  { vote: bool, voting-power: uint, block-height: uint }
)

;; Water assets (wells, pumps, distribution points)
(define-map water-assets
  uint
  {
    asset-type: (string-ascii 20), ;; "well", "pump", "distribution", "storage"
    location: (string-ascii 100),
    owner: principal,
    status: (string-ascii 20), ;; "active", "maintenance", "repair", "inactive"
    capacity: uint,
    installation-date: uint,
    last-maintenance: uint,
    maintenance-cost: uint,
    usage-count: uint
  }
)

;; Asset maintenance schedule
(define-map maintenance-schedule
  uint
  {
    asset-id: uint,
    scheduled-block: uint,
    maintenance-type: (string-ascii 50),
    assigned-to: (optional principal),
    completed: bool,
    cost-estimate: uint
  }
)

;; Emergency actions log
(define-map emergency-actions
  uint
  {
    action-type: (string-ascii 50),
    triggered-by: principal,
    trigger-block: uint,
    description: (string-ascii 200),
    resolved: bool,
    resolution-block: (optional uint)
  }
)

;; Private Functions

;; Calculate voting power based on stake amount and membership duration
(define-private (calculate-voting-power (stake uint) (join-block uint))
  (let (
    (membership-duration (- stacks-block-height join-block))
    (duration-bonus (if (> membership-duration u1008) ;; ~1 week bonus
                      (/ membership-duration u144) ;; Bonus per day
                      u0))
  )
    (+ stake duration-bonus)
  )
)

;; Check if proposal has enough votes to pass
(define-private (proposal-passed (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal
    (let (
      (total-votes (+ (get yes-votes proposal) (get no-votes proposal)))
      (quorum-met (>= total-votes 
                     (/ (* (var-get total-members) QUORUM_PERCENTAGE) u100)))
      (majority-yes (> (get yes-votes proposal) (get no-votes proposal)))
    )
      (and quorum-met majority-yes)
    )
    false
  )
)

;; Validate asset status
(define-private (valid-asset-status (status (string-ascii 20)))
  (or 
    (is-eq status "active")
    (is-eq status "maintenance")
    (is-eq status "repair")
    (is-eq status "inactive")
  )
)

;; Calculate maintenance cost based on asset type and age
(define-private (calculate-maintenance-cost (asset-type (string-ascii 20)) (age uint))
  (let (
    (base-cost (if (is-eq asset-type "well") u500000
                 (if (is-eq asset-type "pump") u300000
                 (if (is-eq asset-type "distribution") u200000
                   u100000))))
    (age-factor (/ age u1008)) ;; Age in weeks
  )
    (+ base-cost (* age-factor u10000))
  )
)

;; Public Functions

;; Initialize the DAO
(define-public (initialize-dao)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set dao-inception-block stacks-block-height)
    (ok true)
  )
)

;; Join the DAO by staking STX
(define-public (join-dao (stake-amount uint))
  (let (
    (current-member (map-get? members tx-sender))
  )
    (asserts! (is-none current-member) ERR_NOT_AUTHORIZED)
    (asserts! (>= stake-amount MIN_STAKE) ERR_INSUFFICIENT_STAKE)
    (asserts! (not (var-get emergency-mode)) ERR_EMERGENCY_ACTIVE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Add member
    (map-set members tx-sender {
      stake-amount: stake-amount,
      join-block: stacks-block-height,
      voting-power: (calculate-voting-power stake-amount stacks-block-height),
      proposals-created: u0,
      last-vote-block: u0,
      is-active: true
    })
    
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

;; Leave the DAO and withdraw stake
(define-public (leave-dao)
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_MEMBER_NOT_FOUND))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    (asserts! (not (var-get emergency-mode)) ERR_EMERGENCY_ACTIVE)
    
    ;; Return stake
    (try! (as-contract (stx-transfer? (get stake-amount member-info) 
                                     tx-sender 
                                     tx-sender)))
    
    ;; Deactivate member
    (map-set members tx-sender (merge member-info { is-active: false }))
    (var-set total-members (- (var-get total-members) u1))
    (ok true)
  )
)

;; Create a governance proposal
(define-public (create-proposal 
                 (title (string-ascii 100))
                 (description (string-ascii 500))
                 (proposal-type (string-ascii 20))
                 (amount-requested uint))
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (proposal-id (+ (var-get proposal-counter) u1))
    (voting-period (if (is-eq proposal-type "emergency") u72 VOTING_PERIOD))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    (asserts! (not (var-get emergency-mode)) ERR_EMERGENCY_ACTIVE)
    
    ;; Create proposal
    (map-set proposals proposal-id {
      proposer: tx-sender,
      title: title,
      description: description,
      proposal-type: proposal-type,
      amount-requested: amount-requested,
      start-block: stacks-block-height,
      end-block: (+ stacks-block-height voting-period),
      yes-votes: u0,
      no-votes: u0,
      total-voting-power: u0,
      executed: false,
      passed: false
    })
    
    ;; Update member stats
    (map-set members tx-sender 
      (merge member-info { proposals-created: (+ (get proposals-created member-info) u1) }))
    
    (var-set proposal-counter proposal-id)
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
    (existing-vote (map-get? votes { proposal-id: proposal-id, voter: tx-sender }))
    (voting-power (calculate-voting-power (get stake-amount member-info) (get join-block member-info)))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    (asserts! (is-none existing-vote) ERR_ALREADY_VOTED)
    (asserts! (<= stacks-block-height (get end-block proposal)) ERR_VOTING_ENDED)
    
    ;; Record vote
    (map-set votes { proposal-id: proposal-id, voter: tx-sender } {
      vote: vote,
      voting-power: voting-power,
      block-height: stacks-block-height
    })
    
    ;; Update proposal vote counts
    (if vote
      (map-set proposals proposal-id (merge proposal {
        yes-votes: (+ (get yes-votes proposal) voting-power),
        total-voting-power: (+ (get total-voting-power proposal) voting-power)
      }))
      (map-set proposals proposal-id (merge proposal {
        no-votes: (+ (get no-votes proposal) voting-power),
        total-voting-power: (+ (get total-voting-power proposal) voting-power)
      }))
    )
    
    ;; Update member voting record
    (map-set members tx-sender 
      (merge member-info { last-vote-block: stacks-block-height }))
    
    (ok true)
  )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
  )
    (asserts! (> stacks-block-height (get end-block proposal)) ERR_VOTING_ONGOING)
    (asserts! (not (get executed proposal)) ERR_NOT_AUTHORIZED)
    (asserts! (proposal-passed proposal-id) ERR_NOT_AUTHORIZED)
    
    ;; Mark as executed and passed
    (map-set proposals proposal-id (merge proposal {
      executed: true,
      passed: true
    }))
    
    ;; Execute proposal based on type
    (if (is-eq (get proposal-type proposal) "maintenance")
      (begin
        (var-set maintenance-fund (+ (var-get maintenance-fund) (get amount-requested proposal)))
        (ok true)
      )
      (ok true) ;; Other proposal types would be handled here
    )
  )
)

;; Register a new water asset
(define-public (register-water-asset
                 (asset-type (string-ascii 20))
                 (location (string-ascii 100))
                 (capacity uint))
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (asset-id (+ (var-get asset-counter) u1))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    
    (map-set water-assets asset-id {
      asset-type: asset-type,
      location: location,
      owner: tx-sender,
      status: "active",
      capacity: capacity,
      installation-date: stacks-block-height,
      last-maintenance: stacks-block-height,
      maintenance-cost: u0,
      usage-count: u0
    })
    
    (var-set asset-counter asset-id)
    (ok asset-id)
  )
)

;; Update water asset status
(define-public (update-asset-status (asset-id uint) (new-status (string-ascii 20)))
  (let (
    (asset (unwrap! (map-get? water-assets asset-id) ERR_ASSET_NOT_FOUND))
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    (asserts! (valid-asset-status new-status) ERR_INVALID_STATUS)
    (asserts! (or (is-eq tx-sender (get owner asset)) 
                  (is-eq tx-sender CONTRACT_OWNER)) ERR_NOT_AUTHORIZED)
    
    (map-set water-assets asset-id (merge asset {
      status: new-status,
      last-maintenance: (if (is-eq new-status "maintenance") 
                           stacks-block-height 
                           (get last-maintenance asset))
    }))
    
    (ok true)
  )
)

;; Contribute to maintenance fund
(define-public (contribute-to-maintenance (amount uint))
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer contribution to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Add to maintenance fund
    (var-set maintenance-fund (+ (var-get maintenance-fund) amount))
    (ok true)
  )
)

;; Request emergency action
(define-public (request-emergency-action 
                 (action-type (string-ascii 50))
                 (description (string-ascii 200)))
  (let (
    (member-info (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
  )
    (asserts! (get is-active member-info) ERR_NOT_MEMBER)
    
    ;; Activate emergency mode
    (var-set emergency-mode true)
    
    ;; Log emergency action
    (map-set emergency-actions (var-get asset-counter) {
      action-type: action-type,
      triggered-by: tx-sender,
      trigger-block: stacks-block-height,
      description: description,
      resolved: false,
      resolution-block: none
    })
    
    (ok true)
  )
)

;; Resolve emergency (only contract owner)
(define-public (resolve-emergency)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set emergency-mode false)
    (ok true)
  )
)

;; Read-Only Functions

;; Get member information
(define-read-only (get-member-info (member principal))
  (map-get? members member)
)

;; Get proposal details
(define-read-only (get-proposal-details (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get asset information
(define-read-only (get-asset-info (asset-id uint))
  (map-get? water-assets asset-id)
)

;; Get DAO statistics
(define-read-only (get-dao-stats)
  {
    total-members: (var-get total-members),
    total-proposals: (var-get proposal-counter),
    total-assets: (var-get asset-counter),
    maintenance-fund: (var-get maintenance-fund),
    emergency-mode: (var-get emergency-mode),
    inception-block: (var-get dao-inception-block)
  }
)

;; Get vote information
(define-read-only (get-vote-info (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Check if proposal voting is active
(define-read-only (is-voting-active (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal
    (<= stacks-block-height (get end-block proposal))
    false
  )
)

;; Get maintenance fund balance
(define-read-only (get-maintenance-fund-balance)
  (var-get maintenance-fund)
)

