import { arbitrum, base, foundry, mainnet, optimism, type Chain } from 'wagmi/chains'
import { supportedChainIds } from './deployments'

// Priority order from the handoff brief: OP Mainnet, Arbitrum, Base, Ethereum. `foundry` (local
// Anvil, chain 31337) is listed first purely because it's what this prototype is deployed to
// today — it is not part of the real rollout order.
export const NETWORK_CATALOG: { chain: Chain; label: string }[] = [
  { chain: foundry, label: 'Local (Anvil)' },
  { chain: optimism, label: 'OP Mainnet' },
  { chain: arbitrum, label: 'Arbitrum' },
  { chain: base, label: 'Base' },
  { chain: mainnet, label: 'Ethereum' },
]

export function isDeployed(chainId: number): boolean {
  return supportedChainIds.includes(chainId)
}
