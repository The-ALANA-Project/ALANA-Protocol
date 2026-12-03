import { useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { parseEther, parseUnits, decodeEventLog, isAddress, zeroAddress, type Address } from 'viem'
import { useAccount, useChainId, usePublicClient, useSwitchChain, useWriteContract } from 'wagmi'
import { getDeployment, supportedChainIds } from '../lib/deployments'
import { NETWORK_CATALOG } from '../lib/networks'
import { ALANA_FACTORY_ABI } from '../lib/contracts'
import { useEthUsdPrice } from '../lib/useEthUsdPrice'
import { saveLocalLockMeta } from '../lib/localLocks'
import { ChainSelector } from './ChainSelector'
import { Dropdown } from './Dropdown'

const MAX_IMAGE_BYTES = 2 * 1024 * 1024 // 2MB, local-only storage guard
const DEFAULT_CHAIN_ID = supportedChainIds[0] ?? NETWORK_CATALOG[0].chain.id
const USDC_DECIMALS = 6 // true everywhere USDC is actually deployed

type Currency = 'ETH' | 'USDC'

type Status =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature' }
  | { kind: 'pending'; hash: `0x${string}` }
  | { kind: 'error'; message: string }

type FormKind = 'membership' | 'product'

const COPY: Record<
  FormKind,
  {
    nameLabel: string
    namePlaceholder: string
    descriptionLabel: string
    maxKeysLabel: string
    submitIdle: string
    submitPending: string
  }
> = {
  membership: {
    nameLabel: 'Membership name',
    namePlaceholder: 'ALANA Membership Pass',
    descriptionLabel: 'Description (shown on the buy page, stored in this browser only)',
    maxKeysLabel: 'Max members (supply cap)',
    submitIdle: 'Create Membership',
    submitPending: 'Creating…',
  },
  product: {
    nameLabel: 'Product name',
    namePlaceholder: 'ALANA Product Pass',
    descriptionLabel: 'Description (shown on the product page, stored in this browser only)',
    maxKeysLabel: 'Max units (supply cap)',
    submitIdle: 'Create Product',
    submitPending: 'Creating…',
  },
}

export function CreateLockForm({
  name,
  onNameChange,
  kind = 'membership',
}: {
  name: string
  onNameChange: (name: string) => void
  kind?: FormKind
}) {
  const copy = COPY[kind]
  const connectedChainId = useChainId()
  const { address: account, isConnected } = useAccount()
  const { switchChain } = useSwitchChain()
  const [targetChainId, setTargetChainId] = useState<number>(DEFAULT_CHAIN_ID)
  const publicClient = usePublicClient({ chainId: targetChainId })
  const { writeContractAsync } = useWriteContract()
  const navigate = useNavigate()
  const ethUsdPrice = useEthUsdPrice()

  const deployment = getDeployment(targetChainId)
  const wrongNetwork = isConnected && connectedChainId !== targetChainId
  const usdcAvailable = Boolean(deployment && deployment.usdc !== zeroAddress)

  const [symbol, setSymbol] = useState('')
  const [description, setDescription] = useState('')
  const [uploadedDataUrl, setUploadedDataUrl] = useState<string | null>(null)
  const [pastedImageUrl, setPastedImageUrl] = useState('')
  const [fileInputKey, setFileInputKey] = useState(0)
  const [currency, setCurrency] = useState<Currency>('ETH')
  const [price, setPrice] = useState('0')
  const [isLifetime, setIsLifetime] = useState(kind === 'product')
  const [durationValue, setDurationValue] = useState('30')
  const [durationUnit, setDurationUnit] = useState<'minutes' | 'hours' | 'days'>('days')
  const [maxKeys, setMaxKeys] = useState('100')
  const [transferable, setTransferable] = useState(false)
  const [advancedMode, setAdvancedMode] = useState(false)
  const [maxKeysPerAddress, setMaxKeysPerAddress] = useState('1')
  const [managers, setManagers] = useState<string[]>([''])
  const [status, setStatus] = useState<Status>({ kind: 'idle' })

  const priceAsUsd = currency === 'ETH' && ethUsdPrice ? Number(price || '0') * ethUsdPrice : null
  const imagePreview = uploadedDataUrl || pastedImageUrl || null

  function updateManager(index: number, value: string) {
    setManagers((prev) => prev.map((m, i) => (i === index ? value : m)))
  }
  function addManagerField() {
    setManagers((prev) => [...prev, ''])
  }
  function removeManagerField(index: number) {
    setManagers((prev) => prev.filter((_, i) => i !== index))
  }

  function handleImageChange(file: File | null) {
    if (!file) {
      setUploadedDataUrl(null)
      return
    }
    if (file.size > MAX_IMAGE_BYTES) {
      setStatus({ kind: 'error', message: 'Image too large for local storage — please use one under 2MB.' })
      return
    }
    setPastedImageUrl('')
    const reader = new FileReader()
    reader.onload = () => setUploadedDataUrl(reader.result as string)
    reader.readAsDataURL(file)
  }

  function handlePastedUrlChange(value: string) {
    setPastedImageUrl(value)
    if (value) {
      setUploadedDataUrl(null)
      setFileInputKey((k) => k + 1) // remounts the file input so its displayed filename clears too
    }
  }

  async function handleSubmit(e: FormEvent) {
    e.preventDefault()
    if (!deployment) {
      setStatus({ kind: 'error', message: 'No AlanaFactory deployment found for this network.' })
      return
    }
    if (wrongNetwork) {
      setStatus({ kind: 'error', message: `Switch your wallet to chain ${targetChainId} before creating a membership.` })
      return
    }

    const effectiveManagers = managers.map((m, i) => (i === 0 ? m || account || '' : m)).filter(Boolean)
    if (effectiveManagers.length === 0 || effectiveManagers.some((m) => !isAddress(m))) {
      setStatus({ kind: 'error', message: 'Every lock manager address must be valid — connect a wallet or enter one.' })
      return
    }

    const maxKeysNum = Number(maxKeys)
    if (!Number.isInteger(maxKeysNum) || maxKeysNum < 1) {
      setStatus({ kind: 'error', message: 'Max keys must be a whole number of at least 1.' })
      return
    }

    const maxKeysPerAddressNum = Number(maxKeysPerAddress)
    if (advancedMode && (!Number.isInteger(maxKeysPerAddressNum) || maxKeysPerAddressNum < 1)) {
      setStatus({ kind: 'error', message: 'Keys per wallet must be a whole number of at least 1.' })
      return
    }

    let keyPrice: bigint
    try {
      keyPrice = currency === 'ETH' ? parseEther(price || '0') : parseUnits(price || '0', USDC_DECIMALS)
    } catch {
      setStatus({ kind: 'error', message: `Price must be a valid ${currency} amount, e.g. ${currency === 'ETH' ? '0.01' : '10'}` })
      return
    }

    const expirationDuration = isLifetime
      ? 0n
      : BigInt(Number(durationValue)) *
        BigInt({ minutes: 60, hours: 3600, days: 86400 }[durationUnit])

    try {
      setStatus({ kind: 'awaiting-signature' })
      const paymentToken = currency === 'USDC' ? deployment.usdc : zeroAddress
      const hash = await writeContractAsync(
        advancedMode
          ? {
              address: deployment.factory,
              abi: ALANA_FACTORY_ABI,
              functionName: 'createProLock',
              args: [
                {
                  name,
                  symbol,
                  keyPrice,
                  expirationDuration,
                  maxKeys: BigInt(maxKeysNum),
                  maxKeysPerAddress: BigInt(maxKeysPerAddressNum),
                  baseTokenURI: '', // this prototype keeps cover image/description local, not on-chain
                  managers: effectiveManagers as Address[],
                  transferable,
                  paymentToken,
                  // Products default to shrinking the edition permanently when a key is burned
                  // (scarcity); memberships default to reopening the seat for someone else.
                  burnReducesSupply: kind === 'product',
                },
              ],
              chainId: targetChainId,
            }
          : {
              address: deployment.factory,
              abi: ALANA_FACTORY_ABI,
              functionName: 'createLiteLock',
              args: [
                {
                  name,
                  symbol,
                  keyPrice,
                  expirationDuration,
                  maxKeys: BigInt(maxKeysNum),
                  baseTokenURI: '', // this prototype keeps cover image/description local, not on-chain
                  managers: effectiveManagers as Address[],
                  transferable,
                  paymentToken,
                  // Products default to shrinking the edition permanently when a key is burned
                  // (scarcity); memberships default to reopening the seat for someone else.
                  burnReducesSupply: kind === 'product',
                },
              ],
              chainId: targetChainId,
            },
      )
      setStatus({ kind: 'pending', hash })

      const receipt = await publicClient!.waitForTransactionReceipt({ hash })
      const createdLog = receipt.logs
        .filter((log) => log.address.toLowerCase() === deployment.factory.toLowerCase())
        .map((log) => {
          try {
            return decodeEventLog({ abi: ALANA_FACTORY_ABI, data: log.data, topics: log.topics })
          } catch {
            return null
          }
        })
        .find((event) => event?.eventName === 'LockCreated')

      if (!createdLog || createdLog.eventName !== 'LockCreated') {
        throw new Error('Could not find LockCreated event in transaction receipt.')
      }

      const lockAddress = (createdLog.args as unknown as { lock: Address }).lock

      saveLocalLockMeta({
        chainId: targetChainId,
        address: lockAddress,
        description,
        imageDataUrl: imagePreview,
        createdAt: Date.now(),
        kind,
      })

      navigate(`/lock/${targetChainId}/${lockAddress}`)
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Transaction failed.' })
    }
  }

  return (
    <form className="alana-card" onSubmit={handleSubmit}>
      <div className="alana-form-grid" style={{ marginBottom: 24 }}>
        <div className="alana-form-col">
          <label className="alana-section-label">Cover image</label>
          {imagePreview ? (
            <img className="alana-lock-image" src={imagePreview} alt="" style={{ marginBottom: 14 }} />
          ) : (
            <div className="alana-lock-image alana-lock-image-placeholder" style={{ marginBottom: 14 }}>
              No image yet
            </div>
          )}
          <div className="alana-field">
            <label htmlFor="image">Upload (stored in this browser only — not on-chain)</label>
            <input
              key={fileInputKey}
              id="image"
              type="file"
              accept="image/*"
              onChange={(e) => handleImageChange(e.target.files?.[0] ?? null)}
            />
          </div>
          <div className="alana-field">
            <label htmlFor="imageUrl">Or paste an existing image link</label>
            <input
              id="imageUrl"
              type="text"
              placeholder="https://…"
              value={pastedImageUrl}
              onChange={(e) => handlePastedUrlChange(e.target.value)}
            />
          </div>
        </div>

        <div className="alana-form-col">
          <ChainSelector value={targetChainId} onChange={setTargetChainId} />

          <div className="alana-field">
            <label htmlFor="name">{copy.nameLabel}</label>
            <input id="name" type="text" required value={name} onChange={(e) => onNameChange(e.target.value)} placeholder={copy.namePlaceholder} />
          </div>

          <div className="alana-field">
            <label htmlFor="symbol">Symbol</label>
            <input id="symbol" type="text" required value={symbol} onChange={(e) => setSymbol(e.target.value.toUpperCase())} placeholder="ALANA" />
          </div>

          <div className="alana-field" style={{ flex: 1, display: 'flex', flexDirection: 'column' }}>
            <label htmlFor="description">{copy.descriptionLabel}</label>
            <textarea
              id="description"
              style={{ flex: 1, resize: 'vertical', minHeight: 0 }}
              value={description}
              onChange={(e) => setDescription(e.target.value)}
            />
          </div>
        </div>
      </div>

      <div className="alana-form-block">
        <div className="alana-field">
          <label htmlFor="price">Price</label>
          <div style={{ display: 'flex', gap: 8 }}>
            <input
              id="price"
              type="number"
              min="0"
              step="any"
              style={{ flex: 1 }}
              value={price}
              onChange={(e) => setPrice(e.target.value)}
            />
            <Dropdown
              value={currency}
              onChange={(v) => setCurrency(v as Currency)}
              style={{ flex: '0 0 130px' }}
              options={[
                { value: 'ETH', label: 'ETH' },
                { value: 'USDC', label: usdcAvailable ? 'USDC' : 'USDC (not set up)', disabled: !usdcAvailable },
              ]}
            />
          </div>
          {currency === 'ETH' && (
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              {ethUsdPrice
                ? `~$${priceAsUsd?.toFixed(2)} at the current rate ($${ethUsdPrice.toLocaleString()}/ETH, updates every 2 min)`
                : 'Loading live ETH price…'}
              {' — buyers always pay the fixed ETH amount above, not a live-converted price.'}
            </p>
          )}
          {currency === 'USDC' && (
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Stable — buyers pay exactly this USDC amount regardless of ETH's price.
            </p>
          )}
        </div>

        <div className="alana-field">
          <label htmlFor="maxKeys">{copy.maxKeysLabel}</label>
          <input id="maxKeys" type="number" min="1" step="1" value={maxKeys} onChange={(e) => setMaxKeys(e.target.value)} />
          {kind === 'product' && (
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Products don't expire — once purchased, access is permanent.
            </p>
          )}
        </div>

        {kind === 'membership' && (
          <div className="alana-checkbox-row">
            <input id="lifetime" type="checkbox" checked={isLifetime} onChange={(e) => setIsLifetime(e.target.checked)} />
            <label htmlFor="lifetime">Lifetime membership (never expires)</label>
          </div>
        )}

        {kind === 'membership' && !isLifetime && (
          <div className="alana-field">
            <label htmlFor="duration">Membership duration</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="duration"
                type="number"
                min="1"
                style={{ flex: 1 }}
                value={durationValue}
                onChange={(e) => setDurationValue(e.target.value)}
              />
              <Dropdown
                value={durationUnit}
                onChange={(v) => setDurationUnit(v as typeof durationUnit)}
                style={{ flex: '0 0 130px' }}
                options={[
                  { value: 'minutes', label: 'minutes' },
                  { value: 'hours', label: 'hours' },
                  { value: 'days', label: 'days' },
                ]}
              />
            </div>
          </div>
        )}

        <div className="alana-checkbox-row">
          <input id="transferable" type="checkbox" checked={transferable} onChange={(e) => setTransferable(e.target.checked)} />
          <label htmlFor="transferable">Keys are transferable (unchecked = soulbound)</label>
        </div>

        <div className="alana-checkbox-row">
          <input id="advancedMode" type="checkbox" checked={advancedMode} onChange={(e) => setAdvancedMode(e.target.checked)} />
          <label htmlFor="advancedMode">Advanced: allow a single wallet to hold more than one key</label>
        </div>

        {advancedMode && (
          <div className="alana-field">
            <label htmlFor="maxKeysPerAddress">Keys per wallet</label>
            <input
              id="maxKeysPerAddress"
              type="number"
              min="1"
              step="1"
              value={maxKeysPerAddress}
              onChange={(e) => setMaxKeysPerAddress(e.target.value)}
            />
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              How many keys one wallet may hold on this lock. You can raise or lower this later —
              lowering it never takes away keys a wallet already has.
            </p>
          </div>
        )}

        <div className="alana-field">
          <label htmlFor="lockManager-0">Lock manager address</label>
          <input
            id="lockManager-0"
            type="text"
            placeholder={account ?? '0x…'}
            value={managers[0]}
            onChange={(e) => updateManager(0, e.target.value)}
          />
        </div>

        {managers.slice(1).map((m, i) => (
          <div className="alana-field" key={i + 1}>
            <label htmlFor={`lockManager-${i + 1}`}>Additional manager</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id={`lockManager-${i + 1}`}
                type="text"
                placeholder="0x…"
                style={{ flex: 1 }}
                value={m}
                onChange={(e) => updateManager(i + 1, e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 'auto' }}
                onClick={() => removeManagerField(i + 1)}
              >
                Remove
              </button>
            </div>
          </div>
        ))}

        <button type="button" className="alana-link-button" onClick={addManagerField}>
          + Add another manager
        </button>
      </div>

      {wrongNetwork && (
        <div
          className="alana-status alana-status-info"
          style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}
        >
          <span>Wrong network — memberships are created on chain {targetChainId}.</span>
          <button
            type="button"
            className="alana-button alana-button-secondary"
            style={{ width: 'auto' }}
            onClick={() => switchChain({ chainId: targetChainId })}
          >
            Switch
          </button>
        </div>
      )}

      <button
        className="alana-button"
        type="submit"
        style={{ marginTop: 16 }}
        disabled={wrongNetwork || !isConnected || status.kind === 'awaiting-signature' || status.kind === 'pending'}
      >
        {!isConnected
          ? 'Connect wallet to create'
          : status.kind === 'awaiting-signature'
            ? 'Confirm in wallet…'
            : status.kind === 'pending'
              ? copy.submitPending
              : copy.submitIdle}
      </button>

      {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
      {!deployment && (
        <div className="alana-status alana-status-info">No AlanaFactory deployment found for the connected network.</div>
      )}
    </form>
  )
}
