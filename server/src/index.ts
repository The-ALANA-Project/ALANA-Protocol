import 'dotenv/config'
import express from 'express'
import cors from 'cors'
import multer from 'multer'
import { isAddress } from 'viem'
import { getPage, upsertPage } from './db.js'
import { verifyPublishRequest } from './verify.js'
import { pinataConfigured, uploadToPinata } from './pinata.js'
import { listMintEvents, syncMintEvents } from './indexer.js'

const MAX_DESCRIPTION_LENGTH = 2000
const MAX_IMAGE_URL_LENGTH = 2000
const MAX_UPLOAD_BYTES = 5 * 1024 * 1024 // 5MB

const upload = multer({ storage: multer.memoryStorage(), limits: { fileSize: MAX_UPLOAD_BYTES } })

const app = express()
app.use(cors())
app.use(express.json({ limit: '32kb' }))

function parseChainAndAddress(
  req: express.Request<{ chainId: string; address: string }>,
  res: express.Response,
): { chainId: number; address: `0x${string}` } | null {
  const chainId = Number(req.params.chainId)
  const address = req.params.address
  if (!Number.isInteger(chainId) || chainId <= 0) {
    res.status(400).json({ error: 'Invalid chainId' })
    return null
  }
  if (!isAddress(address)) {
    res.status(400).json({ error: 'Invalid address' })
    return null
  }
  return { chainId, address }
}

// Public, unauthenticated read — anyone can view a published lock page, same as anyone can
// already read the lock's price/supply/validity directly from the chain.
app.get('/api/pages/:chainId/:address', (req, res) => {
  const parsed = parseChainAndAddress(req, res)
  if (!parsed) return

  const row = getPage(parsed.chainId, parsed.address)
  if (!row) {
    res.status(404).json({ exists: false })
    return
  }

  res.json({
    exists: true,
    description: row.description,
    imageUrl: row.image_url,
    kind: row.kind === 'product' ? 'product' : 'membership',
    updatedAt: row.updated_at,
  })
})

// Write path requires proving control of the lock's *current* lockManager via a signed message —
// checked against the same chainId/address the handler writes to, not a different field.
app.put('/api/pages/:chainId/:address', async (req, res) => {
  const parsed = parseChainAndAddress(req, res)
  if (!parsed) return
  const { chainId, address } = parsed

  const { description, imageUrl, kind, timestamp, signature } = req.body ?? {}

  if (typeof description !== 'string' || description.length > MAX_DESCRIPTION_LENGTH) {
    res.status(400).json({ error: `description must be a string up to ${MAX_DESCRIPTION_LENGTH} characters` })
    return
  }
  if (typeof imageUrl !== 'string' || imageUrl.length > MAX_IMAGE_URL_LENGTH) {
    res.status(400).json({ error: `imageUrl must be a string up to ${MAX_IMAGE_URL_LENGTH} characters` })
    return
  }
  if (imageUrl && !/^https:\/\//.test(imageUrl)) {
    res.status(400).json({ error: 'imageUrl must be an https:// URL' })
    return
  }
  if (kind !== undefined && kind !== 'membership' && kind !== 'product') {
    res.status(400).json({ error: 'kind must be "membership" or "product"' })
    return
  }
  if (typeof timestamp !== 'number' || typeof signature !== 'string') {
    res.status(400).json({ error: 'timestamp (number) and signature (string) are required' })
    return
  }

  const verdict = await verifyPublishRequest({
    chainId,
    lockAddress: address,
    timestamp,
    signature: signature as `0x${string}`,
  })

  if (!verdict.ok) {
    res.status(403).json({ error: verdict.reason })
    return
  }

  const resolvedKind = kind ?? getPage(chainId, address)?.kind ?? 'membership'
  upsertPage(chainId, address, description, imageUrl, resolvedKind)
  res.json({ exists: true, description, imageUrl, kind: resolvedKind })
})

// Image upload — gated by the exact same lock-manager signature as publishing (reuses
// buildPublishMessage), so uploading still requires proving control of a real lock. Keeps this
// server's Pinata quota from being an open file-host for anyone who finds the URL.
app.post<{ chainId: string; address: string }>('/api/pages/:chainId/:address/image', upload.single('file'), async (req, res) => {
  const parsed = parseChainAndAddress(req, res)
  if (!parsed) return
  const { chainId, address } = parsed

  if (!pinataConfigured()) {
    res.status(501).json({ error: 'Image upload is not configured on this server — paste an existing image URL instead.' })
    return
  }
  if (!req.file) {
    res.status(400).json({ error: 'file is required' })
    return
  }
  if (!req.file.mimetype.startsWith('image/')) {
    res.status(400).json({ error: 'file must be an image' })
    return
  }

  const timestamp = Number(req.body?.timestamp)
  const signature = req.body?.signature

  if (!Number.isFinite(timestamp) || typeof signature !== 'string') {
    res.status(400).json({ error: 'timestamp (number) and signature (string) are required' })
    return
  }

  const verdict = await verifyPublishRequest({
    chainId,
    lockAddress: address,
    timestamp,
    signature: signature as `0x${string}`,
  })
  if (!verdict.ok) {
    res.status(403).json({ error: verdict.reason })
    return
  }

  try {
    const imageUrl = await uploadToPinata(req.file.buffer, req.file.originalname, req.file.mimetype)
    res.json({ imageUrl })
  } catch (err) {
    res.status(502).json({ error: err instanceof Error ? err.message : 'Upload failed' })
  }
})

// Public, unauthenticated read — same reasoning as GET /api/pages: anyone can already read this
// data straight from the chain, this is just a faster path to it. Syncs (incrementally, via the
// cursor in index_cursors) before reading, so the response always reflects at-least-recent chain
// state rather than serving a store that's never been touched for this lock.
app.get('/api/mint-history/:chainId/:address', async (req, res) => {
  const parsed = parseChainAndAddress(req, res)
  if (!parsed) return
  const { chainId, address } = parsed

  const limit = Math.min(Math.max(Number(req.query.limit ?? 50), 1), 200)
  const offset = Math.max(Number(req.query.offset ?? 0), 0)

  let sync: Awaited<ReturnType<typeof syncMintEvents>>
  try {
    sync = await syncMintEvents(chainId, address)
  } catch (err) {
    res.status(502).json({ error: err instanceof Error ? err.message : 'Failed to sync from chain' })
    return
  }

  const rows = listMintEvents(chainId, address, limit, offset)
  res.json({
    events: rows.map((row) => ({
      transactionHash: row.tx_hash,
      logIndex: row.log_index,
      blockNumber: row.block_number,
      timestamp: row.block_timestamp,
      recipient: row.recipient,
      tokenId: row.token_id,
      pricePaid: row.price_paid,
      granted: Boolean(row.granted),
    })),
    indexedToBlock: sync.indexedToBlock.toString(),
    // false means this one request hit MAX_CHUNKS_PER_SYNC before reaching the chain tip (a
    // very long-unsynced lock on a fast chain) — the client can just re-request to continue.
    caughtUp: sync.caughtUp,
  })
})

const port = Number(process.env.PORT ?? 8787)
app.listen(port, () => {
  console.log(`alana-membership page store listening on :${port}`)
})
