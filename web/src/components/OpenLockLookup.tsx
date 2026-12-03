import { useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { isAddress } from 'viem'
import { useChainId } from 'wagmi'
import { ChainSelector } from './ChainSelector'

export function OpenLockLookup() {
  const chainId = useChainId()
  const [targetChainId, setTargetChainId] = useState(chainId)
  const [address, setAddress] = useState('')
  const [error, setError] = useState('')
  const navigate = useNavigate()

  function handleOpen(e: FormEvent) {
    e.preventDefault()
    if (!isAddress(address)) {
      setError('Enter a valid lock contract address.')
      return
    }
    setError('')
    navigate(`/lock/${targetChainId}/${address}`)
  }

  return (
    <div className="alana-card" style={{ marginBottom: 32 }}>
      <p className="alana-section-label">Manage an existing lock</p>
      <p style={{ fontSize: '0.85rem', opacity: 0.7, marginBottom: 14 }}>
        A lock's page lives entirely on-chain — open it from any browser or device with its
        network and contract address, not just the one it was created in.
      </p>
      <form onSubmit={handleOpen} style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }}>
        <div style={{ flex: '0 0 200px' }}>
          <ChainSelector value={targetChainId} onChange={setTargetChainId} />
        </div>
        <div className="alana-field" style={{ flex: 1, minWidth: 240 }}>
          <label htmlFor="lookup-address">Lock contract address</label>
          <input
            id="lookup-address"
            type="text"
            placeholder="0x…"
            value={address}
            onChange={(e) => setAddress(e.target.value)}
          />
        </div>
        <button type="submit" className="alana-button alana-button-secondary" style={{ width: 'auto', marginBottom: 18 }}>
          Open
        </button>
      </form>
      {error && <div className="alana-status alana-status-error">{error}</div>}
    </div>
  )
}
