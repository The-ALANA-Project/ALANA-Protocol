import { Link, Route, Routes } from 'react-router-dom'
import { ConnectWallet } from './components/ConnectWallet'
import { HomePage } from './pages/HomePage'
import { LockPage } from './pages/LockPage'

export default function App() {
  return (
    <div>
      <header
        style={{
          display: 'flex',
          justifyContent: 'space-between',
          alignItems: 'center',
          padding: '20px 20px 0',
          maxWidth: 560,
          margin: '0 auto',
        }}
      >
        <Link to="/" style={{ textDecoration: 'none', color: 'inherit' }}>
          <h1 style={{ fontSize: '1.1rem' }}>ALANA Protocol</h1>
        </Link>
        <ConnectWallet />
      </header>
      <Routes>
        <Route path="/" element={<HomePage />} />
        <Route path="/lock/:chainId/:address" element={<LockPage />} />
      </Routes>
    </div>
  )
}
