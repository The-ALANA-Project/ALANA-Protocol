# ALANA Protocol — page store

The minimal backend behind the Manifold-style "creator publishes a public page for their
membership" feature. See `DESIGN.md` (root) for why this exists and why it's scoped this way.

## What it is (and isn't)

- A key-value store (SQLite) mapping `(chainId, lockAddress) → {description, imageUrl}`, plus a
  small mint-history event indexer (see below) — both backing the same claim page.
- Reads are public and unauthenticated — anyone can view a published page, same as anyone can
  already read a lock's price/supply directly from the chain.
- Writes require a signed message proving control of that lock's **current** `lockManager`
  (read live from the chain at write time, not cached) — no accounts, no passwords, no sessions.
- It never holds funds, never signs a transaction, and never acts as a relayer. It only ever reads
  from chains (to check `lockManager()`) and reads/writes its own small SQLite file.
- It is *not* a CMS: no rich text, no templates. Creators can either upload an image (pinned to
  IPFS via Pinata, see below) or paste an already-hosted `https://` URL of their own.

## Run locally

```sh
npm install
npm run dev      # tsx watch, http://localhost:8787
```

Optional env vars:
- `PORT` — defaults to `8787`.
- `DB_PATH` — defaults to `server/data.sqlite`.
- `RPC_URL_<chainId>` — e.g. `RPC_URL_31337=http://127.0.0.1:8545` (that one has a built-in
  default; any other chain needs this set explicitly, matching the "no guessed RPC/addresses"
  rule used elsewhere in this repo).
- `PINATA_JWT` — enables image upload. Without it, the upload endpoint returns 501 and creators
  just paste their own image URL instead; nothing else breaks.
  - Create one at [app.pinata.cloud](https://app.pinata.cloud) → API Keys → New Key.
  - Leave **Admin off**. Under **V3 Resources**, set **Files → Write** only (leave Groups,
    Gateways, Analytics, and Legacy Endpoints untouched) — least-privilege, matching this repo's
    general approach to scoping everything as narrowly as possible.
  - This server calls Pinata's **V3** Files API (`uploads.pinata.cloud/v3/files`), not the legacy
    `pinFileToIPFS` endpoint, so the key must have the V3 `Files: Write` scope, not a Legacy one.
- `PINATA_GATEWAY_URL` — optional, e.g. `https://your-gateway.mypinata.cloud/ipfs`, if you have a
  dedicated gateway (like the one the-alana-project.xyz already uses) rather than the public
  `gateway.pinata.cloud`.

## API

- `GET /api/pages/:chainId/:address` → `404 { exists: false }` or
  `200 { exists: true, description, imageUrl, updatedAt }`
- `PUT /api/pages/:chainId/:address` with body
  `{ description, imageUrl, timestamp, signature }` where `signature` is over the exact string
  from `buildPublishMessage` (see `src/verify.ts`, mirrored in `web/src/lib/pagesApi.ts`) signed
  by the address that is *currently* this lock's `lockManager`. Rejects if the signer doesn't
  match, or if `timestamp` is more than 5 minutes old (bounds replay — not a full nonce store,
  documented simplification for a prototype).
- `POST /api/pages/:chainId/:address/image` — multipart form with fields `file`, `timestamp`,
  `signature` (same signature scheme as `PUT`, so uploading still requires proving control of a
  real lock — keeps this server's Pinata quota from being an open file host). Returns
  `{ imageUrl }` on success, `501` if `PINATA_JWT` isn't configured.
- `GET /api/mint-history/:chainId/:address?limit=&offset=` → syncs this lock's `KeyPurchased`/
  `KeyGranted` logs incrementally (see `src/indexer.ts` — a per-lock "last scanned block"
  watermark in `index_cursors`, not a full re-scan from genesis on every request), then returns
  `{ events: [{transactionHash, logIndex, blockNumber, timestamp, recipient, tokenId, pricePaid,
  granted}], indexedToBlock, caughtUp }`, newest first. `caughtUp: false` means this lock was so
  far behind that one request's catch-up budget (~100k blocks) ran out before reaching the chain
  tip — re-request to continue. No reorg handling (documented simplification, see `indexer.ts`'s
  top comment) — fine for a prototype on a local/low-volume chain, not a real network.
