;; Trust Escrow - Decentralized Multi-Party Escrow with Dispute Resolution
;; A production-ready smart contract for secure peer-to-peer transactions with arbiter protection

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u1300))
(define-constant err-not-found (err u1301))
(define-constant err-unauthorized (err u1302))
(define-constant err-invalid-amount (err u1303))
(define-constant err-escrow-closed (err u1304))
(define-constant err-already-released (err u1305))
(define-constant err-dispute-active (err u1306))
(define-constant err-no-dispute (err u1307))
(define-constant err-invalid-party (err u1308))
(define-constant err-already-confirmed (err u1309))
(define-constant err-not-arbiter (err u1310))

;; Minimum escrow amount (1 STX)
(define-constant min-escrow-amount u1000000)
;; Arbiter fee (2% = 200 basis points)
(define-constant arbiter-fee-bp u200)
(define-constant basis-points u10000)

;; Data Variables
(define-data-var escrow-nonce uint u0)
(define-data-var total-escrows uint u0)
(define-data-var total-volume uint u0)
(define-data-var total-completed uint u0)
(define-data-var total-disputed uint u0)

;; Escrow Structure
(define-map escrows
    uint
    {
        seller: principal,
        buyer: principal,
        arbiter: principal,
        amount: uint,
        description: (string-utf8 300),
        status: (string-ascii 20),
        seller-confirmed: bool,
        buyer-confirmed: bool,
        dispute-raised: bool,
        dispute-by: (optional principal),
        created-at: uint,
        completed-at: (optional uint),
        deadline: uint
    }
)

;; Dispute Details
(define-map disputes
    uint
    {
        escrow-id: uint,
        raised-by: principal,
        reason: (string-utf8 500),
        seller-evidence: (optional (string-utf8 500)),
        buyer-evidence: (optional (string-utf8 500)),
        arbiter-decision: (optional bool),
        resolved-at: (optional uint)
    }
)

;; Arbiter Registry
(define-map arbiters
    principal
    {
        name: (string-utf8 100),
        expertise: (string-utf8 200),
        total-cases: uint,
        completed-cases: uint,
        rating-sum: uint,
        rating-count: uint,
        is-active: bool,
        joined-at: uint
    }
)

;; User statistics
(define-map user-stats
    principal
    {
        total-as-buyer: uint,
        total-as-seller: uint,
        completed-transactions: uint,
        disputes-involved: uint,
        total-volume: uint
    }
)

;; Escrow tracking
(define-map user-escrow-index
    { user: principal, index: uint }
    uint
)

(define-map user-escrow-count
    principal
    uint
)

;; Read-Only Functions

(define-read-only (get-escrow (escrow-id uint))
    (ok (map-get? escrows escrow-id))
)

(define-read-only (get-dispute (escrow-id uint))
    (ok (map-get? disputes escrow-id))
)

(define-read-only (get-arbiter (arbiter principal))
    (ok (map-get? arbiters arbiter))
)

(define-read-only (get-user-stats (user principal))
    (ok (map-get? user-stats user))
)

(define-read-only (get-user-escrow-count (user principal))
    (ok (default-to u0 (map-get? user-escrow-count user)))
)

(define-read-only (get-user-escrow-id (user principal) (index uint))
    (ok (map-get? user-escrow-index { user: user, index: index }))
)

(define-read-only (get-platform-stats)
    (ok {
        total-escrows: (var-get total-escrows),
        total-volume: (var-get total-volume),
        total-completed: (var-get total-completed),
        total-disputed: (var-get total-disputed)
    })
)

(define-read-only (calculate-arbiter-rating (arbiter principal))
    (let (
        (arbiter-data (default-to 
            { name: u"", expertise: u"", total-cases: u0, completed-cases: u0, rating-sum: u0, rating-count: u0, is-active: false, joined-at: u0 }
            (map-get? arbiters arbiter)))
        (rating-sum (get rating-sum arbiter-data))
        (rating-count (get rating-count arbiter-data))
    )
        (if (is-eq rating-count u0)
            (ok u0)
            (ok (/ rating-sum rating-count))
        )
    )
)

;; Private Helper Functions

