;; Microtransaction Network
;; A smart contract for handling sub-cent payments, tipping, and pay-per-use services
;; Uses manual timestamp management instead of block-height

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-channel-not-open (err u105))
(define-constant err-channel-expired (err u106))
(define-constant err-invalid-signature (err u107))
(define-constant err-service-inactive (err u108))
(define-constant err-already-exists (err u109))
(define-constant err-channel-dispute (err u110))
(define-constant err-batch-size-exceeded (err u111))

;; Channel Status
(define-constant STATUS-OPEN u1)
(define-constant STATUS-ACTIVE u2)
(define-constant STATUS-SETTLING u3)
(define-constant STATUS-CLOSED u4)
(define-constant STATUS-DISPUTED u5)

;; Data Variables
(define-data-var channel-nonce uint u0)
(define-data-var service-nonce uint u0)
(define-data-var min-channel-deposit uint u1000) ;; Minimum 1000 micro-STX
(define-data-var max-channel-duration uint u2592000) ;; 30 days in seconds
(define-data-var platform-fee-bps uint u25) ;; 0.25% = 25 basis points
(define-data-var dispute-period uint u86400) ;; 24 hours in seconds
(define-data-var max-batch-size uint u50) ;; Max payments per batch

;; Maps

;; Payment Channels for off-chain microtransactions
(define-map payment-channels
  uint ;; channel-id
  {
    sender: principal,
    recipient: principal,
    deposit: uint,
    withdrawn: uint,
    balance: uint,
    nonce: uint,
    opened-at: uint,
    expires-at: uint,
    closed-at: uint,
    status: uint,
    last-update: uint
  }
)

;; Service Providers (content creators, API providers, etc.)
(define-map service-providers
  principal
  {
    is-active: bool,
    total-earned: uint,
    total-transactions: uint,
    service-name: (string-ascii 64),
    price-per-unit: uint, ;; micro-STX per unit
    registered-at: uint,
    reputation-score: uint
  }
)

;; Services offered by providers
(define-map services
  uint ;; service-id
  {
    provider: principal,
    name: (string-ascii 128),
    description: (string-ascii 256),
    price-per-unit: uint,
    unit-type: (string-ascii 32), ;; "view", "api-call", "second", "mb"
    is-active: bool,
    total-revenue: uint,
    total-uses: uint,
    created-at: uint
  }
)

;; Microtransaction records (on-chain)
(define-map microtransactions
  { user: principal, tx-index: uint }
  {
    service-id: uint,
    provider: principal,
    amount: uint,
    units: uint,
    timestamp: uint,
    tx-type: (string-ascii 20) ;; "direct", "channel", "tip"
  }
)

(define-map user-tx-count
  principal
  uint
)

;; Subscription tracking
(define-map subscriptions
  { user: principal, provider: principal }
  {
    is-active: bool,
    amount-per-period: uint,
    last-payment: uint,
    next-payment: uint,
    period-seconds: uint,
    total-paid: uint,
    started-at: uint
  }
)

;; Tipping records
(define-map tips
  { tipper: principal, recipient: principal }
  uint ;; total-tipped
)

;; User balances (prepaid accounts)
(define-map user-balances
  principal
  uint
)

;; User channels tracking
(define-map user-sender-channels
  { user: principal, index: uint }
  uint ;; channel-id
)

(define-map user-sender-channel-count
  principal
  uint
)

(define-map user-recipient-channels
  { user: principal, index: uint }
  uint ;; channel-id
)

(define-map user-recipient-channel-count
  principal
  uint
)

;; Batch payment tracking
(define-map batch-payments
  uint ;; batch-id
  {
    payer: principal,
    total-amount: uint,
    payment-count: uint,
    executed-at: uint,
    success: bool
  }
)

(define-data-var batch-nonce uint u0)

;; Protocol statistics
(define-data-var total-channels uint u0)
(define-data-var total-volume uint u0)
(define-data-var total-transactions uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var active-services uint u0)
(define-data-var active-providers uint u0)

;; Private Helper Functions

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-bps)) u10000)
)

(define-private (increment-user-tx-count (user principal))
  (let ((current (default-to u0 (map-get? user-tx-count user))))
    (map-set user-tx-count user (+ current u1))
    current
  )
)

(define-private (increment-sender-channel-count (user principal))
  (let ((current (default-to u0 (map-get? user-sender-channel-count user))))
    (map-set user-sender-channel-count user (+ current u1))
    current
  )
)

