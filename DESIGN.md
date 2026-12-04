# Design decisions — ALANA Protocol v0 (prototype)

Scope of this pass: a minimal, locally-testable membership lock + factory, built to validate the
contract design before any multi-chain deployment, audit, or member migration work. See
`README.md` for what's deliberately out of scope for now.

## Why original contracts instead of a line-by-line Unlock port

The original handoff brief called for sparse-cloning Unlock's mixin files (`MixinKeys`,
`MixinPurchase`, `MixinLockCore`, etc.) and rewriting the `IUnlock`-coupled parts in place. For
this first prototype, scope was narrowed (by Stella, 2026-12-02) to "a very minimal prototype to
test the contract." Porting ~10 mixin files and then stripping out hooks, protocol-fee callbacks,
and multi-key-per-owner support would have produced a Frankenstein port of code built for a much
larger feature set. Instead, `AlanaLock.sol` and `AlanaFactory.sol` are original, minimal
contracts that implement only the behavior this prototype needs. No Unlock code is copied (see
`THIRD_PARTY_NOTICES.md`). If/when the full multi-chain plan is picked back up, the mixin-based
port is a legitimate separate next step — this prototype does not block it.

## 1. Upgradeability

Clones (EIP-1167) of an immutable `AlanaLock` implementation, registered on `AlanaFactory` via
`registerTemplate`. No proxy admin exists anywhere — once a lock is cloned, nothing can change its
code. Trade-off accepted: a bug requires a new template and a migration, not a hotfix.

## 2. Protocol fee

None. There is no fee callback, no fee variable, and no function that could introduce one without
changing the contract's bytecode (`test_FactoryHasNoFeeFunction` in `AlanaFactory.t.sol` asserts
common fee/withdraw selectors don't resolve on the factory).

## 3. Factory powers

`AlanaFactory` owner (`Ownable2Step`) may only call `registerTemplate`. It has no function that
touches an existing lock's fee, metadata, code, or funds. `createLock` is callable by anyone —
the factory does not gate who can spin up a membership lock.

## 4. Metadata

No global base URI anywhere in the system. Each lock stores its own `baseTokenURI`, set at
creation and updatable only by that lock's manager (`setBaseTokenURI`). `tokenURI` never falls
back to anything else.

## 5. Price hooks

Out of scope for this prototype. There is no `onKeyPurchaseHook` or any caller-supplied referrer
in `purchase` — the price is always `keyPrice`, full stop (`test_PriceIsIdenticalForDifferentBuyers`).
If a hook system is added later, the brief's restrictions still apply: manager-only to set, must
be a contract, with a `hooksLocked` permanent-lock flag.

## 6. Donations / price mismatch