(define-private (add-to-user-index (user principal) (escrow-id uint))
    (let (
        (current-count (default-to u0 (map-get? user-escrow-count user)))
    )
        (map-set user-escrow-index
            { user: user, index: current-count }
            escrow-id
        )
        (map-set user-escrow-count user (+ current-count u1))
    )
)

(define-private (update-user-stats-create (buyer principal) (seller principal) (amount uint))
    (let (
        (buyer-stats (default-to 
            { total-as-buyer: u0, total-as-seller: u0, completed-transactions: u0, disputes-involved: u0, total-volume: u0 }
            (map-get? user-stats buyer)))
        (seller-stats (default-to 
            { total-as-buyer: u0, total-as-seller: u0, completed-transactions: u0, disputes-involved: u0, total-volume: u0 }
            (map-get? user-stats seller)))
    )
        (map-set user-stats buyer
            (merge buyer-stats {
                total-as-buyer: (+ (get total-as-buyer buyer-stats) u1),
                total-volume: (+ (get total-volume buyer-stats) amount)
            })
        )
        (map-set user-stats seller
            (merge seller-stats {
                total-as-seller: (+ (get total-as-seller seller-stats) u1)
            })
        )
    )
)

;; Public Functions

;; Register as an arbiter
(define-public (register-arbiter
    (name (string-utf8 100))
    (expertise (string-utf8 200)))
    (let (
        (existing-arbiter (map-get? arbiters tx-sender))
    )
        (asserts! (is-none existing-arbiter) err-invalid-party)
        (asserts! (> (len name) u0) err-invalid-amount)
        
        (map-set arbiters tx-sender {
            name: name,
            expertise: expertise,
            total-cases: u0,
            completed-cases: u0,
            rating-sum: u0,
            rating-count: u0,
            is-active: true,
            joined-at: stacks-block-height
        })
        
        (ok true)
    )
)

;; Create a new escrow
(define-public (create-escrow
    (seller principal)
    (arbiter principal)
    (amount uint)
    (description (string-utf8 300))
    (deadline-blocks uint))
    (let (
        (escrow-id (+ (var-get escrow-nonce) u1))
        (deadline (+ stacks-block-height deadline-blocks))
        (arbiter-data (unwrap! (map-get? arbiters arbiter) err-not-found))
    )
        (asserts! (>= amount min-escrow-amount) err-invalid-amount)
        (asserts! (not (is-eq tx-sender seller)) err-invalid-party)
        (asserts! (not (is-eq tx-sender arbiter)) err-invalid-party)
        (asserts! (not (is-eq seller arbiter)) err-invalid-party)
        (asserts! (get is-active arbiter-data) err-not-arbiter)
        (asserts! (> deadline-blocks u0) err-invalid-amount)
        
        ;; Transfer funds to escrow
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Create escrow
        (map-set escrows escrow-id {
            seller: seller,
            buyer: tx-sender,
            arbiter: arbiter,
            amount: amount,
            description: description,
            status: "active",
            seller-confirmed: false,
            buyer-confirmed: false,
            dispute-raised: false,
            dispute-by: none,
            created-at: stacks-block-height,
            completed-at: none,
            deadline: deadline
        })
        
        ;; Update arbiter stats
        (map-set arbiters arbiter
            (merge arbiter-data {
                total-cases: (+ (get total-cases arbiter-data) u1)
            })
        )
        
        ;; Add to user indexes
        (add-to-user-index tx-sender escrow-id)
        (add-to-user-index seller escrow-id)
        
        ;; Update user stats
        (update-user-stats-create tx-sender seller amount)
        
        ;; Update global stats
        (var-set escrow-nonce escrow-id)
        (var-set total-escrows (+ (var-get total-escrows) u1))
        (var-set total-volume (+ (var-get total-volume) amount))
        
        (ok escrow-id)
    )
)

;; ...existing code...