(define-private (increment-recipient-channel-count (user principal))
  (let ((current (default-to u0 (map-get? user-recipient-channel-count user))))
    (map-set user-recipient-channel-count user (+ current u1))
    current
  )
)

;; Public Functions - Service Provider Management

(define-public (register-service-provider 
  (service-name (string-ascii 64))
  (price-per-unit uint)
  (current-time uint))
  (begin
    (asserts! (is-none (map-get? service-providers tx-sender)) err-already-exists)
    (asserts! (> price-per-unit u0) err-invalid-params)
    
    (map-set service-providers tx-sender {
      is-active: true,
      total-earned: u0,
      total-transactions: u0,
      service-name: service-name,
      price-per-unit: price-per-unit,
      registered-at: current-time,
      reputation-score: u100
    })
    
    (var-set active-providers (+ (var-get active-providers) u1))
    (ok true)
  )
)

(define-public (create-service
  (name (string-ascii 128))
  (description (string-ascii 256))
  (price-per-unit uint)
  (unit-type (string-ascii 32))
  (current-time uint))
  (let (
    (service-id (var-get service-nonce))
    (provider-data (unwrap! (map-get? service-providers tx-sender) err-not-found))
  )
    (asserts! (get is-active provider-data) err-service-inactive)
    (asserts! (> price-per-unit u0) err-invalid-params)
    
    (map-set services service-id {
      provider: tx-sender,
      name: name,
      description: description,
      price-per-unit: price-per-unit,
      unit-type: unit-type,
      is-active: true,
      total-revenue: u0,
      total-uses: u0,
      created-at: current-time
    })
    
    (var-set service-nonce (+ service-id u1))
    (var-set active-services (+ (var-get active-services) u1))
    (ok service-id)
  )
)

(define-public (update-service-price
  (service-id uint)
  (new-price uint))
  (let ((service (unwrap! (map-get? services service-id) err-not-found)))
    (asserts! (is-eq tx-sender (get provider service)) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-params)
    
    (map-set services service-id 
      (merge service { price-per-unit: new-price }))
    (ok true)
  )
)

(define-public (toggle-service-status (service-id uint))
  (let ((service (unwrap! (map-get? services service-id) err-not-found)))
    (asserts! (is-eq tx-sender (get provider service)) err-unauthorized)
    
    (map-set services service-id 
      (merge service { is-active: (not (get is-active service)) }))
    (ok true)
  )
)

;; Public Functions - User Balance Management

(define-public (deposit-balance (amount uint))
  (let ((current-balance (default-to u0 (map-get? user-balances tx-sender))))
    (asserts! (> amount u0) err-invalid-params)
    
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set user-balances tx-sender (+ current-balance amount))
    (ok true)
  )
)

(define-public (withdraw-balance (amount uint))
  (let ((current-balance (default-to u0 (map-get? user-balances tx-sender))))
    (asserts! (>= current-balance amount) err-insufficient-balance)
    
    (map-set user-balances tx-sender (- current-balance amount))
    (as-contract (stx-transfer? amount tx-sender (unwrap-panic (some tx-sender))))
  )
)

;; Public Functions - Direct Microtransactions

(define-public (pay-for-service
  (service-id uint)
  (units uint)
  (current-time uint))
  (let (
    (service (unwrap! (map-get? services service-id) err-not-found))
    (provider-data (unwrap! (map-get? service-providers (get provider service)) err-not-found))
    (total-cost (* (get price-per-unit service) units))
    (platform-fee (calculate-platform-fee total-cost))
    (provider-amount (- total-cost platform-fee))
    (user-balance (default-to u0 (map-get? user-balances tx-sender)))
    (tx-index (increment-user-tx-count tx-sender))
  )
    (asserts! (get is-active service) err-service-inactive)
    (asserts! (> units u0) err-invalid-params)
    (asserts! (>= user-balance total-cost) err-insufficient-balance)
    
    ;; Deduct from user balance
    (map-set user-balances tx-sender (- user-balance total-cost))
    
    ;; Transfer to provider
    (as-contract (try! (stx-transfer? provider-amount tx-sender (get provider service))))
    
    ;; Record transaction
    (map-set microtransactions
      { user: tx-sender, tx-index: tx-index }
      {
        service-id: service-id,
        provider: (get provider service),
        amount: total-cost,
        units: units,
        timestamp: current-time,
        tx-type: "direct"
      })
    
    ;; Update service stats
    (map-set services service-id (merge service {
      total-revenue: (+ (get total-revenue service) total-cost),
      total-uses: (+ (get total-uses service) units)
    }))
    
    ;; Update provider stats
    (map-set service-providers (get provider service) (merge provider-data {
      total-earned: (+ (get total-earned provider-data) provider-amount),
      total-transactions: (+ (get total-transactions provider-data) u1)
    }))
    
    ;; Update protocol stats
    (var-set total-volume (+ (var-get total-volume) total-cost))
    (var-set total-transactions (+ (var-get total-transactions) u1))
    (var-set total-fees-collected (+ (var-get total-fees-collected) platform-fee))
    
    (ok total-cost)
  )
)

