export type Deployment = {
  chainId: number
  factory: `0x${string}`
  liteTemplate: `0x${string}`
  proTemplate: `0x${string}`
  usdc: `0x${string}` // all-zero address if no USDC token is registered on this chain yet
  owner: `0x${string}`
}

// Picks up every deployments/<chainId>.json written by script/Deploy.s.sol, one level above
// this package. No secrets here — just addresses, which are public on-chain anyway.
const modules = import.meta.glob('../../../deployments/*.json', { eager: true }) as Record<
  string,
  Deployment
>

export const deployments: Record<number, Deployment> = Object.fromEntries(
  Object.values(modules).map((d) => [d.chainId, d]),
)

export function getDeployment(chainId: number): Deployment | undefined {
  return deployments[chainId]
}

export const supportedChainIds = Object.keys(deployments).map(Number)
