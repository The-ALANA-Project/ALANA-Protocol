import alanaLockAbiJson from './alanaLockAbi.json'
import alanaLockProAbiJson from './alanaLockProAbi.json'
import alanaFactoryAbiJson from './alanaFactoryAbi.json'
import erc20AbiJson from './erc20Abi.json'

// Not `as const` — TS can't const-assert a module import, and wagmi's full literal-ABI type
// inference isn't essential here. Read results are cast explicitly at each call site instead.
export const ALANA_LOCK_ABI = alanaLockAbiJson
export const ALANA_LOCK_PRO_ABI = alanaLockProAbiJson
export const ALANA_FACTORY_ABI = alanaFactoryAbiJson
export const ERC20_ABI = erc20AbiJson

export const ETH_ADDRESS = '0x0000000000000000000000000000000000000000' as const

export const LIFETIME = (1n << 256n) - 1n

export function formatExpiration(timestamp: bigint): string {
  if (timestamp === LIFETIME) return 'No expiration (lifetime membership)'
  if (timestamp === 0n) return 'No key yet'
  return new Date(Number(timestamp) * 1000).toLocaleString()
}

export const DURATION_UNITS = {
  minutes: 60,
  hours: 60 * 60,
  days: 60 * 60 * 24,
} as const

export type DurationUnit = keyof typeof DURATION_UNITS
