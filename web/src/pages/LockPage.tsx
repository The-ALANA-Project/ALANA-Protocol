import { useState } from 'react'
import { useParams } from 'react-router-dom'
import { formatEther, type Address } from 'viem'
import {
  useAccount,
  useBalance,
  useChainId,
  usePublicClient,
  useReadContract,
  useSwitchChain,
  useWriteContract,
} from 'wagmi'
import { ALANA_LOCK_ABI, formatExpiration } from '../lib/contracts'
import { getLocalLockMeta } from '../lib/localLocks'

type Status =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature' }
  | { kind: 'pending'; hash: `0x${string}` }
  | { kind: 'success' }
  | { kind: 'error'; message: string }

export function LockPage() {
  const params = useParams<{ chainId: string; address: string }>()
  const lockAddress = params.address as Address
  const routeChainId = Number(params.chainId)

  const connectedChainId = useChainId()
  const { address: account, isConnected } = useAccount()
  const { switchChain } = useSwitchChain()
  const publicClient = usePublicClient({ chainId: routeChainId })
  const { writeContractAsync } = useWriteContract()
  const [status, setStatus] = useState<Status>({ kind: 'idle' })

  const localMeta = getLocalLockMeta(routeChainId, lockAddress)
  const wrongNetwork = isConnected && connectedChainId !== routeChainId

  const base = { address: lockAddress, abi: ALANA_LOCK_ABI, chainId: routeChainId } as const

  const { data: nameRaw } = useReadContract({ ...base, functionName: 'name' })
  const { data: keyPriceRaw } = useReadContract({ ...base, functionName: 'keyPrice' })
  const { data: expirationDurationRaw } = useReadContract({ ...base, functionName: 'expirationDuration' })
  const { data: maxKeysRaw } = useReadContract({ ...base, functionName: 'maxKeys' })
  const { data: totalSupplyRaw, refetch: refetchTotalSupply } = useReadContract({ ...base, functionName: 'totalSupply' })
  const { data: transferableRaw } = useReadContract({ ...base, functionName: 'transferable' })

  const accountEnabled = { query: { enabled: Boolean(account) } }
  const { data: hasValidKeyRaw, refetch: refetchHasValidKey } = useReadContract({
    ...base,
    functionName: 'getHasValidKey',
    args: [account as Address],
    ...accountEnabled,
  })
  const { data: expirationTimestampRaw, refetch: refetchExpiration } = useReadContract({
    ...base,
    functionName: 'keyExpirationTimestampFor',
    args: [account as Address],
    ...accountEnabled,
  })
  const { data: tokenIdRaw, refetch: refetchTokenId } = useReadContract({
    ...base,
    functionName: 'keyOf',
    args: [account as Address],
    ...accountEnabled,
  })
  const { data: balance } = useBalance({ address: account, chainId: routeChainId })

  const name = nameRaw as string | undefined
  const keyPrice = keyPriceRaw as bigint | undefined
  const expirationDuration = expirationDurationRaw as bigint | undefined
  const maxKeys = maxKeysRaw as bigint | undefined
  const totalSupply = totalSupplyRaw as bigint | undefined
  const transferable = transferableRaw as boolean | undefined
  const hasValidKey = hasValidKeyRaw as boolean | undefined
  const expirationTimestamp = expirationTimestampRaw as bigint | undefined
  const tokenId = tokenIdRaw as bigint | undefined

  const soldOut = Boolean(!hasValidKey && totalSupply !== undefined && maxKeys !== undefined && totalSupply >= maxKeys)
  const insufficientFunds = Boolean(balance && keyPrice !== undefined && balance.value < keyPrice)
  const isBusy = status.kind === 'awaiting-signature' || status.kind === 'pending'

  async function handleBuy() {
    if (!account || keyPrice === undefined || !publicClient) return
    try {
      setStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: ALANA_LOCK_ABI,
        functionName: 'purchase',
        args: [account, keyPrice],
        value: keyPrice,
        chainId: routeChainId,
      })
      setStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await Promise.all([refetchHasValidKey(), refetchExpiration(), refetchTokenId(), refetchTotalSupply()])
      setStatus({ kind: 'success' })
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Transaction failed.' })
    }
  }

  const title = localMeta?.description ? String(name ?? 'Membership') : String(name ?? 'Membership')

  return (
    <div className="alana-shell">
      {localMeta?.imageDataUrl && <img className="alana-lock-image" src={localMeta.imageDataUrl} alt="" />}

      <p className="alana-eyebrow">ALANA Protocol membership</p>
      <h2 style={{ marginBottom: 6 }}>{title}</h2>
      {localMeta?.description && <p style={{ opacity: 0.75, marginTop: 0 }}>{localMeta.description}</p>}
      {!localMeta && (
        <p style={{ opacity: 0.5, fontSize: '0.85rem' }}>
          No description/image found for this lock in this browser (it may have been created elsewhere).
        </p>
      )}

      <div className="alana-card" style={{ marginTop: 20 }}>
        <div className="alana-price-row">
          <span className="alana-price">{keyPrice !== undefined ? `${formatEther(keyPrice)} ETH` : '—'}</span>
          <span className="alana-eyebrow">
            {expirationDuration === 0n ? 'Lifetime' : expirationDuration !== undefined ? 'Membership' : ''}
          </span>
        </div>
        <p style={{ fontSize: '0.85rem', opacity: 0.7, marginTop: 0 }}>
          {totalSupply !== undefined && maxKeys !== undefined ? `${totalSupply} / ${maxKeys} members` : ''}
          {transferable !== undefined ? ` · ${transferable ? 'transferable' : 'soulbound'}` : ''}
        </p>

        {account && hasValidKey && (
          <div className="alana-status alana-status-success">
            You're a member{tokenId ? ` (key #${tokenId.toString()})` : ''} until{' '}
            {expirationTimestamp !== undefined ? formatExpiration(expirationTimestamp) : '…'}
          </div>
        )}

        {!isConnected && <div className="alana-status alana-status-info">Connect a wallet to continue.</div>}

        {wrongNetwork && (
          <div className="alana-status alana-status-info" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
            <span>Wrong network — this membership is on chain {routeChainId}.</span>
            <button className="alana-button alana-button-secondary" style={{ width: 'auto' }} onClick={() => switchChain({ chainId: routeChainId })}>
              Switch
            </button>
          </div>
        )}

        {isConnected && !wrongNetwork && insufficientFunds && (
          <div className="alana-status alana-status-error">Insufficient balance to buy this membership.</div>
        )}

        {isConnected && !wrongNetwork && soldOut && (
          <div className="alana-status alana-status-error">This membership is sold out.</div>
        )}

        <button
          className="alana-button"
          style={{ marginTop: 16 }}
          disabled={!isConnected || wrongNetwork || insufficientFunds || soldOut || isBusy || keyPrice === undefined}
          onClick={handleBuy}
        >
          {status.kind === 'awaiting-signature'
            ? 'Confirm in wallet…'
            : status.kind === 'pending'
              ? 'Confirming…'
              : hasValidKey
                ? 'Extend membership'
                : 'Buy membership'}
        </button>

        {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
        {status.kind === 'success' && <div className="alana-status alana-status-success">Purchase confirmed.</div>}
      </div>
    </div>
  )
}
