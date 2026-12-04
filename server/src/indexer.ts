import { createPublicClient, http, type Address } from 'viem'
import { db } from './db.js'
import { rpcUrlFor } from './rpc.js'

// Replaces the frontend's old getLogs-from-block-0 mint-history scan: that re-read a lock's
// entire history on every page load, which doesn't scale once a lock has real transaction
// volume. This indexer instead keeps a per-lock "last scanned block" watermark (index_cursors)
// and only ever reads the delta since the last sync, chunked to stay under typical RPC
// eth_getLogs block-range limits.
//
// Known simplification (documented, not hidden, matching this repo's convention elsewhere): no
// reorg handling. A block is written once it's returned by the RPC node and never revisited —
// fine for a prototype on a local/low-volume chain, not safe against a deep reorg reverting an
// already-indexed block on a real network. A production version would re-scan the last ~a few
// blocks on every sync and reconcile, or track block hashes and detect divergence.

const MAX_BLOCK_RANGE_PER_CALL = 2000n // conservative — comfortably under common RPC provider caps
const MAX_CHUNKS_PER_SYNC = 50 // bounds one HTTP request's worth of catch-up to ~100k blocks

const KEY_PURCHASED_EVENT = {
  type: 'event',
  name: 'KeyPurchased',
  inputs: [
    { name: 'recipient', type: 'address', indexed: true },
    { name: 'tokenId', type: 'uint256', indexed: true },
    { name: 'pricePaid', type: 'uint256', indexed: false },
    { name: 'newExpiration', type: 'uint256', indexed: false },
  ],
} as const

const KEY_GRANTED_EVENT = {
  type: 'event',
  name: 'KeyGranted',
  inputs: [
    { name: 'recipient', type: 'address', indexed: true },
    { name: 'tokenId', type: 'uint256', indexed: true },
    { name: 'newExpiration', type: 'uint256', indexed: false },
  ],
} as const

const clients = new Map<number, ReturnType<typeof createPublicClient>>()
function clientFor(chainId: number) {
  let client = clients.get(chainId)
  if (!client) {
    client = createPublicClient({ transport: http(rpcUrlFor(chainId)) })
    clients.set(chainId, client)
  }
  return client
}

const getCursorStmt = db.prepare<[number, string], { last_block: number }>(
  'SELECT last_block FROM index_cursors WHERE chain_id = ? AND lock_address = ?',
)
const setCursorStmt = db.prepare<[number, string, number]>(`
  INSERT INTO index_cursors (chain_id, lock_address, last_block) VALUES (?, ?, ?)
  ON CONFLICT(chain_id, lock_address) DO UPDATE SET last_block = excluded.last_block
`)
const insertEventStmt = db.prepare<
  [number, string, string, number, number, number, string, string, string, number]
>(`
  INSERT INTO mint_events
    (chain_id, lock_address, tx_hash, log_index, block_number, block_timestamp, recipient, token_id, price_paid, granted)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(chain_id, lock_address, tx_hash, log_index) DO NOTHING
`)

// One transaction per RPC round-trip's worth of logs, not one per log — better-sqlite3 is
// synchronous, so wrapping each individual insert in its own transaction would mean a few
// hundred fsyncs for a busy lock's first sync instead of one.
const insertEventsInTx = db.transaction(
  (rows: [number, string, string, number, number, number, string, string, string, number][]) => {
    for (const row of rows) insertEventStmt.run(...row)
  },
)

// Serializes catch-up per (chainId, lockAddress): without this, two concurrent requests for the
// same never-before-seen lock would both scan the same block range and race the cursor update.
const inFlight = new Map<string, Promise<SyncResult>>()

export type SyncResult = { caughtUp: boolean; indexedToBlock: bigint }

export async function syncMintEvents(chainId: number, lockAddress: Address): Promise<SyncResult> {
  const addr = lockAddress.toLowerCase() as Address
  const key = `${chainId}:${addr}`

  let promise = inFlight.get(key)
  if (!promise) {
    promise = doSync(chainId, addr).finally(() => inFlight.delete(key))
    inFlight.set(key, promise)
  }
  return promise
}

async function doSync(chainId: number, addr: Address): Promise<SyncResult> {
  const client = clientFor(chainId)
  const latest = await client.getBlockNumber()
  const cursorRow = getCursorStmt.get(chainId, addr)
  let fromBlock = cursorRow ? BigInt(cursorRow.last_block) + 1n : 0n

  if (fromBlock > latest) {
    return { caughtUp: true, indexedToBlock: BigInt(cursorRow?.last_block ?? 0) }
  }

  let chunks = 0
  while (fromBlock <= latest && chunks < MAX_CHUNKS_PER_SYNC) {
    const toBlock = fromBlock + MAX_BLOCK_RANGE_PER_CALL - 1n > latest ? latest : fromBlock + MAX_BLOCK_RANGE_PER_CALL - 1n

    const [purchased, granted] = await Promise.all([
      client.getLogs({ address: addr, event: KEY_PURCHASED_EVENT, fromBlock, toBlock }),
      client.getLogs({ address: addr, event: KEY_GRANTED_EVENT, fromBlock, toBlock }),
    ])

    if (purchased.length || granted.length) {
      const blockNumbers = [...new Set([...purchased, ...granted].map((log) => log.blockNumber!))]
      const blocks = await Promise.all(blockNumbers.map((bn) => client.getBlock({ blockNumber: bn })))
      const timestampByBlock = new Map(blockNumbers.map((bn, i) => [bn, blocks[i].timestamp]))

      const rows: [number, string, string, number, number, number, string, string, string, number][] = []
      for (const log of purchased) {
        rows.push([
          chainId,
          addr,
          log.transactionHash!,
          log.logIndex!,
          Number(log.blockNumber!),
          Number(timestampByBlock.get(log.blockNumber!)!),
          (log.args.recipient as string).toLowerCase(),
          (log.args.tokenId as bigint).toString(),
          (log.args.pricePaid as bigint).toString(),
          0,
        ])
      }
      for (const log of granted) {
        rows.push([
          chainId,
          addr,
          log.transactionHash!,
          log.logIndex!,
          Number(log.blockNumber!),
          Number(timestampByBlock.get(log.blockNumber!)!),
          (log.args.recipient as string).toLowerCase(),
          (log.args.tokenId as bigint).toString(),
          '0',
          1,
        ])
      }
      insertEventsInTx(rows)
    }

    setCursorStmt.run(chainId, addr, Number(toBlock))
    fromBlock = toBlock + 1n
    chunks++
  }

  return { caughtUp: fromBlock > latest, indexedToBlock: fromBlock > 0n ? fromBlock - 1n : 0n }
}

export type MintEventRow = {
  tx_hash: string
  log_index: number
  block_number: number
  block_timestamp: number
  recipient: string
  token_id: string
  price_paid: string
  granted: number
}

const listEventsStmt = db.prepare<[number, string, number, number], MintEventRow>(`
  SELECT tx_hash, log_index, block_number, block_timestamp, recipient, token_id, price_paid, granted
  FROM mint_events
  WHERE chain_id = ? AND lock_address = ?
  ORDER BY block_number DESC, log_index DESC
  LIMIT ? OFFSET ?
`)

export function listMintEvents(chainId: number, lockAddress: Address, limit: number, offset: number): MintEventRow[] {
  return listEventsStmt.all(chainId, lockAddress.toLowerCase(), limit, offset)
}
