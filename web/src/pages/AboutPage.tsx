const STEPS = [
  {
    title: 'A creator sets the terms',
    body: 'Price, supply cap, duration (or none, for a one-time purchase), and whether keys can be resold — chosen once, at creation. No platform can change it afterward.',
  },
  {
    title: 'A buyer mints a key',
    body: 'Paying in ETH or USDC mints an ERC-721 key directly to the buyer’s wallet. No checkout, no custodian, no account to lose access to.',
  },
  {
    title: 'The key is the proof',
    body: 'Any app — this one included — can check a wallet’s key on-chain to confirm access. No database, no login, no third party in the loop.',
  },
  {
    title: 'Creators stay in control',
    body: 'Withdraw funds, adjust price, grant keys, or add managers at any time. Ownership of the contract never passes through anyone else.',
  },
]

export function AboutPage() {
  return (
    <div className="alana-shell alana-shell-wide">
      <p className="alana-eyebrow">About</p>
      <h2 style={{ marginBottom: 16 }}>How ALANA Protocol works</h2>

      <div className="alana-about-intro">
        <p style={{ marginBottom: 20 }}>
          ALANA Protocol is a smart contract system that lets creators sell memberships and
          products as on-chain keys instead of database rows. A key lives in the buyer's own
          wallet, so proving access never depends on a platform staying online, or honest.
        </p>

        <p>
          It's inspired by Unlock Protocol's approach to on-chain membership — the idea that
          access should be a key you own, not a subscription a company can revoke. ALANA
          Protocol is an independent implementation built from scratch for The ALANA Project,
          not a fork.
        </p>
      </div>

      <div className="alana-about-grid">
        {STEPS.map((step, i) => (
          <div className="alana-about-card" key={step.title}>
            <span className="alana-about-badge">{i + 1}</span>
            <p style={{ fontWeight: 500, marginBottom: 6 }}>{step.title}</p>
            <p style={{ margin: 0, opacity: 0.8 }}>{step.body}</p>
          </div>
        ))}
      </div>

      <div className="alana-about-highlight">
        <p style={{ margin: 0 }}>
          "Membership" and "Product" are the same contract underneath — only the language
          changes to fit what's being sold. A membership expires on a schedule you set; a
          product, once bought, is unlimited by default since there's usually nothing to renew.
        </p>
      </div>
    </div>
  )
}