;; Public Functions - Batch Payments

(define-public (batch-pay-services
  (service-units (list 50 { service-id: uint, units: uint }))
  (current-time uint))
  (let (
    (batch-id (var-get batch-nonce))
    (result (fold process-batch-payment service-units 
                  { total: u0, success: true, time: current-time }))
  )
    (asserts! (<= (len service-units) (var-get max-batch-size)) err-batch-size-exceeded)
    (asserts! (get success result) err-invalid-params)
    
    (map-set batch-payments batch-id {
      payer: tx-sender,
      total-amount: (get total result),
      payment-count: (len service-units),
      executed-at: current-time,
      success: true
    })
    
    (var-set batch-nonce (+ batch-id u1))
    (ok { batch-id: batch-id, total-paid: (get total result) })
  )
)

(define-private (process-batch-payment 
  (item { service-id: uint, units: uint })
  (state { total: uint, success: bool, time: uint }))
  (if (get success state)
    (match (pay-for-service (get service-id item) (get units item) (get time state))
      cost (merge state { total: (+ (get total state) cost) })
      error state)
    state)
)

;; Public Functions - Tipping

(define-public (tip-creator
  (recipient principal)
  (amount uint)
  (current-time uint))
  (let (
    (user-balance (default-to u0 (map-get? user-balances tx-sender)))
    (platform-fee (calculate-platform-fee amount))
    (recipient-amount (- amount platform-fee))
    (current-tip-total (default-to u0 
      (map-get? tips { tipper: tx-sender, recipient: recipient })))
    (tx-index (increment-user-tx-count tx-sender))
  )
    (asserts! (> amount u0) err-invalid-params)
    (asserts! (not (is-eq tx-sender recipient)) err-invalid-params)
    (asserts! (>= user-balance amount) err-insufficient-balance)
    
    ;; Deduct from user balance
    (map-set user-balances tx-sender (- user-balance amount))
    
    ;; Transfer to recipient
    (as-contract (try! (stx-transfer? recipient-amount tx-sender recipient)))
    
    ;; Update tip total
    (map-set tips 
      { tipper: tx-sender, recipient: recipient }
      (+ current-tip-total amount))
    
    ;; Record transaction
    (map-set microtransactions
      { user: tx-sender, tx-index: tx-index }
      {
        service-id: u0,
        provider: recipient,
        amount: amount,
        units: u1,
        timestamp: current-time,
        tx-type: "tip"
      })
    
    ;; Update protocol stats
    (var-set total-volume (+ (var-get total-volume) amount))
    (var-set total-transactions (+ (var-get total-transactions) u1))
    (var-set total-fees-collected (+ (var-get total-fees-collected) platform-fee))
    
    (ok true)
  )
)

;; Public Functions - Payment Channels

(define-public (open-payment-channel
  (recipient principal)
  (deposit uint)
  (duration-seconds uint)
  (current-time uint))
  (let (
    (channel-id (var-get channel-nonce))
    (expires-at (+ current-time duration-seconds))
    (sender-index (increment-sender-channel-count tx-sender))
    (recipient-index (increment-recipient-channel-count recipient))
  )
    (asserts! (>= deposit (var-get min-channel-deposit)) err-invalid-params)
    (asserts! (<= duration-seconds (var-get max-channel-duration)) err-invalid-params)
    (asserts! (not (is-eq tx-sender recipient)) err-invalid-params)
    
    ;; Lock deposit in contract
    (try! (stx-transfer? deposit tx-sender (as-contract tx-sender)))
    
    ;; Create channel
    (map-set payment-channels channel-id {
      sender: tx-sender,
      recipient: recipient,
      deposit: deposit,
      withdrawn: u0,
      balance: deposit,
      nonce: u0,
      opened-at: current-time,
      expires-at: expires-at,
      closed-at: u0,
      status: STATUS-OPEN,
      last-update: current-time
    })
    
    ;; Track channel for users
    (map-set user-sender-channels 
      { user: tx-sender, index: sender-index }
      channel-id)
    (map-set user-recipient-channels 
      { user: recipient, index: recipient-index }
      channel-id)
    
    ;; Update stats
    (var-set channel-nonce (+ channel-id u1))
    (var-set total-channels (+ (var-get total-channels) u1))
    
    (ok channel-id)
  )
)

