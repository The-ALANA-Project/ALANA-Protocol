# Security findings and mitigations — prototype pass

Scope note: an earlier handoff brief referenced third-party reports describing specific
vulnerabilities in Unlock Protocol's *hosted backend services* (locksmith, wedlocks). Those
reports were unverified by us, and the brief itself contained an internal inconsistency about
whether the second report had even been received. Per Stella's decision (2026-12-02), this
document does **not** reproduce or treat those specific claims as fact. What follows is the
general security lessons the brief drew from that situation — these are sound engineering
practice on their own merits, independent of whether any particular third-party claim is true.

| # | Rule | Affected component | Our mitigation | Test |
|---|---|---|---|---|
| 1 | No hot-wallet purchaser or relayer | Architecture | Purchases are entirely client-side (`web/`); the buyer's own connected wallet signs and pays. `server/` (added 2026-12-02 for public lock pages) never holds funds or signs transactions — it only reads chain state and its own SQLite file. | N/A — structural (no such component exists to test) |
| 2 | Close the check/use price mismatch | `AlanaLock.purchase` | `expectedPrice` parameter; reverts with `PriceMismatch` if the live `keyPrice` has moved since the caller quoted it | `test_RevertsOnStalePrice` |
| 3 | No silent donations / overpayment | `AlanaLock.purchase` | `msg.value` must equal `keyPrice` exactly; reverts with `InsufficientPayment` either direction | `test_RevertsOnValueMismatch_Under`, `test_RevertsOnValueMismatch_Over` |
| 4 | Price must not depend on caller/referrer | `AlanaLock.purchase` | No referrer parameter or hook exists; price is purely `keyPrice` for every caller | `test_PriceIsIdenticalForDifferentBuyers` |
| 5 | Restrict price hooks (manager-only, contract-only, lockable) | N/A this pass | No hook system exists yet (see `DESIGN.md` §5) — nothing to restrict. Apply this rule when/if hooks are added. | Checklist item for future work |
| 6 | Never grant ERC-20 approvals from a service wallet | `AlanaLock.purchase` (USDC path, added 2026-12-02) | The buyer approves the lock for their own purchase from their own wallet (`approve` then `purchase`, both signed by the buyer) — exactly the safe pattern the lesson calls for, not a service/hot-wallet approval. The lock can only ever use a token the factory owner explicitly registered, never an arbitrary creator-supplied address | `test_UsdcPurchaseGrantsValidKeyAndPullsExactAllowance`, `test_CreateLockWithUsdcCapturesFactorysCurrentUsdcToken` |
| 7 | Reentrancy on purchase/grant/withdraw must revert, not succeed | `AlanaLock` | `nonReentrant` (transient-storage guard, OZ `ReentrancyGuardTransient`) on `purchase`, `grantKeys`, `withdraw` | `test_ReentrantPurchaseIsBlocked`, `test_ReentrantWithdrawIsBlocked` |
| 8 | No mutable global protocol fee / no owner control over existing locks | `AlanaFactory` | No fee variable or function exists anywhere in the system; factory owner can only register templates | `test_FactoryHasNoFeeFunction` |
| 9 | No global metadata fallback | `AlanaLock.tokenURI` | Each lock stores and serves only its own `baseTokenURI`, set at creation, manager-updatable | `test_TokenURIUsesThisLocksOwnBaseURI` |
| 10 | Backend writes must be authenticated/authorized against the *current* real-world state, not a cached or client-asserted one | `server/src/verify.ts` | `PUT /api/pages/:chainId/:address` recovers the signer from a signed message and checks it against `lockManager()` read live on-chain at request time — not a path param trusted on its own, not a value the client asserts | Manually verified end-to-end 2026-12-02: valid signer accepted; a real signature from a non-manager key rejected (403); a valid manager signature with a 10-minute-old timestamp rejected (403) — see commit history for the exact requests |

## Checklist for backend/email/marketplace code

