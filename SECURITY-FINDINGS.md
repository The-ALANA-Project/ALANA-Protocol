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
| 1 | No hot-wallet purchaser or relayer | Architecture | Purchases are entirely client-side (`web/`); the buyer's own connected wallet signs and pays. No backend/relayer exists in this repo. | N/A — structural (no such component exists to test) |
| 2 | Close the check/use price mismatch | `AlanaLock.purchase` | `expectedPrice` parameter; reverts with `PriceMismatch` if the live `keyPrice` has moved since the caller quoted it | `test_RevertsOnStalePrice` |
| 3 | No silent donations / overpayment | `AlanaLock.purchase` | `msg.value` must equal `keyPrice` exactly; reverts with `InsufficientPayment` either direction | `test_RevertsOnValueMismatch_Under`, `test_RevertsOnValueMismatch_Over` |
| 4 | Price must not depend on caller/referrer | `AlanaLock.purchase` | No referrer parameter or hook exists; price is purely `keyPrice` for every caller | `test_PriceIsIdenticalForDifferentBuyers` |
| 5 | Restrict price hooks (manager-only, contract-only, lockable) | N/A this pass | No hook system exists yet (see `DESIGN.md` §5) — nothing to restrict. Apply this rule when/if hooks are added. | Checklist item for future work |
| 6 | Never grant ERC-20 approvals from a service wallet | N/A this pass | Purchases are native-ETH only in this prototype; no ERC-20/approval flow exists | N/A — structural |
| 7 | Reentrancy on purchase/grant/withdraw must revert, not succeed | `AlanaLock` | `nonReentrant` (transient-storage guard, OZ `ReentrancyGuardTransient`) on `purchase`, `grantKeys`, `withdraw` | `test_ReentrantPurchaseIsBlocked`, `test_ReentrantWithdrawIsBlocked` |
| 8 | No mutable global protocol fee / no owner control over existing locks | `AlanaFactory` | No fee variable or function exists anywhere in the system; factory owner can only register templates | `test_FactoryHasNoFeeFunction` |
| 9 | No global metadata fallback | `AlanaLock.tokenURI` | Each lock stores and serves only its own `baseTokenURI`, set at creation, manager-updatable | `test_TokenURIUsesThisLocksOwnBaseURI` |

## Checklist for any future backend/email/marketplace code

(From the brief's design rules — apply before writing any off-chain service for this project.)

- [ ] Every route is authenticated and authorized by default.
- [ ] Authorization checks the *same* value the handler acts on (never a path param checked while
      the handler reads a body field, or vice versa).
- [ ] Responses return the minimum data needed (e.g. `{ exists: boolean }`, not a full record).
- [ ] Outbound email requires a shared secret or has no public trigger route; sender is fixed;
      content is escaped.
- [ ] No hot-wallet relayer signs or pays on a user's behalf.

## Open items

- The brief mentioned a third email ("another security issue") that had not arrived as of
  2026-12-02. If/when it arrives, evaluate it the same way: don't treat unverified third-party
  claims as fact, extract any generally-applicable lesson, add a row here with a test.
- If ALANA members were onboarded through Unlock-hosted services, consider (independent of
  verifying any specific report) general hygiene advice: be cautious of unsolicited emails asking
  to "re-validate" tickets or reconnect wallets, and verify sender domains before acting.
