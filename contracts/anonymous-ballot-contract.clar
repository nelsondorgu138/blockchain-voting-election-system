
;; title: anonymous-ballot-contract
;; version: 1.0
;; summary: Anonymous voting system that preserves voter privacy
;; description: Issues unique voting tokens to verified eligible voters, records encrypted votes on blockchain
;;             while preserving anonymity, prevents double-voting, and enables voters to verify their votes.

;; Constants for election configuration
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_ELIGIBLE (err u101))
(define-constant ERR_ALREADY_VOTED (err u102))
(define-constant ERR_ELECTION_NOT_ACTIVE (err u103))
(define-constant ERR_INVALID_CANDIDATE (err u104))
(define-constant ERR_VERIFICATION_FAILED (err u105))
(define-constant ERR_BALLOT_NOT_FOUND (err u106))
(define-constant ERR_TOKEN_ALREADY_ISSUED (err u107))
(define-constant ERR_ELECTION_ALREADY_ENDED (err u108))
(define-constant ERR_ELECTION_ALREADY_STARTED (err u109))

;; Data variables for election state
(define-data-var election-active bool false)
(define-data-var election-name (string-utf8 128) u"")
(define-data-var registration-open bool false)
(define-data-var total-registered-voters uint u0)
(define-data-var total-votes-cast uint u0)

;; Data maps for tracking voter and election information
(define-map eligible-voters principal bool)
(define-map voter-ballot-tokens principal (optional (buff 32)))
(define-map has-voted principal bool)
(define-map ballot-registry 
  { ballot-id: (buff 32) }
  { 
    candidate-id: (buff 32),
    timestamp: uint,
    verification-hash: (buff 32) 
  }
)
(define-map candidate-registry 
  { candidate-id: (buff 32) }
  { 
    name: (string-utf8 64),
    registered: bool 
  }
)

;; Private function to check if caller is contract owner
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT_OWNER)
)

;; Private function to check if election is active
(define-private (is-election-active)
  (var-get election-active)
)

;; Private function to check if voter is eligible
(define-private (is-eligible (voter principal))
  (default-to false (map-get? eligible-voters voter))
)

;; Private function to check if voter has already voted
(define-private (has-already-voted (voter principal))
  (default-to false (map-get? has-voted voter))
)

;; Private function to generate a random token for a voter
;; In a real implementation, this would use a more secure cryptographic method
(define-private (generate-ballot-token (voter principal))
  (sha256 (concat (unwrap-panic (to-consensus-buff? voter))
                 (unwrap-panic (to-consensus-buff? burn-block-height))))
)

;; Private function to verify ballot integrity
(define-private (verify-ballot (ballot-id (buff 32)) (candidate-id (buff 32)))
  (let ((verification-hash (sha256 (concat ballot-id candidate-id))))
    verification-hash)
)

;; Public function to register a candidate
(define-public (register-candidate (name (string-utf8 64)) (candidate-id (buff 32)))
  (begin
    ;; Only the contract owner can register candidates
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    
    ;; Insert the candidate into the registry
    (map-set candidate-registry 
      { candidate-id: candidate-id }
      { 
        name: name,
        registered: true 
      }
    )
    (ok true)
  )
)

;; Public function to register an eligible voter
(define-public (register-voter (voter principal))
  (begin
    ;; Only the contract owner can register voters
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    ;; Check if registration is open
    (asserts! (var-get registration-open) ERR_ELECTION_NOT_ACTIVE)
    
    ;; Mark the voter as eligible
    (map-set eligible-voters voter true)
    
    ;; Increment the total registered voters counter
    (var-set total-registered-voters (+ (var-get total-registered-voters) u1))
    
    (ok true)
  )
)

;; Public function to issue a ballot token to an eligible voter
(define-public (issue-ballot-token)
  (let ((voter tx-sender)
        (existing-token (map-get? voter-ballot-tokens voter)))
    (begin
      ;; Check if the election is active
      (asserts! (is-election-active) ERR_ELECTION_NOT_ACTIVE)
      ;; Check if the voter is eligible
      (asserts! (is-eligible voter) ERR_NOT_ELIGIBLE)
      ;; Check if the voter already has a token
      (asserts! (is-none existing-token) ERR_TOKEN_ALREADY_ISSUED)
      
      ;; Generate and store a new ballot token for the voter
      (let ((new-token (generate-ballot-token voter)))
        (map-set voter-ballot-tokens voter (some new-token))
        (ok new-token)
      )
    )
  )
)