Revert on any mismatch. `purchase(recipient, expectedPrice)` reverts if `expectedPrice` no longer
matches the live `keyPrice` (closes the check/use gap described in the brief's security section),
and separately reverts if `msg.value != keyPrice` — no silent over/under-payment either direction.

## 7. Solidity / OpenZeppelin versions

Solidity `0.8.26`, OpenZeppelin Contracts 5.x (`openzeppelin-contracts` for non-upgradeable pieces
— `Ownable2Step`, `Clones`, `ReentrancyGuardTransient`; `openzeppelin-contracts-upgradeable` only
for `ERC721Upgradeable`, since the lock's storage needs to be initializer-based to work correctly
behind a clone). `evm_version = cancun` (required for `ReentrancyGuardTransient`'s transient
storage).

## Creator-configurable settings (not global defaults)

Two behaviors are **per-lock choices made at `createLock` time**, not fixed decisions baked into
every lock:

- **`transferable`** — if `false` (default-recommended), keys are soulbound: any transfer between
  two non-zero addresses reverts (`KeysAreNonTransferable`). If `true`, transfers are allowed, but
  only to an address that doesn't already hold a key on that lock (`RecipientAlreadyHasKey`) —
  this keeps the one-key-per-address model consistent.
- **Lifetime membership** — passing `expirationDuration = 0` creates a membership that never
  expires (`keyExpirationTimestampFor` returns `LIFETIME`, i.e. `type(uint256).max`). Re-buying a
  lifetime key reverts (`AlreadyLifetimeMember`) rather than silently taking payment for nothing.
- **Payment currency** — a lock settles in native ETH (`paymentToken == address(0)`) or in the
  factory's currently-registered USDC token (`payInUsdc = true` at creation), captured immutably
  into the lock. Decided 2026-12-02: creators choose per lock rather than the protocol picking one
  currency for everyone — Stella's reasoning was that ETH's volatility is a real cost some
  creators won't want to accept, and "who are we to make that decision for them?" The factory
  owner's `setUsdcToken` only affects *future* `createLock` calls; changing it never touches a
  lock that already captured a payment token (`test_CreateLockWithUsdcCapturesFactorysCurrentUsdcToken`).
  USDC purchases use `SafeERC20.safeTransferFrom(msg.sender, ...)` — the buyer approves their own
  purchase from their own wallet, which is exactly the safe pattern security lesson #5 called for
  ("exact-amount approvals... from the buyer only"), not a service-wallet approval. The only token
  address a lock can ever use is one the factory owner explicitly registered (not arbitrary
  creator-supplied input), so there's no path to a malicious fake-USDC token on an ALANA lock.
  The frontend also shows a live, informational ETH/USD reference price (public CoinGecko API,
  refreshed every 2 minutes) when a creator is pricing in ETH — this is display-only and never
  affects what's actually stored on-chain or what a buyer pays.
- **Multiple lock managers** (added 2026-12-02) — a lock can have more than one manager, not just
  one. `isLockManager(address)` replaces the old single `lockManager` getter; `lockManagers`
  (array) + `getLockManagers()` let the UI enumerate them. Any manager can call `addLockManager`
  or `removeLockManager`, but `removeLockManager` reverts on the last remaining manager
  (`CannotRemoveLastManager`) — a lock can never end up with zero managers and permanently
  unreachable funds/`grantKeys`. `createLock` takes `managers: address[]` (at least one required)
  instead of a single address.

## Simplifications vs. full Unlock semantics (documented, not hidden)

- **One key per address**, not Unlock's multi-key-per-owner model. Buying again extends the
  existing key instead of minting a second one. This matches the described test scenario exactly
  ("buy, see the valid key, buy again to extend, let time pass, see it expire") and keeps
  `getHasValidKey`/`keyExpirationTimestampFor` simple address-keyed reads instead of needing a
  token ID.
- **No price hooks, no referrer program, no protocol fee, no discount codes** — all out of scope
  for this pass (see section 5 above and `README.md`).

## Security lessons applied (from the handoff brief, section 3)

These are applied as general good practice, independent of any unverified third-party claims
about Unlock's hosted backend (that narrative is deliberately not reproduced here — see commit
message / conversation history if that decision needs revisiting):

| Lesson | Applied as |
|---|---|
| No hot-wallet purchaser/relayer | Purchases are client-side only; the buyer's own wallet pays its own gas and price. No backend exists in this repo. |
| Close the check/use price gap | `expectedPrice` param on `purchase`, reverts on mismatch — `test_RevertsOnStalePrice` |
| No silent over/under-payment | `msg.value` must equal `keyPrice` exactly — `test_RevertsOnValueMismatch_Under`, `test_RevertsOnValueMismatch_Over` |
| Price independent of caller/referrer | No referrer parameter exists; price is purely `keyPrice` — `test_PriceIsIdenticalForDifferentBuyers` |
| Reentrancy on purchase/grant/withdraw | `nonReentrant` (transient-storage guard) on all three — `test_ReentrantPurchaseIsBlocked`, `test_ReentrantWithdrawIsBlocked` |
| Manager-only fund/control actions | `onlyLockManager` on `withdraw`, `grantKeys`, `updateKeyPrice`, `setBaseTokenURI`, `transferLockManager` |

## Manifold-style public sales pages (built 2026-12-02)

