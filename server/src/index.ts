import express from 'express'
import cors from 'cors'
import { isAddress } from 'viem'
import { getPage, upsertPage } from './db.js'
import { verifyPublishRequest } from './verify.js'

const MAX_DESCRIPTION_LENGTH = 2000
const MAX_IMAGE_URL_LENGTH = 2000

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
    updatedAt: row.updated_at,
  })
})

// Write path requires proving control of the lock's *current* lockManager via a signed message —
// checked against the same chainId/address the handler writes to, not a different field.
app.put('/api/pages/:chainId/:address', async (req, res) => {
  const parsed = parseChainAndAddress(req, res)
  if (!parsed) return
  const { chainId, address } = parsed

  const { description, imageUrl, timestamp, signature } = req.body ?? {}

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

  upsertPage(chainId, address, description, imageUrl)
  res.json({ exists: true, description, imageUrl })
})

const port = Number(process.env.PORT ?? 8787)
app.listen(port, () => {
  console.log(`alana-membership page store listening on :${port}`)
})