(define-public (close-payment-channel
  (channel-id uint)
  (final-amount uint)
  (current-time uint))
  (let (
    (channel (unwrap! (map-get? payment-channels channel-id) err-not-found))
    (platform-fee (calculate-platform-fee final-amount))
    (recipient-amount (- final-amount platform-fee))
    (refund-amount (- (get balance channel) final-amount))
  )
    (asserts! (is-eq tx-sender (get sender channel)) err-unauthorized)
    (asserts! (or (is-eq (get status channel) STATUS-OPEN)
                  (is-eq (get status channel) STATUS-ACTIVE)) err-channel-not-open)
    (asserts! (<= final-amount (get balance channel)) err-invalid-params)
    
    ;; Transfer to recipient
    (as-contract (try! (stx-transfer? recipient-amount tx-sender (get recipient channel))))
    
    ;; Refund remaining to sender
    (if (> refund-amount u0)
      (as-contract (try! (stx-transfer? refund-amount tx-sender (get sender channel))))
      true)
    
    ;; Update channel
    (map-set payment-channels channel-id (merge channel {
      withdrawn: final-amount,
      balance: u0,
      closed-at: current-time,
      status: STATUS-CLOSED
    }))
    
    ;; Update stats
    (var-set total-volume (+ (var-get total-volume) final-amount))
    (var-set total-fees-collected (+ (var-get total-fees-collected) platform-fee))
    
    (ok true)
  )
)

(define-public (force-close-expired-channel
  (channel-id uint)
  (current-time uint))
  (let ((channel (unwrap! (map-get? payment-channels channel-id) err-not-found)))
    (asserts! (>= current-time (get expires-at channel)) err-channel-not-open)
    (asserts! (or (is-eq (get status channel) STATUS-OPEN)
                  (is-eq (get status channel) STATUS-ACTIVE)) err-invalid-params)
    
    ;; Refund remaining balance to sender
    (as-contract (try! (stx-transfer? (get balance channel) tx-sender (get sender channel))))
    
    ;; Update channel
    (map-set payment-channels channel-id (merge channel {
      balance: u0,
      closed-at: current-time,
      status: STATUS-CLOSED
    }))
    
    (ok true)
  )
)

;; Public Functions - Subscriptions

(define-public (create-subscription
  (provider principal)
  (amount-per-period uint)
  (period-seconds uint)
  (current-time uint))
  (let (
    (provider-data (unwrap! (map-get? service-providers provider) err-not-found))
    (user-balance (default-to u0 (map-get? user-balances tx-sender)))
  )
    (asserts! (get is-active provider-data) err-service-inactive)
    (asserts! (> amount-per-period u0) err-invalid-params)
    (asserts! (>= user-balance amount-per-period) err-insufficient-balance)
    
    ;; Initial payment
    (try! (process-subscription-payment 
           provider amount-per-period current-time))
    
    ;; Create subscription
    (map-set subscriptions
      { user: tx-sender, provider: provider }
      {
        is-active: true,
        amount-per-period: amount-per-period,
        last-payment: current-time,
        next-payment: (+ current-time period-seconds),
        period-seconds: period-seconds,
        total-paid: amount-per-period,
        started-at: current-time
      })
    
    (ok true)
  )
)

