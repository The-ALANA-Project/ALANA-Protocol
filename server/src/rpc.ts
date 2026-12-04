// Shared by verify.ts (checks isLockManager) and indexer.ts (scans event logs) — one place for
// the "no guessed RPC/addresses" rule used elsewhere in this repo.
export function rpcUrlFor(chainId: number): string {
  const fromEnv = process.env[`RPC_URL_${chainId}`]
  if (fromEnv) return fromEnv
  if (chainId === 31337) return 'http://127.0.0.1:8545' // anvil's default chain id
  throw new Error(`No RPC_URL_${chainId} configured`)
}
