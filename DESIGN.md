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