(define-public (process-subscription-renewal
  (user principal)
  (provider principal)
  (current-time uint))
  (let (
    (subscription (unwrap! 
      (map-get? subscriptions { user: user, provider: provider }) 
      err-not-found))
  )
    (asserts! (get is-active subscription) err-service-inactive)
    (asserts! (>= current-time (get next-payment subscription)) err-invalid-params)
    
    ;; Process payment
    (try! (process-subscription-payment 
           provider (get amount-per-period subscription) current-time))
    
    ;; Update subscription
    (map-set subscriptions
      { user: user, provider: provider }
      (merge subscription {
        last-payment: current-time,
        next-payment: (+ current-time (get period-seconds subscription)),
        total-paid: (+ (get total-paid subscription) (get amount-per-period subscription))
      }))
    
    (ok true)
  )
)

(define-private (process-subscription-payment
  (provider principal)
  (amount uint)
  (current-time uint))
  (let (
    (user-balance (default-to u0 (map-get? user-balances tx-sender)))
    (platform-fee (calculate-platform-fee amount))
    (provider-amount (- amount platform-fee))
  )
    (asserts! (>= user-balance amount) err-insufficient-balance)
    
    ;; Deduct from user balance
    (map-set user-balances tx-sender (- user-balance amount))
    
    ;; Transfer to provider
    (as-contract (try! (stx-transfer? provider-amount tx-sender provider)))
    
    ;; Update stats
    (var-set total-volume (+ (var-get total-volume) amount))
    (var-set total-fees-collected (+ (var-get total-fees-collected) platform-fee))
    
    (ok true)
  )
)

(define-public (cancel-subscription (provider principal))
  (let (
    (subscription (unwrap! 
      (map-get? subscriptions { user: tx-sender, provider: provider }) 
      err-not-found))
  )
    (map-set subscriptions
      { user: tx-sender, provider: provider }
      (merge subscription { is-active: false }))
    (ok true)
  )
)

;; Public Functions - Protocol Management

(define-public (set-platform-fee (new-fee-bps uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee-bps u500) err-invalid-params) ;; Max 5%
    (var-set platform-fee-bps new-fee-bps)
    (ok true)
  )
)

(define-public (set-min-channel-deposit (new-min uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set min-channel-deposit new-min)
    (ok true)
  )
)

(define-public (withdraw-fees (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (as-contract (stx-transfer? amount tx-sender recipient))
  )
)

;; Read-Only Functions

(define-read-only (get-service (service-id uint))
  (map-get? services service-id)
)

(define-read-only (get-service-provider (provider principal))
  (map-get? service-providers provider)
)

(define-read-only (get-user-balance (user principal))
  (ok (default-to u0 (map-get? user-balances user)))
)

(define-read-only (get-payment-channel (channel-id uint))
  (map-get? payment-channels channel-id)
)

(define-read-only (get-subscription (user principal) (provider principal))
  (map-get? subscriptions { user: user, provider: provider })
)

(define-read-only (get-microtransaction (user principal) (tx-index uint))
  (map-get? microtransactions { user: user, tx-index: tx-index })
)

(define-read-only (get-user-tx-count (user principal))
  (default-to u0 (map-get? user-tx-count user))
)

(define-read-only (get-tip-total (tipper principal) (recipient principal))
  (default-to u0 (map-get? tips { tipper: tipper, recipient: recipient }))
)

(define-read-only (get-protocol-stats)
  {
    total-channels: (var-get total-channels),
    total-volume: (var-get total-volume),
    total-transactions: (var-get total-transactions),
    total-fees-collected: (var-get total-fees-collected),
    active-services: (var-get active-services),
    active-providers: (var-get active-providers),
    platform-fee-bps: (var-get platform-fee-bps),
    next-channel-id: (var-get channel-nonce),
    next-service-id: (var-get service-nonce)
  }
)

(define-read-only (calculate-service-cost 
  (service-id uint) 
  (units uint))
  (match (map-get? services service-id)
    service
      (let (
        (total-cost (* (get price-per-unit service) units))
        (platform-fee (calculate-platform-fee total-cost))
      )
        (ok {
          total-cost: total-cost,
          platform-fee: platform-fee,
          provider-receives: (- total-cost platform-fee),
          units: units,
          price-per-unit: (get price-per-unit service)
        })
      )
    err-not-found
  )
)

(define-read-only (get-user-sender-channels (user principal))
  (ok {
    count: (default-to u0 (map-get? user-sender-channel-count user))
  })
)

(define-read-only (get-user-recipient-channels (user principal))
  (ok {
    count: (default-to u0 (map-get? user-recipient-channel-count user))
  })
)

(define-read-only (get-batch-payment (batch-id uint))
  (map-get? batch-payments batch-id)
)