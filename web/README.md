# ALANA Protocol — membership web app

A minimal create + buy flow for ALANA Protocol membership locks. Vite + React + TypeScript +
wagmi + viem. No backend, no secrets — everything reads directly from the chain.

## Run locally

1. Deploy the contracts first (see the repo root `README.md`) so `../deployments/<chainId>.json`
   exists. This app reads that file directly to find the factory address — if it's missing, the
   create form will say so.
2. `npm install`
3. `npm run dev`
4. Connect a browser wallet (e.g. MetaMask) pointed at the same chain you deployed to (for local
   testing: add a network for `http://127.0.0.1:8545`, chain id `31337`, and import one of
   anvil's printed test private keys as an account).

## How it works

- **Create a membership** (`/`) — fills out `AlanaFactory.createLock(...)` and hands you a shareable
  URL for the new lock. Cover image + description are stored in this browser's `localStorage`
  only (see `src/lib/localLocks.ts`) — they are not on-chain and won't show up in a different
  browser.
- **Buy a membership** (`/lock/:chainId/:address`) — reads `keyPrice`, `expirationDuration`,
  `maxKeys`, `totalSupply`, `transferable`, and the connected account's key status directly from
  the lock contract, and calls `purchase(recipient, expectedPrice)`.
- **Chain config** (`src/lib/deployments.ts`) — globs every `../deployments/*.json` file so new
  networks "just work" once deployed, with no hardcoded addresses.

## Known limitations (prototype)

- No indexer: the home page only lists locks created in *this* browser. A lock created elsewhere
  is still fully usable via its direct `/lock/:chainId/:address` URL — it just won't appear in the
  list, and its cover image/description won't be known to this browser.
- No on-chain image/metadata hosting — `tokenURI` is left minimal in this pass (see root
  `DESIGN.md`).
