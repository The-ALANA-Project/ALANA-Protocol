import { createPublicClient, http, verifyMessage, type Address } from 'viem'
import { foundry } from 'viem/chains'

const MAX_MESSAGE_AGE_MS = 5 * 60 * 1000 // 5 minutes — bounds signature replay, not a real nonce store

const LOCK_MANAGER_ABI = [
  {
    type: 'function',
    name: 'lockManager',
    stateMutability: 'view',
    inputs: [],
    outputs: [{ name: '', type: 'address' }],
  },
] as const

function rpcUrlFor(chainId: number): string {
  const fromEnv = process.env[`RPC_URL_${chainId}`]
  if (fromEnv) return fromEnv
  if (chainId === foundry.id) return 'http://127.0.0.1:8545'
  throw new Error(`No RPC_URL_${chainId} configured`)
}

/// The exact string a lock manager must sign to publish a page. Binds chain, lock address, and a
/// timestamp (bounds replay) into the signed payload — the same values the handler checks against,
/// not a path param checked one way and a body field trusted another (the handler-asymmetry bug
/// class called out in SECURITY-FINDINGS.md).
export function buildPublishMessage(chainId: number, lockAddress: Address, timestamp: number): string {
  return [
    'Publish ALANA Protocol lock page',
    `Chain: ${chainId}`,
    `Lock: ${lockAddress.toLowerCase()}`,
    `Timestamp: ${timestamp}`,
  ].join('\n')
}

export async function verifyPublishRequest({
  chainId,
  lockAddress,
  timestamp,
  signature,
}: {
  chainId: number
  lockAddress: Address
  timestamp: number
  signature: `0x${string}`
}): Promise<{ ok: true } | { ok: false; reason: string }> {
  if (!Number.isFinite(timestamp) || Math.abs(Date.now() - timestamp) > MAX_MESSAGE_AGE_MS) {
    return { ok: false, reason: 'Signature timestamp is missing or too old — try again.' }
  }

  const message = buildPublishMessage(chainId, lockAddress, timestamp)

  let client
  try {
    client = createPublicClient({ transport: http(rpcUrlFor(chainId)) })
  } catch (err) {
    return { ok: false, reason: err instanceof Error ? err.message : 'No RPC configured for this chain' }
  }

  let lockManager: Address
  try {
    lockManager = await client.readContract({
      address: lockAddress,
      abi: LOCK_MANAGER_ABI,
      functionName: 'lockManager',
    })
  } catch {
    return { ok: false, reason: 'Could not read lockManager() from the chain for this address' }
  }

  const isValid = await verifyMessage({ address: lockManager, message, signature }).catch(() => false)
  if (!isValid) {
    return { ok: false, reason: 'Signature does not match this lock\'s current lock manager' }
  }

  return { ok: true }
}