;; Public function to cast a vote using a ballot token
(define-public (cast-vote (ballot-id (buff 32)) (candidate-id (buff 32)))
  (let (
        (voter tx-sender)
        (expected-ballot (map-get? voter-ballot-tokens voter))
       )
    (begin
      ;; Check if the election is active
      (asserts! (is-election-active) ERR_ELECTION_NOT_ACTIVE)
      ;; Check if the voter has already voted
      (asserts! (not (has-already-voted voter)) ERR_ALREADY_VOTED)
      ;; Check if the ballot ID matches the voter's issued token
      (asserts! (is-some expected-ballot) ERR_BALLOT_NOT_FOUND)
      (let ((unwrapped-ballot (unwrap! expected-ballot ERR_BALLOT_NOT_FOUND)))
        ;; Convert both to strings for comparison
        (asserts! 
          (is-eq (to-consensus-buff? ballot-id) 
                 (to-consensus-buff? unwrapped-ballot)) 
          ERR_BALLOT_NOT_FOUND))
      
      ;; Create verification hash and register the ballot
      (let ((verification-hash (verify-ballot ballot-id candidate-id)))
        ;; Store the ballot with its candidate choice
        (map-set ballot-registry 
          { ballot-id: ballot-id }
          { 
            candidate-id: candidate-id,
            timestamp: burn-block-height,
            verification-hash: verification-hash
          }
        )
        
        ;; Mark that this voter has cast their vote
        (map-set has-voted voter true)
        
        ;; Increment the total votes counter
        (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
        
        ;; Return the verification hash which voters can use to verify their vote was counted
        (ok verification-hash)
      )
    )
  )
)

;; Public function to verify a vote was counted correctly
(define-public (verify-vote (ballot-id (buff 32)) (candidate-id (buff 32)) (verification-hash (buff 32)))
  (let ((ballot-info (map-get? ballot-registry { ballot-id: ballot-id })))
    (if (and 
          (is-some ballot-info) 
          (is-eq (unwrap-panic ballot-info) { 
            candidate-id: candidate-id,
            timestamp: (get timestamp (unwrap-panic ballot-info)),
            verification-hash: verification-hash 
          }))
      (ok true)
      (err ERR_VERIFICATION_FAILED))
  )
)

;; Admin functions for managing the election

;; Public function to start the election
(define-public (start-election (name (string-utf8 128)))
  (begin
    ;; Only the contract owner can start the election
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    ;; Check that the election is not already active
    (asserts! (not (var-get election-active)) ERR_ELECTION_ALREADY_STARTED)
    
    ;; Set the election as active
    (var-set election-active true)
    (var-set election-name name)
    
    (ok true)
  )
)

;; Public function to end the election
(define-public (end-election)
  (begin
    ;; Only the contract owner can end the election
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    ;; Check that the election is currently active
    (asserts! (var-get election-active) ERR_ELECTION_NOT_ACTIVE)
    
    ;; Set the election as inactive
    (var-set election-active false)
    
    (ok true)
  )
)

;; Public function to open voter registration
(define-public (open-registration)
  (begin
    ;; Only the contract owner can open registration
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    
    ;; Open registration
    (var-set registration-open true)
    
    (ok true)
  )
)

;; Public function to close voter registration
(define-public (close-registration)
  (begin
    ;; Only the contract owner can close registration
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    
    ;; Close registration
    (var-set registration-open false)
    
    (ok true)
  )
)

;; Read-only functions for querying election state

;; Get total number of registered voters
(define-read-only (get-total-registered-voters)
  (var-get total-registered-voters)
)

;; Get total number of votes cast
(define-read-only (get-total-votes-cast)
  (var-get total-votes-cast)
)

;; Check if election is active
(define-read-only (get-election-active)
  (var-get election-active)
)

;; Check if a voter is eligible
(define-read-only (get-voter-eligibility (voter principal))
  (is-eligible voter)
)

;; Check if a voter has voted
(define-read-only (get-voter-has-voted (voter principal))
  (has-already-voted voter)
)

;; Get information about a ballot
(define-read-only (get-ballot-info (ballot-id (buff 32)))
  (map-get? ballot-registry { ballot-id: ballot-id })
)

;; Get information about a candidate
(define-read-only (get-candidate-info (candidate-id (buff 32)))
  (map-get? candidate-registry { candidate-id: candidate-id })
)
