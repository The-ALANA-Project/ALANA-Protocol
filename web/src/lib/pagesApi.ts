import type { Address } from 'viem'

const SERVER_URL = import.meta.env.VITE_SERVER_URL ?? 'http://localhost:8787'

export type PublishedPage = {
  exists: true
  description: string
  imageUrl: string
  kind: 'membership' | 'product'
  updatedAt: number
}

/// Must stay byte-for-byte identical to server/src/verify.ts's buildPublishMessage — the server
/// recovers the signer from this exact string and checks it against the lock's on-chain manager.
export function buildPublishMessage(chainId: number, lockAddress: Address, timestamp: number): string {
  return [
    'Publish ALANA Protocol lock page',
    `Chain: ${chainId}`,
    `Lock: ${lockAddress.toLowerCase()}`,
    `Timestamp: ${timestamp}`,
  ].join('\n')
}

export function lockPageUrl(chainId: number, address: string): string {
  return `${window.location.origin}/lock/${chainId}/${address}`
}

export async function fetchPublishedPage(chainId: number, address: string): Promise<PublishedPage | null> {
  const res = await fetch(`${SERVER_URL}/api/pages/${chainId}/${address}`)
  if (res.status === 404) return null
  if (!res.ok) throw new Error('Failed to load published page')
  return res.json()
}

export type MintEvent = {
  transactionHash: string
  logIndex: number
  blockNumber: number
  timestamp: number
  recipient: Address
  tokenId: bigint
  pricePaid: bigint
  granted: boolean
}

/// Backed by the server's incremental event indexer (server/src/indexer.ts), not a live
/// getLogs-from-block-0 scan — see that file for why. tokenId/pricePaid arrive as decimal
/// strings over JSON (full uint256 values don't fit in a JS number) and get converted here.
export async function fetchMintHistory(chainId: number, address: string): Promise<MintEvent[]> {
  const res = await fetch(`${SERVER_URL}/api/mint-history/${chainId}/${address}`)
  if (!res.ok) throw new Error('Failed to load mint history')
  const data = await res.json()
  return (data.events as Array<Record<string, unknown>>).map((e) => ({
    transactionHash: e.transactionHash as string,
    logIndex: e.logIndex as number,
    blockNumber: e.blockNumber as number,
    timestamp: e.timestamp as number,
    recipient: e.recipient as Address,
    tokenId: BigInt(e.tokenId as string),
    pricePaid: BigInt(e.pricePaid as string),
    granted: e.granted as boolean,
  }))
}

export async function publishPage(
  chainId: number,
  address: string,
  body: { description: string; imageUrl: string; kind: 'membership' | 'product'; timestamp: number; signature: string },
): Promise<PublishedPage> {
  const res = await fetch(`${SERVER_URL}/api/pages/${chainId}/${address}`, {
    method: 'PUT',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  if (!res.ok) {
    const errorBody = await res.json().catch(() => ({}))
    throw new Error(errorBody.error ?? 'Failed to publish page')
  }
  return res.json()
}

/// Uploads an image to Pinata via the server (the API key never reaches the browser), gated by
/// the same lock-manager signature as publishing. Returns the resulting gateway URL.
export async function uploadLockImage(
  chainId: number,
  address: string,
  file: File,
  timestamp: number,
  signature: string,
): Promise<string> {
  const form = new FormData()
  form.append('file', file)
  form.append('timestamp', String(timestamp))
  form.append('signature', signature)

  const res = await fetch(`${SERVER_URL}/api/pages/${chainId}/${address}/image`, {
    method: 'POST',
    body: form,
  })
  if (!res.ok) {
    const errorBody = await res.json().catch(() => ({}))
    throw new Error(errorBody.error ?? 'Image upload failed')
  }
  const data = await res.json()
  return data.imageUrl
}
