import { Link } from 'react-router-dom'
import type { LocalLockMeta } from '../lib/localLocks'

export function RecentLocksList({ chainId, locks }: { chainId: number; locks: LocalLockMeta[] }) {
  if (locks.length === 0) return null

  return (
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
  )
}
