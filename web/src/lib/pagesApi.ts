import type { Address } from 'viem'

const SERVER_URL = import.meta.env.VITE_SERVER_URL ?? 'http://localhost:8787'

export type PublishedPage = {
  exists: true
  description: string
  imageUrl: string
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

export async function fetchPublishedPage(chainId: number, address: string): Promise<PublishedPage | null> {
  const res = await fetch(`${SERVER_URL}/api/pages/${chainId}/${address}`)
  if (res.status === 404) return null
  if (!res.ok) throw new Error('Failed to load published page')
  return res.json()
}

export async function publishPage(
  chainId: number,
  address: string,
  body: { description: string; imageUrl: string; timestamp: number; signature: string },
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
