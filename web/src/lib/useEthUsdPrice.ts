import { useEffect, useState } from 'react'

const REFRESH_MS = 2 * 60 * 1000

/// Public, keyless CoinGecko endpoint — informational display only, never used to compute what a
/// buyer actually pays on-chain. Refreshes every 2 minutes per the brief; keeps the last known
/// price on a failed fetch rather than clearing it.
export function useEthUsdPrice(): number | null {
  const [price, setPrice] = useState<number | null>(null)

  useEffect(() => {
    let cancelled = false

    async function fetchPrice() {
      try {
        const res = await fetch('https://api.coingecko.com/api/v3/simple/price?ids=ethereum&vs_currencies=usd')
        const data = await res.json()
        const value = data?.ethereum?.usd
        if (!cancelled && typeof value === 'number') setPrice(value)
      } catch {
        // keep the last known price on a transient network failure
      }
    }

    fetchPrice()
    const id = setInterval(fetchPrice, REFRESH_MS)
    return () => {
      cancelled = true
      clearInterval(id)
    }
  }, [])

  return price
}
