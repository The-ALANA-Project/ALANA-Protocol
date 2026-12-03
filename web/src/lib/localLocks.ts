// This prototype has no backend, so the display-only metadata a creator enters when making a
// lock (description, cover image) lives in this browser's localStorage, keyed by chain + address.
// On-chain reads (price, duration, supply, name/symbol) are always the source of truth for
// anything that matters economically — this is purely cosmetic and local to the browser that
// created the lock.

export type LocalLockMeta = {
  chainId: number
  address: `0x${string}`
  description: string
  imageDataUrl: string | null
  createdAt: number
  kind: 'membership' | 'product'
}

const STORAGE_KEY = 'alana-local-locks'

function readAll(): LocalLockMeta[] {
  try {
    const raw = localStorage.getItem(STORAGE_KEY)
    return raw ? (JSON.parse(raw) as LocalLockMeta[]) : []
  } catch {
    return []
  }
}

function writeAll(locks: LocalLockMeta[]) {
  localStorage.setItem(STORAGE_KEY, JSON.stringify(locks))
}

export function saveLocalLockMeta(meta: LocalLockMeta) {
  const all = readAll().filter(
    (l) => !(l.chainId === meta.chainId && l.address.toLowerCase() === meta.address.toLowerCase()),
  )
  all.unshift(meta)
  writeAll(all)
}

export function getLocalLockMeta(chainId: number, address: string): LocalLockMeta | undefined {
  return readAll().find(
    (l) => l.chainId === chainId && l.address.toLowerCase() === address.toLowerCase(),
  )
}

export function listLocalLocks(chainId: number): LocalLockMeta[] {
  return readAll()
    .filter((l) => l.chainId === chainId)
    .sort((a, b) => b.createdAt - a.createdAt)
}