Stella liked Manifold's UX of "creator makes their own branded sales page when they mint" and
wanted it for ALANA, slightly customizable, without making the build heavier than necessary.

Research into Manifold's actual architecture (claim pages, `app.manifold.xyz` widgets) found their
own answer is "not backend-less" — page config, branding, and the slug→claim mapping are served
from Manifold's infrastructure, even though the economic terms (price, supply, dates) are read
live from their claim contracts. A pure URL-encoded, no-backend approach can match that economic
trustlessness (which `AlanaLock` already does, with no hooks or oracle dependency), but can't
cleanly deliver a short shareable link plus a real cover image plus edit-after-publish — URL
length limits make that combination impractical.

**Decision: a minimal key-value store, not a CMS.** `server/` maps `(chainId, lockAddress) →
{description, imageUrl}`. Reads are public and unauthenticated (same trust model as reading the
chain directly). Writes require a signed message recovered against that lock's `lockManager()`,
read live on-chain at request time — no user accounts, no passwords, no sessions, and the server
never holds funds or signs a transaction (see `SECURITY-FINDINGS.md` row 10 for the exact
authorization check, and the security rules it satisfies). `web/src/pages/LockPage.tsx` shows the
published page to everyone, and a "Publish" section to the connected lock manager only.

Known limitations of this first version, left as explicit next steps rather than hidden: image
*hosting* isn't built — creators paste an already-hosted `https://` URL rather than uploading a
file (ALANA's own site uses Pinata/IPFS already; wiring that in is a reasonable next increment,
but needs an API key/credential decision first, not assumed here). The 5-minute replay window is a
timestamp bound, not a real nonce store — fine for this threat model (worst case is a replayed
publish of the *same* content within 5 minutes) but worth revisiting if the write surface grows.

## Future work: protocol revenue fee (not built yet, 2026-12-02)

Stella raised wanting ALANA Protocol itself to earn revenue: a lower fee (e.g. 1%) on a creator's
independent/direct sales, and a higher fee (e.g. 5%) when a creator sells through an ALANA
marketplace, applied per key sold, controllable from ALANA's own backend/wallet.

This is a reasonable business goal, but it re-opens the exact risk class section 1 of the original
handoff brief flagged against Unlock: *"`Unlock.setProtocolFee(uint)` is `onlyOwner` with no upper
cap. A hostile Unlock owner could... divert every ALANA purchase revenue... with no action by the
lock manager."* A single mutable, ALANA-controlled fee on existing locks is the same mechanism,
just with ALANA as the trusted party instead of Unlock Inc.

**Recommended design (not yet implemented) — two separate, hard-capped levers instead of one
mutable global fee:**

1. **Base fee** — chosen once per lock at creation time (e.g. creator picks 1%), stored
   immutably, hard-capped in the contract (e.g. `MAX_FEE_BPS = 500`, i.e. 5%) so no key — however
   compromised — can ever divert more than the cap, and no one can change it after the fact.
   Applies to direct/independent sales, split off automatically on each `purchase()` and pushed to
   an ALANA treasury address.
2. **Marketplace fee** — a separate `AlanaMarketplace` contract with its own hard-capped cut
   (e.g. 5%), applied only to sales it actually routes. A creator opts in by listing there; this
   never changes the economics of their existing direct-sale lock, because the lock's own
   immutable base fee is untouched.

This avoids a single switch that lets ALANA's wallet silently reprice an already-live lock a
creator didn't opt into — the two fee tiers come from two different, narrowly-scoped contracts
rather than one mutable value on the lock itself.

**Open questions for when this is built:** treasury address management (single wallet now, same
multisig-handoff plan as the factory owner later), whether the base fee can ever be 0%
(creator opts out entirely), and whether `AlanaMarketplace` needs its own audit pass given it
would hold/route buyer funds before forwarding them.

## Verification run (local, 2026-12-02)

