# ALANA Protocol

A minimal, independent membership-lock contract system for The ALANA Project, built to test a
lock/key membership design before any multi-chain deployment or audit work.

This is a **prototype** for local/testnet experimentation — not deployed to any live network yet.
See `DESIGN.md` for the full set of design decisions, `SECURITY-FINDINGS.md` for the security
lessons applied, and `THIRD_PARTY_NOTICES.md` for licensing.

## What's here

- `src/AlanaLock.sol` — a single membership lock: an ERC-721 "key" valid until it expires.
  One key per address; buying again extends it. Soulbound or transferable, and
  expiring-or-lifetime, are creator-chosen settings per lock, not global defaults.
- `src/AlanaFactory.sol` — deploys independent `AlanaLock` clones (EIP-1167). The factory owner
  can only register new lock templates — zero power over any lock once it exists.
- `test/` — Foundry test suite (41 tests, including a fuzz test on purchase accounting).
- `script/Deploy.s.sol` — deploys the factory + a template to a given RPC, writes
  `deployments/<chainId>.json`.
- `web/` — a minimal purchase + lock-creation page (Vite, React, viem, wagmi).

## What's deliberately out of scope for this pass

No protocol fee, no price hooks, no multi-chain deployment, no Slither/coverage CI gate, no member
migration, no mixin-by-mixin Unlock port. See `DESIGN.md` for why and what the plan is if/when
this moves beyond a prototype.

## Prerequisites

- [Foundry](https://getfoundry.sh) (`forge`, `anvil`, `cast`)
- Node.js (for `web/`)

## Build & test

```sh
forge build
forge test
forge coverage --report summary
```

## Run locally

```sh
# 1. Start a local chain
anvil

# 2. Deploy the factory + template to it (in another terminal)
export PRIVATE_KEY=<anvil-printed-test-key>
export ALANA_OWNER=<address you want as factory owner, e.g. anvil account 0>
forge script script/Deploy.s.sol:Deploy --rpc-url http://127.0.0.1:8545 --broadcast

# 3. Run the web app (see web/README.md)
cd web && npm install && npm run dev
```

## License

Contracts in `src/` are MIT licensed (see SPDX headers). See `THIRD_PARTY_NOTICES.md` for
third-party dependency licenses.
