import { NETWORK_CATALOG, isDeployed } from '../lib/networks'
import { Dropdown } from './Dropdown'

export function ChainSelector({
  value,
  onChange,
}: {
  value: number
  onChange: (chainId: number) => void
}) {
  return (
    <div className="alana-field">
      <label htmlFor="chain">Network</label>
      <Dropdown
        id="chain"
        value={String(value)}
        onChange={(v) => onChange(Number(v))}
        options={NETWORK_CATALOG.map(({ chain, label }) => ({
          value: String(chain.id),
          label: isDeployed(chain.id) ? label : `${label} (not deployed yet)`,
          disabled: !isDeployed(chain.id),
        }))}
      />
    </div>
  )
}
