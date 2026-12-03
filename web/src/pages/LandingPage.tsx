import { Hero } from '../components/Hero'
import { Footer } from '../components/Footer'

const HERO_IMAGE = 'https://pink-quick-lizard-297.mypinata.cloud/ipfs/bafybeia4lnsybromdpddd6leakhpcltcsvcgvhh5zvtl67sqvl2itpf2iy'

export function LandingPage() {
  return (
    <div className="alana-landing">
      <Hero
        imageUrl={HERO_IMAGE}
        heading="Onchain Memberships & Products"
        subtext="ALANA Protocol lets creators mint their own memberships and product passes directly at the blockchain level."
        buttonLabel="Learn More"
        buttonTo="/about"
      />
      <Footer />
    </div>
  )
}
