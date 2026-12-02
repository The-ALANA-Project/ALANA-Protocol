import { useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { parseEther, decodeEventLog, isAddress, type Address } from 'viem'
import { useAccount, useChainId, usePublicClient, useWriteContract } from 'wagmi'
import { getDeployment } from '../lib/deployments'
import { ALANA_FACTORY_ABI } from '../lib/contracts'
import { saveLocalLockMeta } from '../lib/localLocks'

const MAX_IMAGE_BYTES = 2 * 1024 * 1024 // 2MB, local-only storage guard

type Status =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature' }
  | { kind: 'pending'; hash: `0x${string}` }
  | { kind: 'error'; message: string }

export function CreateLockForm() {
  const chainId = useChainId()
  const { address: account } = useAccount()
  const publicClient = usePublicClient()
  const { writeContractAsync } = useWriteContract()
  const navigate = useNavigate()

  const deployment = getDeployment(chainId)

  const [name, setName] = useState('')
  const [symbol, setSymbol] = useState('')
  const [description, setDescription] = useState('')
  const [imageDataUrl, setImageDataUrl] = useState<string | null>(null)
  const [priceEth, setPriceEth] = useState('0')
  const [isLifetime, setIsLifetime] = useState(false)
  const [durationValue, setDurationValue] = useState('30')
  const [durationUnit, setDurationUnit] = useState<'minutes' | 'hours' | 'days'>('days')
  const [maxKeys, setMaxKeys] = useState('100')
  const [transferable, setTransferable] = useState(false)
  const [lockManager, setLockManager] = useState('')
  const [status, setStatus] = useState<Status>({ kind: 'idle' })

  const effectiveLockManager = lockManager || account || ''

  function handleImageChange(file: File | null) {
    if (!file) {
      setImageDataUrl(null)
      return
    }
    if (file.size > MAX_IMAGE_BYTES) {
      setStatus({ kind: 'error', message: 'Image too large for local storage — please use one under 2MB.' })
      return
    }
    const reader = new FileReader()
    reader.onload = () => setImageDataUrl(reader.result as string)
    reader.readAsDataURL(file)
  }

  async function handleSubmit(e: FormEvent) {
    e.preventDefault()
    if (!deployment) {
      setStatus({ kind: 'error', message: 'No AlanaFactory deployment found for this network.' })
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

    let priceWei: bigint
    try {
      priceWei = parseEther(priceEth || '0')
    } catch {
      setStatus({ kind: 'error', message: 'Price must be a valid ETH amount, e.g. 0.01' })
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
          name,
          symbol,
          priceWei,
          expirationDuration,
          BigInt(maxKeysNum),
          '', // baseTokenURI — this prototype keeps cover image/description local, not on-chain
          effectiveLockManager as Address,
          transferable,
        ],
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
        chainId,
        address: lockAddress,
        description,
        imageDataUrl,
        createdAt: Date.now(),
      })

      navigate(`/lock/${chainId}/${lockAddress}`)
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Transaction failed.' })
    }
  }

  return (
    <form className="alana-card" onSubmit={handleSubmit}>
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
        <textarea id="description" rows={3} value={description} onChange={(e) => setDescription(e.target.value)} />
      </div>

      <div className="alana-field">
        <label htmlFor="image">Cover image (stored in this browser only — not on-chain)</label>
        <input id="image" type="file" accept="image/*" onChange={(e) => handleImageChange(e.target.files?.[0] ?? null)} />
      </div>

      <div className="alana-field">
        <label htmlFor="price">Price (ETH)</label>
        <input id="price" type="number" min="0" step="any" value={priceEth} onChange={(e) => setPriceEth(e.target.value)} />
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
            <select value={durationUnit} onChange={(e) => setDurationUnit(e.target.value as typeof durationUnit)}>
              <option value="minutes">minutes</option>
              <option value="hours">hours</option>
              <option value="days">days</option>
            </select>
          </div>
        </div>
      )}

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

      <button className="alana-button" type="submit" disabled={status.kind === 'awaiting-signature' || status.kind === 'pending'}>
        {status.kind === 'awaiting-signature'
          ? 'Confirm in wallet…'
          : status.kind === 'pending'
            ? 'Creating…'
            : 'Create membership'}
      </button>

      {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
      {!deployment && (
        <div className="alana-status alana-status-info">No AlanaFactory deployment found for the connected network.</div>
      )}
    </form>
  )
}