(From the brief's design rules. Status reflects `server/` as built 2026-12-02 — update if the
server's scope grows.)

- [x] Every route is authenticated and authorized by default — reads are *intentionally* public
      (same trust model as reading the chain directly); the one write route requires a signature.
- [x] Authorization checks the *same* value the handler acts on — the signature is verified against
      `lockManager()` for the exact `chainId`/`address` in the URL the handler writes to, read live,
      never a separate trusted field.
- [x] Responses return the minimum data needed — `GET` returns `{exists, description, imageUrl,
      updatedAt}` only, nothing about the lock itself (the client already has that from the chain).
- [ ] Outbound email — N/A, this service sends no email.
- [x] No hot-wallet relayer signs or pays on a user's behalf — the server has no private key at all.

| 11 | `owner()` must not be reassignable by an unrelated storage reorder | `AlanaLock._update`-adjacent: `removeLockManager` (both contracts) | `removeLockManager` previously used swap-and-pop, which moves the last manager into a removed manager's slot. Once `owner()` (added 2026-12-03) reads `lockManagers[0]`, this would have silently handed ownership to whichever manager happened to be last in the array. Fixed to shift remaining managers down, preserving order; emits `OwnershipTransferred` only when index 0 actually changes. | `test_RemovingFirstManagerMovesOwnershipToNextInOrder_NotLast` (Lite), `test_RemovingFirstManagerMovesOwnershipToNextInOrder` (Pro) |
| 12 | `withdraw`'s arbitrary recipient and `grantKeys`'s external-call ordering are accepted patterns, not bugs | `AlanaLock.withdraw`, `AlanaLock.grantKeys`, `AlanaLock._payOut` (both contracts) | Slither flags both as High/Medium by default (`arbitrary-send-eth`, `reentrancy-no-eth`). Reviewed 2026-12-03: `withdraw`'s recipient is an intentional, `onlyLockManager`-gated parameter — the whole point of the function. `grantKeys`'s `_safeMint` external call happens before the expiration write, but the function is `nonReentrant`, so no reentrant call into any guarded function can succeed. No fix needed; documented so a future audit doesn't re-flag these as new. Extended 2026-12-04: adding referral fees gave `_payOut` (the shared refund/referral-payout helper) a second caller, `withdrawReferrerFees`, so Slither now flags `_payOut` itself too — same accepted pattern, not a new one: every caller passes either the transaction's own `msg.sender` (`withdrawReferrerFees`) or an address already validated against the specific token/key being acted on (`cancelAndRefund`'s key owner, `expireAndRefundFor`'s manager-chosen recipient), never a value one party controls on another's behalf. | Covered by existing `test_ReentrantPurchaseIsBlocked`/`test_ReentrantWithdrawIsBlocked`/`test_ReentrantCancelAndRefundCannotReenterPurchase` style tests on both contracts |
| 13 | A refund that can't be fully paid must not partially pay or still revoke the key | `AlanaLock.cancelAndRefund`/`_payOut` (both contracts) | `_payOut` reverts `InsufficientLockBalance` rather than sending whatever balance remains if a manager has withdrawn funds a pending refund depended on. This check runs (and reverts the whole transaction) *before* any state changes — `cancelAndRefund` burns the key via `_burnKey` first, but Solidity's revert semantics undo that burn too if `_payOut` later reverts, so a failed refund can never leave a member's key gone with nothing paid. `cancelAndRefund`/`expireAndRefundFor` are both `nonReentrant`; `MaliciousRefundReentrant`(`Pro`) proves the guard is shared across functions (attempts to re-enter `purchase` from the native-ETH refund callback, not `cancelAndRefund` itself — burn-before-payout ordering already makes self-reentry trivially safe regardless of any guard, so that alone wouldn't have proven the guard does anything). | `test_CancelAndRefundRevertsIfLockBalanceInsufficient`, `test_ReentrantCancelAndRefundCannotReenterPurchase` (both contracts) |
| 14 | `previewRefund`'s `expiration == LIFETIME` is a Slither `incorrect-equality` flag, not a bug | `AlanaLock.previewRefund`, `AlanaLockPro.previewRefund` | `LIFETIME` is `type(uint256).max`, a fixed sentinel constant set once in `purchase()` — not a computed or externally-influenced value subject to precision drift, so strict equality is exactly correct here (the same comparison already exists, unflagged, in `purchase()` and `cancelAndRefund()`; Slither's detector just doesn't trigger consistently on every instance of an identical pattern). No fix applicable — `>=` would be semantically equivalent since `LIFETIME` is already the maximum possible `uint256`, so it would be a cosmetic change only. | Reviewed 2026-12-04; behavior covered by `test_PreviewRefundIneligibleCases`' lifetime-key case (both contracts) |

## Open items

- The brief mentioned a third email ("another security issue") that had not arrived as of
  2026-12-02. If/when it arrives, evaluate it the same way: don't treat unverified third-party
  claims as fact, extract any generally-applicable lesson, add a row here with a test.
- If ALANA members were onboarded through Unlock-hosted services, consider (independent of
  verifying any specific report) general hygiene advice: be cautious of unsolicited emails asking
  to "re-validate" tickets or reconnect wallets, and verify sender domains before acting.
