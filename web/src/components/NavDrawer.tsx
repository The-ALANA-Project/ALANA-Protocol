import { Link, useLocation } from 'react-router-dom'
import { useAccount, useConnect, useDisconnect } from 'wagmi'
import { SOCIAL_LINKS, WalletIcon } from './icons'

function shortAddress(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`
}

export function NavDrawer({ isOpen, onClose }: { isOpen: boolean; onClose: () => void }) {
  const location = useLocation()
  const { address, isConnected } = useAccount()
  const { connectors, connect, isPending } = useConnect()
  const { disconnect } = useDisconnect()

  const navItems: ({ label: string; to: string } | { label: string; href: string })[] = [
    { label: 'Home', to: '/' },
    { label: 'About', to: '/about' },
    { label: 'Create Membership', to: '/create-membership' },
    { label: 'Create Product', to: '/create-product' },
  ]

  return (
    <>
      <div className={`alana-drawer-overlay ${isOpen ? 'open' : ''}`} onClick={onClose} aria-hidden="true" />
      <div className={`alana-drawer ${isOpen ? 'open' : ''}`} role="dialog" aria-modal="true" aria-label="Navigation menu">
        <nav className="alana-drawer-nav" aria-label="Site navigation">
          {navItems.map((item) =>
            'to' in item ? (
              <Link
                key={item.label}
                to={item.to}
                className={`alana-drawer-nav-item ${location.pathname === item.to ? 'active' : ''}`}
                onClick={onClose}
              >
                {item.label}
              </Link>
            ) : (
              <a
                key={item.label}
                href={item.href}
                target="_blank"
                rel="noopener noreferrer"
                className="alana-drawer-nav-item"
              >
                {item.label}
              </a>
            ),
          )}
        </nav>

        <div className="alana-drawer-divider" />
        <div className="alana-drawer-section">
          {isConnected && address ? (
            <button type="button" className="alana-wallet-box" onClick={() => disconnect()}>
              <span className="alana-eyebrow" style={{ opacity: 1 }}>
                {shortAddress(address)}
              </span>
              <span style={{ marginLeft: 'auto', fontSize: '0.8rem', opacity: 0.6 }}>Disconnect</span>
            </button>
          ) : (
            <button
              type="button"
              className="alana-button"
              style={{ display: 'flex', alignItems: 'center', justifyContent: 'center', gap: 8 }}
              disabled={!connectors[0] || isPending}
              onClick={() => connectors[0] && connect({ connector: connectors[0] })}
            >
              <WalletIcon />
              {isPending ? 'Connecting…' : 'Connect Wallet'}
            </button>
          )}
        </div>

        <div className="alana-drawer-divider" style={{ marginTop: 'auto' }} />
        <div className="alana-drawer-socials">
          {SOCIAL_LINKS.map((social) => (
            <a key={social.label} href={social.href} target="_blank" rel="noopener noreferrer" aria-label={social.label}>
              <svg width="20" height="20" viewBox={social.viewBox} fill="currentColor" aria-hidden="true">
                <path d={social.path} />
              </svg>
            </a>
          ))}
        </div>
      </div>
    </>
  )
}
