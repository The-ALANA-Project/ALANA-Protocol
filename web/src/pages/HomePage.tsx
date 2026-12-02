import { useState } from 'react'
import { Link } from 'react-router-dom'
import { useChainId } from 'wagmi'
import { CreateLockForm } from '../components/CreateLockForm'
import { listLocalLocks } from '../lib/localLocks'

export function HomePage() {
  const chainId = useChainId()
  const locks = listLocalLocks(chainId)
  const [name, setName] = useState('')

  return (
    <div className="alana-shell alana-shell-wide">
      <p className="alana-eyebrow">Membership Contract Form</p>
      <h2 style={{ marginBottom: 24 }}>{name || 'My Membership'}</h2>

      {locks.length > 0 && (
        <div style={{ marginBottom: 32 }}>
          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Created in this browser
          </p>
          {locks.map((lock) => (
            <Link key={lock.address} className="alana-list-item" to={`/lock/${chainId}/${lock.address}`}>
              {lock.description || lock.address}
            </Link>
          ))}
        </div>
      )}

      <CreateLockForm name={name} onNameChange={setName} />

      <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 24 }}>
        Cover images and descriptions are stored only in this browser (no backend). On-chain
        data — price, duration, supply, membership validity — is always read live from the
        contract.
      </p>
    </div>
  )
}