- `forge build` — compiles clean (lint warnings only, no errors)
- `forge test` — 49/49 passing, including a 256-run fuzz test on purchase accounting invariants
  and a full ETH + USDC purchase/withdraw path (approve → purchase → withdraw, insufficient
  allowance, native value sent alongside a token purchase)
- `forge coverage` — `src/`: 100% lines, 99.0% statements, 90%+ branches (exceeds the 90%-line
  target; branch gaps are defensive checks exercised indirectly rather than directly)
- `slither` (run per-file via direct solc invocation — see note below) — no High/Medium findings
  in `AlanaLock.sol` or `AlanaFactory.sol`, before or after the USDC changes; only Low/Informational
  notes (event-after-external-call ordering, timestamp comparisons, a benign "zero-check" nit on
  `paymentToken` where `address(0)` is an intentionally valid value, naming convention on OZ's own
  library code)
- Local deploy to anvil (chain 31337): `AlanaFactory` + a `MockERC20` USDC stand-in deployed,
  `owner()` verified on-chain to match the `ALANA_OWNER` env var, `deployments/31337.json` written

Note: `slither <foundry-project-dir>` currently fails against this Foundry 1.10.1 /
crytic-compile combination (`Unknown file: foundry-pp/DeployHelper...`), a known
crytic-compile/Foundry compatibility gap unrelated to this code. Worked around by running Slither
directly against each `src/*.sol` file via `--compile-force-framework solc` with the project's
remappings. Revisit before the audit gate in case a project-wide run becomes necessary.

## Two lock tiers: AlanaLock ("Lite") and AlanaLockPro ("Pro") — 2026-12-03

ALANA Protocol is being extended for a third-party creator (Unlock-experienced) who needs a fuller
feature set than ALANA's own memberships use — restoring the features originally scoped out,
per a correction brief reviewed against `PublicLock`. Rather than adding these as opt-in flags on
the single existing `AlanaLock` contract, they live in a **new, separate contract,
`AlanaLockPro`**, registered as a second template on the same factory. Reasoning: features like
ERC-721 enumeration add real per-transaction gas cost to *every* mint/transfer/burn, unconditionally,
regardless of whether a given lock actually uses the feature — that cost would otherwise be forced
onto every buyer of ALANA's own simple locks for a feature they never benefit from. A creator (or
`createLiteLock`/`createProLock` caller) now explicitly picks the tier at creation.

**Measured gas cost of enumeration** (not estimated — isolated single-call `forge test
--gas-report` runs, `src/AlanaLockPro.sol` vs `src/AlanaLock.sol`, same scenario):

| Operation | Lite | Pro | Difference |
|---|---|---|---|
| First purchase (mint) | 148,649 | 178,831 | +30,182 (+20%) |
| Transfer | 68,005 | 74,140 | +6,135 (+9%) |

This is the real cost of `ERC721EnumerableUpgradeable`'s `_ownedTokens`/`_allTokens` bookkeeping.
It confirms the dual-template split was worth the added maintenance (two contracts to keep in
sync) rather than a shared contract with feature flags.

`AlanaFactory` now has two independent template slots (`liteTemplate`, `proTemplate`, each with
its own `registerXTemplate` setter) instead of one `currentTemplate`, and two creation entry
points, `createLiteLock`/`createProLock`, each with its own tightly-scoped params struct rather
than one struct with fields that are meaningless for the other tier.

### AlanaLockPro: items 1+2 from the correction brief (multi-key + enumeration)

- `maxKeysPerAddress` (per lock, ≥1, manager-editable via `updateMaxKeysPerAddress`). With the
  default of 1, `purchase` behaves identically to `AlanaLock` — buying again extends the existing
  key. Above 1, `purchase(recipient, tokenIdToExtend, expectedPrice)` mints a new key while under
  the limit (`tokenIdToExtend == 0`), or extends a specific key once the caller passes its ID.
- No more `keyOf[account]` mapping — `AlanaLockPro` inherits `ERC721EnumerableUpgradeable`, so
  `balanceOf`/`tokenOfOwnerByIndex`/`totalSupply` (now a function, not a state variable) are the
  source of truth. `getHasValidKey`/`totalKeys` iterate an account's keys via
  `tokenOfOwnerByIndex` rather than reading a single mapping.
