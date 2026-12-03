import { useState } from 'react'
import { useChainId } from 'wagmi'
import { CreateLockForm } from '../components/CreateLockForm'
import { OpenLockLookup } from '../components/OpenLockLookup'
import { RecentLocksList } from '../components/RecentLocksList'
import { listLocalLocks } from '../lib/localLocks'

export function CreateMembershipPage() {
  const chainId = useChainId()
  const locks = listLocalLocks(chainId)
  const [name, setName] = useState('')

  return (
    <div className="alana-shell alana-shell-wide">
      <p className="alana-eyebrow">Membership Contract Form</p>
      <h2 style={{ marginBottom: 24 }}>{name || 'My Membership'}</h2>

      <OpenLockLookup />
      <RecentLocksList chainId={chainId} locks={locks} />

      <CreateLockForm name={name} onNameChange={setName} kind="membership" />

      <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 24 }}>
        Cover images and descriptions are stored only in this browser (no backend). On-chain
        data — price, duration, supply, membership validity — is always read live from the
        contract.
      </p>
    </div>
  )
}
