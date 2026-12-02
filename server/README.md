# ALANA Protocol — page store

The minimal backend behind the Manifold-style "creator publishes a public page for their
membership" feature. See `DESIGN.md` (root) for why this exists and why it's scoped this way.

## What it is (and isn't)

- A key-value store (SQLite) mapping `(chainId, lockAddress) → {description, imageUrl}`.
- Reads are public and unauthenticated — anyone can view a published page, same as anyone can
  already read a lock's price/supply directly from the chain.
- Writes require a signed message proving control of that lock's **current** `lockManager`
  (read live from the chain at write time, not cached) — no accounts, no passwords, no sessions.
- It never holds funds, never signs a transaction, and never acts as a relayer. It only ever reads
  from chains (to check `lockManager()`) and reads/writes its own small SQLite file.
- It is *not* a CMS: no rich text, no templates, no image upload/hosting (creators paste an
  already-hosted `https://` image URL).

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

## API

- `GET /api/pages/:chainId/:address` → `404 { exists: false }` or
  `200 { exists: true, description, imageUrl, updatedAt }`
- `PUT /api/pages/:chainId/:address` with body
  `{ description, imageUrl, timestamp, signature }` where `signature` is over the exact string
  from `buildPublishMessage` (see `src/verify.ts`, mirrored in `web/src/lib/pagesApi.ts`) signed
  by the address that is *currently* this lock's `lockManager`. Rejects if the signer doesn't
  match, or if `timestamp` is more than 5 minutes old (bounds replay — not a full nonce store,
  documented simplification for a prototype).