- Transfers check the *recipient's* `balanceOf` against `maxKeysPerAddress` in `_update`, not a
  single "already has a key" flag.
- **Decision**: lowering `maxKeysPerAddress` below a wallet's current key count never revokes or
  burns their existing keys — it only blocks that wallet from acquiring more until they're back
  under the new cap (mirrors how `updateExpirationDuration` only affects future purchases).
- `grantKeys` was ported as-is for this phase (mint if the recipient has zero keys, otherwise
  extend their first key by overwriting its expiration) — a granter role, forward-only extension
  rule, and `grantKeyExtension` are brief item 8, an explicit next phase, not silently folded in
  here.

### Lite-side additions (applies to both tiers, ported to each contract)

- `owner()`/`isOwner()` — display-only, returns `lockManagers[0]`, grants no privileged power
  (every real check is `isLockManager`). **Fixed `removeLockManager`**: it previously used
  swap-and-pop, which would have silently handed `owner()` to whichever manager happened to be
  last in the array when manager 0 was removed. Now shifts remaining managers down to preserve
  order, and emits `OwnershipTransferred` only when index 0 actually changes.
- `burn(tokenId)` — owner or approved address only, pays nothing, works on soulbound locks (the
  `transferable` check only blocks transfer between two non-zero addresses, not a burn to
  `address(0)`), frees a slot under the supply cap, token IDs are never reused.
- `setSalesPaused(bool)` — blocks only `purchase`; every other function (reads, transfers, burns,
  refunds-when-built, `grantKeys`, `withdraw`, manager actions) keeps working while paused, so
  members can always exit and managers can always withdraw.
