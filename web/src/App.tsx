import { Route, Routes } from 'react-router-dom'
import { Header } from './components/Header'
import { LandingPage } from './pages/LandingPage'
import { AboutPage } from './pages/AboutPage'
import { CreateMembershipPage } from './pages/CreateMembershipPage'
import { CreateProductPage } from './pages/CreateProductPage'
import { LockPage } from './pages/LockPage'

export default function App() {
  return (
    <div>
      <Header />
      <Routes>
        <Route path="/" element={<LandingPage />} />
        <Route path="/about" element={<AboutPage />} />
        <Route path="/create-membership" element={<CreateMembershipPage />} />
        <Route path="/create-product" element={<CreateProductPage />} />
        <Route path="/lock/:chainId/:address" element={<LockPage />} />
      </Routes>
    </div>
  )
}
