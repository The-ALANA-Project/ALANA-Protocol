import { Route, Routes } from 'react-router-dom'
import { Header } from './components/Header'
import { HomePage } from './pages/HomePage'
import { LockPage } from './pages/LockPage'

export default function App() {
  return (
    <div>
      <Header />
      <Routes>
        <Route path="/" element={<HomePage />} />
        <Route path="/lock/:chainId/:address" element={<LockPage />} />
      </Routes>
    </div>
  )
}
