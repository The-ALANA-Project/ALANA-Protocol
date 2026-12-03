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