- Editing: `updateMaxKeys` (reverts below current supply), `updateExpirationDuration` (future
  purchases only, existing keys untouched), `setNameAndSymbol` (own `_lockName`/`_lockSymbol`
  storage, overriding `name()`/`symbol()` rather than relying on OZ's init-only internal storage).
- `withdraw` signature changed from `withdraw(address payable to)` to
  `withdraw(address tokenAddress, address payable recipient, uint256 amount)` — matches Unlock's
  own `PublicLock.withdraw` naming and shape. `amount == 0` withdraws everything (old behavior);
  a nonzero amount allows a partial withdrawal, which `item 3`'s planned `refundReserve` will
  depend on (a withdraw that always drains the full balance can't honor a reserve). `tokenAddress`
  also lets a manager recover a stray token sent to the lock by mistake, not just the lock's own
  configured `paymentToken`.

### Payment tokens: allow-list replaces `usdcToken`/`payInUsdc` (brief item 7, infrastructure only)

`AlanaFactory.allowedPaymentTokens(address) -> bool` + `addPaymentToken`/`removePaymentToken`
(owner-only) replace the old single `usdcToken` slot and `payInUsdc` boolean. Both
`createLiteLock` and `createProLock` take a `paymentToken` address directly and revert
(`PaymentTokenNotAllowed`) unless it's `address(0)` (native ETH) or on the allow-list. Removing a
token from the allow-list never affects a lock that already captured it — same non-retroactive
principle as the old `setUsdcToken`. WETH/other-token support and the per-chain verified address
table (brief item 7) are not wired in yet — only the allow-list mechanism itself.

### Not built yet (explicit next phases, per the brief's own order of work)

Refunds/cancellation (item 3, including the agreed lifetime-key cooling-off window design —
see below), referral fees (item 4), hooks (item 5), `grantKeys` improvements — granter role,
forward-only rule, `grantKeyExtension` (item 8), `contractURI`/royalties (item 9), and the
remaining section-10 items (recurring renewals, per-key key manager, batch purchase).

**Lifetime-key refund policy, decided 2026-12-03** (resolves the brief's "state the choice" for
item 3): a lifetime key's term is infinite, so "refund proportional to remaining time" has no
sensible value to compute. Decision: a per-lock manager-set `lifetimeRefundWindowSeconds`
(default 0). If the key owner calls `cancelAndRefund` within that window of their purchase
timestamp, they get `pricePaidForId * (10000 - refundPenaltyBps) / 10000` — no time-proportion
term, since within the window the key is treated as effectively unused. Outside the window (or
when the window is 0, i.e. not set), self-service refund on a lifetime key reverts; a manager can
still use `expireAndRefundFor` at their discretion. Not implemented yet — this is the design
decision item 3 will build against.

### Slither (per-contract direct-solc workaround, same method as the original verification run)

No new High/Medium findings introduced by any of the above. Both `AlanaLock.sol` and
`AlanaLockPro.sol` carry the same two pre-existing, already-reviewed patterns Slither's default
severity mapping calls High/Medium but which are accepted-by-design: `arbitrary-send-eth` on
`withdraw` (manager-gated via `onlyLockManager`, recipient is an intentional parameter — this is
the feature, not a bug) and `reentrancy-no-eth` in `grantKeys` (external call via `_safeMint`
before the expiration-timestamp write, but the whole function is `nonReentrant`, so no reentrant
call into any guarded function can succeed). One new Pro-specific Medium
(`uninitialized-local` on `purchase`'s `isNewKey`) was fixed by making the `false` default
explicit — Solidity already zero-initializes `bool`, so this was a clarity fix, not a functional
bug. All other High/Medium hits are inside OpenZeppelin's own audited library code (e.g.
`Math.mulDiv`'s intentional bitwise tricks), not ours.

## Mint-history event indexer (built 2026-12-03)

The claim page's "Mint history" section originally read a lock's entire `KeyPurchased`/
`KeyGranted` log history live via `getLogs({fromBlock: 0n, toBlock: 'latest'})` on every page
load — fine for a prototype on a local chain with a handful of events, but it re-scans from
genesis every time, which doesn't scale once a lock has real transaction volume. Stella flagged
this explicitly rather than letting it stay as a known prototype shortcut: "we have gone far
beyond prototyping at this point."

**What was built:** `server/src/indexer.ts` — a per-lock incremental sync, not a standalone
always-running worker process. `index_cursors` stores the last block scanned per
`(chainId, lockAddress)`; `GET /api/mint-history/:chainId/:address` calls `syncMintEvents` (which
only reads the delta since that cursor, chunked at 2000 blocks per `eth_getLogs` call to stay
under typical RPC provider range caps) before reading from the `mint_events` table it populates.
Concurrent requests for the same never-before-synced lock are deduped via an in-process
`inFlight` map so they don't race the same block range into the DB.

**Why on-demand sync rather than a background poller:** there's no registry of "every lock that
exists" to poll proactively (the factory emits `LockCreated`, but nothing currently indexes
*that*) — a lock only becomes known to this server the first time someone views its claim page,
same trust/discovery model as the existing pages store. On-demand catch-up on each request
achieves the same end result (fast reads backed by a persistent index) without needing that
separate discovery problem solved first.

**Documented simplification, not hidden:** no reorg handling. A block's events are written once
read and never revisited if a later reorg replaces that block. Acceptable for a local/low-volume
chain; a real-network version would need to re-scan and reconcile the last few blocks on every
sync, or track block hashes and detect divergence.

token_id/price_paid are stored as `TEXT` (decimal strings), not `INTEGER` — SQLite's 64-bit
signed integer could in principle hold most realistic values, but storing as text avoids any
precision assumption and round-trips through JSON/BigInt cleanly on the frontend side
(`web/src/lib/pagesApi.ts`'s `fetchMintHistory`).

## Refunds/cancellation (brief item 3, built 2026-12-04)

Implements against the lifetime-key refund policy already decided above. Added identically to
both `AlanaLock` and `AlanaLockPro`:

- `pricePaidForId`/`purchaseTimestampForId`/`durationGrantedForId` (new per-token mappings, set in
  `purchase()`): track only the **most recent** purchase/extension for a token, not a full ledger
  of every purchase ever made against it. `grantKeys` deliberately never touches these — a
  manager-granted (free) key has `pricePaidForId == 0`, so `cancelAndRefund` on it reverts
  `NothingToRefund`; give it up with `burn()` instead, or a manager can still force a refund via
  `expireAndRefundFor`.
- `cancelAndRefund(tokenId)` — self-service, caller must own or be approved for the key.
  - **Time-limited key:** refund = `pricePaidForId * min(timeRemaining, durationGrantedForId) /
    durationGrantedForId * (10000 - refundPenaltyBps) / 10000`. The `min(...)` cap is the subtle
    part: it bounds the prorated amount at what *this* purchase actually bought, so time rolled
    over from an earlier purchase (buy 30 days, wait 29, buy 30 more — now ~59 days are on the
    key) or topped up for free via `grantKeys` is never counted as refundable, and a refund can
    never exceed `pricePaidForId`. The simplification this accepts: a member who extends before
    cancelling forfeits refund-eligibility on the earlier, already-overwritten tranche — covered
    by `test_ExtendingResetsRefundBasisToLatestPurchaseOnly` in both test suites.
  - **Lifetime key:** no "time remaining" to prorate, so it uses the already-decided
    `lifetimeRefundWindowSeconds` cooling-off window instead (default 0 = self-service refund
    disabled for lifetime keys on that lock).
  - Reverts — does not partially pay — if the lock's own balance can't cover the computed amount
    (`InsufficientLockBalance`), so a manager withdrawing funds can never silently leave a pending
    refund unpayable; `test_CancelAndRefundRevertsIfLockBalanceInsufficient` confirms the key also
    stays intact (un-burned) when this happens, not just that the call reverts.
  - Burns the key via the same `_burnKey` path `burn()` now also calls (refactored out, DRY),
    so `burnReducesSupply` semantics apply identically to a self-service refund as to a plain burn.
- `expireAndRefundFor(tokenId, refundAmount)` — manager override, pays whatever amount the manager
  chooses rather than the self-service formula (a goodwill refund outside the normal window, or
  for a key that was never purchased).
- `setRefundPenaltyBps`/`setLifetimeRefundWindowSeconds` — manager-only setters, both default to 0
  (no penalty; lifetime self-service refund disabled). Not factory/`InitParams` fields — these are
  post-creation settings like `updateKeyPrice`/`setSalesPaused`, not creation-time choices.
- `previewRefund(tokenId) view returns (uint256 refundAmount, bool eligible)` — mirrors
  `cancelAndRefund`'s branching exactly, as booleans instead of reverts, so the frontend can show
  the exact amount (or why it's 0) before a member commits to a transaction.

**Gas:** `purchase()` gained ~60k gas (3 new non-zero SSTOREs for the refund-tracking fields) —
measured, not estimated: 215325 gas for a first purchase vs. ~155k before this change.
`cancelAndRefund` costs ~63k gas (native-ETH, time-prorated path); `expireAndRefundFor` ~65k.

**Slither:** one new finding beyond the two pre-existing accepted patterns (row 12 of
`SECURITY-FINDINGS.md`) — `incorrect-equality` on `previewRefund`'s `expiration == LIFETIME`
check, which is a false positive (`LIFETIME` is a fixed sentinel constant, not a computed value;
the identical comparison already exists unflagged in `purchase()`/`cancelAndRefund()` — see row 14
of `SECURITY-FINDINGS.md`). Otherwise only `Low`/`Informational` notes on the new code (`timestamp`
comparisons, a low-level `.call` in `_payOut`), both matching patterns already accepted elsewhere
in these contracts (every expiration check already relies on `block.timestamp`; `withdraw()`
already uses the same low-level `.call{value}()` form). Coverage: 97.73%/95.38%/86.30%/100%
(lines/statements/branches/funcs) on `AlanaLock.sol`, 94.44%/91.35%/77.78%/94.29% on
`AlanaLockPro.sol` — the only uncovered functions on either contract are the pre-existing,
already-accepted `supportsInterface`/`_increaseBalance` override boilerplate on Pro.

**Not built as part of this pass:** referrals (item 4), price hooks (item 5), the WETH/verified
address-table part of item 7, `grantKeys` granter-role/forward-only-rule/`grantKeyExtension`
(item 8), `contractURI`/royalties (item 9), and the remaining item 10 pieces (recurring renewals,
per-key key manager, batch purchase) — still tracked as explicit next phases.

## Referral fees (brief item 4, built 2026-12-04)

Added identically to both `AlanaLock` and `AlanaLockPro`. Design decisions, since the brief only
says "referrals" without specifying a mechanism:

- **`purchase()` gained a `referrer` parameter** (breaking signature change, same as `AlanaLockPro`
  already having a different signature from `AlanaLock` for `tokenIdToExtend`) — `address(0)` means
  no referrer. The fee comes **out of the lock's own proceeds, never added on top**: the buyer
  still pays exactly `keyPrice` either way, so `msg.value`/`transferFrom` logic is unchanged —
  only bookkeeping on what the lock nets back is affected.
- **Default rate + per-referrer overrides** (`defaultReferrerFeeBps` + `referrerFeeBpsOverride` /
  `hasReferrerFeeOverride`), mirroring how real affiliate programs work: a baseline rate for anyone,
  negotiated rates for specific partners. The override needs its own `bool` flag rather than
  treating `0` as "no override" — a manager explicitly zeroing one referrer's rate (e.g. to cut off
  a bad-faith one) must stick, not silently fall back to the default.
- **Pull, not push.** Fees accrue in `referrerBalance[referrer]` at purchase time; the referrer
  calls `withdrawReferrerFees()` themselves to claim. Deliberately *not* paid out directly during
  `purchase()`: the existing push patterns elsewhere in these contracts (`withdraw`,
  `cancelAndRefund`) are all safe to push because the recipient is always the caller themselves or
  a manager's own deliberate choice — but a referrer is chosen by the **buyer**, so a broken or
  malicious referrer contract that reverts on receiving ETH could otherwise brick *other buyers'*
  purchases just by being named as the referrer. Pull avoids that entirely: a bad referrer address
  can only ever fail its own withdrawal.
- **`withdraw()` now excludes `referrerReserve`** from what a manager can take, when withdrawing in
  the lock's own `paymentToken` specifically (a stray different token is unaffected) — same
  anti-footgun as refunds (`SECURITY-FINDINGS.md` row 13), just enforced by capping the available
  balance rather than reverting, consistent with `withdraw()`'s existing cap-not-revert behavior.
- **Self-referral (`referrer == recipient`) silently accrues no fee** rather than reverting the
  purchase — friendlier than blocking someone who happens to use their own link by accident.

**Gas:** `purchase()` with no referrer is unchanged (215533 gas) — the `referrer != address(0)`
check short-circuits cheaply. With a referrer and a nonzero fee rate: 266573 gas (two new non-zero
SSTOREs for `referrerBalance`/`referrerReserve`, plus the new event). `withdrawReferrerFees`:
21605 gas.

**Slither:** no new distinct findings — `_payOut` (the shared refund/referral-payout helper) picks
up its own `arbitrary-send-eth` flag now that `withdrawReferrerFees` is a second caller, but it's
the same already-accepted pattern as `withdraw` (see `SECURITY-FINDINGS.md` row 12, extended).
Coverage: 98.00%/95.56%/84.88%/100% (lines/statements/branches/funcs) on `AlanaLock.sol`,
95.08%/91.93%/77.66%/94.87% on `AlanaLockPro.sol`.

**Not built as part of this pass:** no dedicated frontend UI for setting *per-referrer* override
rates (the contract function exists; only the lock-wide default rate has a settings field) — a
manager who wants a custom rate for a specific partner needs to call `setReferrerFeeBps` directly
for now, same kind of scope boundary already drawn elsewhere (e.g. item 7's WETH address table).