;; Seller confirms delivery
(define-public (seller-confirm (escrow-id uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get seller escrow)) err-unauthorized)
        (asserts! (is-eq (get status escrow) "active") err-escrow-closed)
        (asserts! (not (get dispute-raised escrow)) err-dispute-active)
        (asserts! (not (get seller-confirmed escrow)) err-already-confirmed)
        
        (map-set escrows escrow-id
            (merge escrow { seller-confirmed: true })
        )
        
        ;; If both confirmed, release funds
        (if (get buyer-confirmed escrow)
            (release-funds-internal escrow-id) ;; Already returns (response bool)
            (ok false) ;; Explicitly return (response bool) in both branches
        )
    )
)

;; Buyer confirms receipt
(define-public (buyer-confirm (escrow-id uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
        (asserts! (is-eq (get status escrow) "active") err-escrow-closed)
        (asserts! (not (get dispute-raised escrow)) err-dispute-active)
        (asserts! (not (get buyer-confirmed escrow)) err-already-confirmed)
        
        (map-set escrows escrow-id
            (merge escrow { buyer-confirmed: true })
        )
        
        ;; If both confirmed, release funds
        (if (get seller-confirmed escrow)
            (release-funds-internal escrow-id) ;; Returns (response bool UnknownType)
            (ok false) ;; Explicitly return (response bool UnknownType)
        )
    )
)

;; Internal function to release funds (optimized)
(define-private (release-funds-internal (escrow-id uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (amount (get amount escrow))
        (seller (get seller escrow))
        (buyer (get buyer escrow))
        (buyer-stats (unwrap! (map-get? user-stats buyer) err-not-found))
        (seller-stats (unwrap! (map-get? user-stats seller) err-not-found))
    )
        ;; Transfer funds to seller
        (try! (as-contract (stx-transfer? amount tx-sender seller)))
        
        ;; Update escrow status
        (map-set escrows escrow-id
            (merge escrow {
                status: "completed",
                completed-at: (some stacks-block-height)
            })
        )
        
        ;; Update user stats
        (map-set user-stats buyer
            (merge buyer-stats {
                completed-transactions: (+ (get completed-transactions buyer-stats) u1)
            })
        )
        (map-set user-stats seller
            (merge seller-stats {
                completed-transactions: (+ (get completed-transactions seller-stats) u1),
                total-volume: (+ (get total-volume seller-stats) amount)
            })
        )
        
        ;; Update global stats
        (var-set total-completed (+ (var-get total-completed) u1))
        
        (ok true)
    )
)

;; Raise a dispute
(define-public (raise-dispute (escrow-id uint) (reason (string-utf8 500)))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (buyer (get buyer escrow))
        (seller (get seller escrow))
        (buyer-stats (unwrap! (map-get? user-stats buyer) err-not-found))
        (seller-stats (unwrap! (map-get? user-stats seller) err-not-found))
    )
        (asserts! (or (is-eq tx-sender buyer) (is-eq tx-sender seller)) err-unauthorized)
        (asserts! (is-eq (get status escrow) "active") err-escrow-closed)
        (asserts! (not (get dispute-raised escrow)) err-dispute-active)
        (asserts! (> (len reason) u0) err-invalid-amount)
        
        ;; Create dispute
        (map-set disputes escrow-id {
            escrow-id: escrow-id,
            raised-by: tx-sender,
            reason: reason,
            seller-evidence: none,
            buyer-evidence: none,
            arbiter-decision: none,
            resolved-at: none
        })
        
        ;; Update escrow
        (map-set escrows escrow-id
            (merge escrow {
                dispute-raised: true,
                dispute-by: (some tx-sender),
                status: "disputed"
            })
        )
        
        ;; Update user stats
        (map-set user-stats buyer
            (merge buyer-stats {
                disputes-involved: (+ (get disputes-involved buyer-stats) u1)
            })
        )
        (map-set user-stats seller
            (merge seller-stats {
                disputes-involved: (+ (get disputes-involved seller-stats) u1)
            })
        )
        
        ;; Update global stats
        (var-set total-disputed (+ (var-get total-disputed) u1))
        
        (ok true)
    )
)

