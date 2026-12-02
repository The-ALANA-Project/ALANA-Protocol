import { useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { CloseIcon, MenuIcon } from './icons'
import { NavDrawer } from './NavDrawer'

export function Header() {
  const [menuOpen, setMenuOpen] = useState(false)
  const navigate = useNavigate()

  return (
    <>
      <header className="alana-header">
        <div className="alana-header-inner">
          <div className="alana-header-row">
            <button type="button" className="alana-logo-button" aria-label="Return to home" onClick={() => navigate('/')}>
              <img src="/alana-logo.svg" alt="ALANA Logo" />
            </button>
            <button
              type="button"
              className="alana-icon-button"
              aria-label={menuOpen ? 'Close menu' : 'Open menu'}
              onClick={() => setMenuOpen((o) => !o)}
            >
              {menuOpen ? <CloseIcon /> : <MenuIcon />}
            </button>
          </div>
        </div>
      </header>
      <NavDrawer isOpen={menuOpen} onClose={() => setMenuOpen(false)} />
    </>
  )
}
