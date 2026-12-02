import { createConfig, http } from 'wagmi'
import { injected } from 'wagmi/connectors'
import { arbitrum, base, foundry, mainnet, optimism, type Chain } from 'wagmi/chains'
import { supportedChainIds } from './lib/deployments'

const CHAIN_BY_ID: Record<number, Chain> = {
  [foundry.id]: foundry,
  [optimism.id]: optimism,
  [arbitrum.id]: arbitrum,
  [base.id]: base,
  [mainnet.id]: mainnet,
}

const activeChains = supportedChainIds
  .map((id) => CHAIN_BY_ID[id])
  .filter((c): c is Chain => Boolean(c))

export const chains = (activeChains.length > 0 ? activeChains : [foundry]) as [Chain, ...Chain[]]

export const wagmiConfig = createConfig({
  chains,
  connectors: [injected()],
  transports: Object.fromEntries(chains.map((c) => [c.id, http()])),
})

declare module 'wagmi' {
  interface Register {
    config: typeof wagmiConfig
  }
}