;; Submit evidence for dispute
(define-public (submit-evidence (escrow-id uint) (evidence (string-utf8 500)))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (dispute (unwrap! (map-get? disputes escrow-id) err-no-dispute))
        (buyer (get buyer escrow))
        (seller (get seller escrow))
    )
        (asserts! (or (is-eq tx-sender buyer) (is-eq tx-sender seller)) err-unauthorized)
        (asserts! (get dispute-raised escrow) err-no-dispute)
        (asserts! (> (len evidence) u0) err-invalid-amount)
        
        (if (is-eq tx-sender buyer)
            (map-set disputes escrow-id
                (merge dispute { buyer-evidence: (some evidence) })
            )
            (map-set disputes escrow-id
                (merge dispute { seller-evidence: (some evidence) })
            )
        )
        
        (ok true)
    )
)

;; Arbiter resolves dispute
(define-public (resolve-dispute (escrow-id uint) (favor-buyer bool))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (dispute (unwrap! (map-get? disputes escrow-id) err-no-dispute))
        (arbiter-data (unwrap! (map-get? arbiters tx-sender) err-not-arbiter))
        (amount (get amount escrow))
        (arbiter-fee (/ (* amount arbiter-fee-bp) basis-points))
        (payout (- amount arbiter-fee))
        (recipient (if favor-buyer (get buyer escrow) (get seller escrow)))
    )
        (asserts! (is-eq tx-sender (get arbiter escrow)) err-not-arbiter)
        (asserts! (get dispute-raised escrow) err-no-dispute)
        (asserts! (is-none (get arbiter-decision dispute)) err-already-released)
        
        ;; Transfer payout to winner
        (try! (as-contract (stx-transfer? payout tx-sender recipient)))
        
        ;; Transfer arbiter fee
        (try! (as-contract (stx-transfer? arbiter-fee tx-sender (get arbiter escrow))))
        
        ;; Update dispute
        (map-set disputes escrow-id
            (merge dispute {
                arbiter-decision: (some favor-buyer),
                resolved-at: (some stacks-block-height)
            })
        )
        
        ;; Update escrow
        (map-set escrows escrow-id
            (merge escrow {
                status: "resolved",
                completed-at: (some stacks-block-height)
            })
        )
        
        ;; Update arbiter stats
        (map-set arbiters tx-sender
            (merge arbiter-data {
                completed-cases: (+ (get completed-cases arbiter-data) u1)
            })
        )
        
        (ok true)
    )
)

;; Rate arbiter after dispute resolution
(define-public (rate-arbiter (escrow-id uint) (rating uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (dispute (unwrap! (map-get? disputes escrow-id) err-no-dispute))
        (arbiter (get arbiter escrow))
        (arbiter-data (unwrap! (map-get? arbiters arbiter) err-not-found))
    )
        (asserts! (or (is-eq tx-sender (get buyer escrow)) (is-eq tx-sender (get seller escrow))) err-unauthorized)
        (asserts! (is-eq (get status escrow) "resolved") err-escrow-closed)
        (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-amount)
        
        (map-set arbiters arbiter
            (merge arbiter-data {
                rating-sum: (+ (get rating-sum arbiter-data) rating),
                rating-count: (+ (get rating-count arbiter-data) u1)
            })
        )
        
        (ok true)
    )
)

;; Cancel escrow (both parties must agree)
(define-public (cancel-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
        (amount (get amount escrow))
        (buyer (get buyer escrow))
    )
        (asserts! (or (is-eq tx-sender buyer) (is-eq tx-sender (get seller escrow))) err-unauthorized)
        (asserts! (is-eq (get status escrow) "active") err-escrow-closed)
        (asserts! (not (get dispute-raised escrow)) err-dispute-active)
        
        ;; Both must confirm cancellation
        (asserts! (and (get seller-confirmed escrow) (get buyer-confirmed escrow)) err-invalid-party)
        
        ;; Refund buyer
        (try! (as-contract (stx-transfer? amount tx-sender buyer)))
        
        ;; Update escrow
        (map-set escrows escrow-id
            (merge escrow {
                status: "cancelled",
                completed-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

;; Deactivate arbiter
(define-public (deactivate-arbiter (arbiter principal))
    (let (
        (arbiter-data (unwrap! (map-get? arbiters arbiter) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set arbiters arbiter
            (merge arbiter-data { is-active: false })
        )
        
        (ok true)
    )
)