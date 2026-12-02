import { useAccount, useConnect, useDisconnect } from 'wagmi'

function short(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`
}

export function ConnectWallet() {
  const { address, isConnected } = useAccount()
  const { connectors, connect, isPending } = useConnect()
  const { disconnect } = useDisconnect()

  if (isConnected && address) {
    return (
      <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
        <span className="alana-eyebrow">{short(address)}</span>
        <button className="alana-button alana-button-secondary" style={{ width: 'auto', padding: '6px 12px' }} onClick={() => disconnect()}>
          Disconnect
        </button>
      </div>
    )
  }

  const connector = connectors[0]

  return (
    <button
      className="alana-button"
      style={{ width: 'auto', padding: '8px 16px' }}
      disabled={!connector || isPending}
      onClick={() => connector && connect({ connector })}
    >
      {isPending ? 'Connecting…' : 'Connect wallet'}
    </button>
  )
}
