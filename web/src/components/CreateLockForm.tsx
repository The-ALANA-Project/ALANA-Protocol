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

export function CreateLockForm() {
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

  const [name, setName] = useState('')
  const [symbol, setSymbol] = useState('')
  const [description, setDescription] = useState('')
  const [uploadedDataUrl, setUploadedDataUrl] = useState<string | null>(null)
  const [pastedImageUrl, setPastedImageUrl] = useState('')
  const [fileInputKey, setFileInputKey] = useState(0)
  const [currency, setCurrency] = useState<Currency>('ETH')
  const [price, setPrice] = useState('0')
  const [isLifetime, setIsLifetime] = useState(false)
  const [durationValue, setDurationValue] = useState('30')
  const [durationUnit, setDurationUnit] = useState<'minutes' | 'hours' | 'days'>('days')
  const [maxKeys, setMaxKeys] = useState('100')
  const [transferable, setTransferable] = useState(false)
  const [lockManager, setLockManager] = useState('')
  const [status, setStatus] = useState<Status>({ kind: 'idle' })

  const effectiveLockManager = lockManager || account || ''
  const priceAsUsd = currency === 'ETH' && ethUsdPrice ? Number(price || '0') * ethUsdPrice : null
  const imagePreview = uploadedDataUrl || pastedImageUrl || null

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
    if (!isAddress(effectiveLockManager)) {
      setStatus({ kind: 'error', message: 'Lock manager must be a valid address — connect a wallet or enter one.' })
      return
    }
    const maxKeysNum = Number(maxKeys)
    if (!Number.isInteger(maxKeysNum) || maxKeysNum < 1) {
      setStatus({ kind: 'error', message: 'Max keys must be a whole number of at least 1.' })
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
      const hash = await writeContractAsync({
        address: deployment.factory,
        abi: ALANA_FACTORY_ABI,
        functionName: 'createLock',
        args: [
          {
            name,
            symbol,
            keyPrice,
            expirationDuration,
            maxKeys: BigInt(maxKeysNum),
            baseTokenURI: '', // this prototype keeps cover image/description local, not on-chain
            lockManager: effectiveLockManager as Address,
            transferable,
            payInUsdc: currency === 'USDC',
          },
        ],
        chainId: targetChainId,
      })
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
          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Cover image
          </p>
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
            <label htmlFor="name">Membership name</label>
            <input id="name" type="text" required value={name} onChange={(e) => setName(e.target.value)} placeholder="ALANA Membership Pass" />
          </div>

          <div className="alana-field">
            <label htmlFor="symbol">Symbol</label>
            <input id="symbol" type="text" required value={symbol} onChange={(e) => setSymbol(e.target.value.toUpperCase())} placeholder="ALANA" />
          </div>

          <div className="alana-field">
            <label htmlFor="description">Description (shown on the buy page, stored in this browser only)</label>
            <textarea id="description" rows={4} value={description} onChange={(e) => setDescription(e.target.value)} />
          </div>
        </div>
      </div>

      <div className="alana-form-block">
        <div className="alana-form-grid">
          <div className="alana-form-col">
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

            <div className="alana-checkbox-row">
              <input id="lifetime" type="checkbox" checked={isLifetime} onChange={(e) => setIsLifetime(e.target.checked)} />
              <label htmlFor="lifetime">Lifetime membership (never expires)</label>
            </div>

            {!isLifetime && (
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
          </div>

          <div className="alana-form-col">
            <div className="alana-field">
              <label htmlFor="maxKeys">Max members (supply cap)</label>
              <input id="maxKeys" type="number" min="1" step="1" value={maxKeys} onChange={(e) => setMaxKeys(e.target.value)} />
            </div>

            <div className="alana-checkbox-row">
              <input id="transferable" type="checkbox" checked={transferable} onChange={(e) => setTransferable(e.target.checked)} />
              <label htmlFor="transferable">Keys are transferable (unchecked = soulbound)</label>
            </div>

            <div className="alana-field">
              <label htmlFor="lockManager">Lock manager address</label>
              <input
                id="lockManager"
                type="text"
                placeholder={account ?? '0x…'}
                value={lockManager}
                onChange={(e) => setLockManager(e.target.value)}
              />
            </div>
          </div>
        </div>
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
        disabled={wrongNetwork || !isConnected || status.kind === 'awaiting-signature' || status.kind === 'pending'}
      >
        {!isConnected
          ? 'Connect wallet to create'
          : status.kind === 'awaiting-signature'
            ? 'Confirm in wallet…'
            : status.kind === 'pending'
              ? 'Creating…'
              : 'Create Membership'}
      </button>

      {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
      {!deployment && (
        <div className="alana-status alana-status-info">No AlanaFactory deployment found for the connected network.</div>
      )}
    </form>
  )
}
