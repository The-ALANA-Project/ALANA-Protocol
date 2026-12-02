import { useEffect, useState } from 'react'
import { useParams } from 'react-router-dom'
import { formatEther, formatUnits, zeroAddress, type Address } from 'viem'
import { useQuery } from '@tanstack/react-query'
import {
  useAccount,
  useBalance,
  useChainId,
  usePublicClient,
  useReadContract,
  useSignMessage,
  useSwitchChain,
  useWriteContract,
} from 'wagmi'
import { ALANA_LOCK_ABI, ERC20_ABI, formatExpiration } from '../lib/contracts'
import { getLocalLockMeta } from '../lib/localLocks'
import { buildPublishMessage, fetchPublishedPage, publishPage, uploadLockImage } from '../lib/pagesApi'

type Status =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature'; action: 'approve' | 'purchase' }
  | { kind: 'pending'; action: 'approve' | 'purchase'; hash: `0x${string}` }
  | { kind: 'success' }
  | { kind: 'error'; message: string }

type PublishStatus =
  | { kind: 'idle' }
  | { kind: 'signing' }
  | { kind: 'publishing' }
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
  const { signMessageAsync } = useSignMessage()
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
  const { data: paymentTokenRaw } = useReadContract({ ...base, functionName: 'paymentToken' })
  const { data: lockManagerRaw } = useReadContract({ ...base, functionName: 'lockManager' })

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

  const name = nameRaw as string | undefined
  const keyPrice = keyPriceRaw as bigint | undefined
  const expirationDuration = expirationDurationRaw as bigint | undefined
  const maxKeys = maxKeysRaw as bigint | undefined
  const totalSupply = totalSupplyRaw as bigint | undefined
  const transferable = transferableRaw as boolean | undefined
  const hasValidKey = hasValidKeyRaw as boolean | undefined
  const expirationTimestamp = expirationTimestampRaw as bigint | undefined
  const tokenId = tokenIdRaw as bigint | undefined
  const paymentToken = paymentTokenRaw as Address | undefined
  const lockManager = lockManagerRaw as Address | undefined
  const isManager = Boolean(account && lockManager && account.toLowerCase() === lockManager.toLowerCase())

  const {
    data: published,
    refetch: refetchPublished,
  } = useQuery({
    queryKey: ['publishedPage', routeChainId, lockAddress],
    queryFn: () => fetchPublishedPage(routeChainId, lockAddress),
  })

  const isErc20 = Boolean(paymentToken && paymentToken !== zeroAddress)

  // ERC-20 (e.g. USDC) path: read token metadata/balance/allowance. Only enabled once we know
  // this lock actually uses a token, to avoid firing reads against the zero address.
  const erc20Base = { address: paymentToken as Address, abi: ERC20_ABI, chainId: routeChainId } as const
  const erc20Enabled = { query: { enabled: isErc20 } }
  const { data: tokenSymbolRaw } = useReadContract({ ...erc20Base, functionName: 'symbol', ...erc20Enabled })
  const { data: tokenDecimalsRaw } = useReadContract({ ...erc20Base, functionName: 'decimals', ...erc20Enabled })
  const { data: tokenBalanceRaw, refetch: refetchTokenBalance } = useReadContract({
    ...erc20Base,
    functionName: 'balanceOf',
    args: [account as Address],
    query: { enabled: isErc20 && Boolean(account) },
  })
  const { data: allowanceRaw, refetch: refetchAllowance } = useReadContract({
    ...erc20Base,
    functionName: 'allowance',
    args: [account as Address, lockAddress],
    query: { enabled: isErc20 && Boolean(account) },
  })

  const tokenSymbol = tokenSymbolRaw as string | undefined
  const tokenDecimals = tokenDecimalsRaw as number | undefined
  const tokenBalance = tokenBalanceRaw as bigint | undefined
  const allowance = allowanceRaw as bigint | undefined

  const { data: nativeBalance } = useBalance({ address: account, chainId: routeChainId, query: { enabled: !isErc20 } })

  const soldOut = Boolean(!hasValidKey && totalSupply !== undefined && maxKeys !== undefined && totalSupply >= maxKeys)
  const insufficientFunds = isErc20
    ? Boolean(tokenBalance !== undefined && keyPrice !== undefined && tokenBalance < keyPrice)
    : Boolean(nativeBalance && keyPrice !== undefined && nativeBalance.value < keyPrice)
  const needsApproval = isErc20 && Boolean(keyPrice !== undefined && (allowance === undefined || allowance < keyPrice))
  const isBusy = status.kind === 'awaiting-signature' || status.kind === 'pending'

  async function handleApprove() {
    if (!paymentToken || keyPrice === undefined || !publicClient) return
    try {
      setStatus({ kind: 'awaiting-signature', action: 'approve' })
      const hash = await writeContractAsync({
        address: paymentToken,
        abi: ERC20_ABI,
        functionName: 'approve',
        args: [lockAddress, keyPrice],
        chainId: routeChainId,
      })
      setStatus({ kind: 'pending', action: 'approve', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchAllowance()
      setStatus({ kind: 'idle' })
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Approval failed.' })
    }
  }

  async function handleBuy() {
    if (!account || keyPrice === undefined || !publicClient) return
    try {
      setStatus({ kind: 'awaiting-signature', action: 'purchase' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: ALANA_LOCK_ABI,
        functionName: 'purchase',
        args: [account, keyPrice],
        value: isErc20 ? 0n : keyPrice,
        chainId: routeChainId,
      })
      setStatus({ kind: 'pending', action: 'purchase', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await Promise.all([
        refetchHasValidKey(),
        refetchExpiration(),
        refetchTokenId(),
        refetchTotalSupply(),
        ...(isErc20 ? [refetchTokenBalance(), refetchAllowance()] : []),
      ])
      setStatus({ kind: 'success' })
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Transaction failed.' })
    }
  }

  const title = String(name ?? 'Membership')
  const priceLabel =
    keyPrice === undefined
      ? '—'
      : isErc20
        ? `${formatUnits(keyPrice, tokenDecimals ?? 6)} ${tokenSymbol ?? 'token'}`
        : `${formatEther(keyPrice)} ETH`

  const displayDescription = published?.description || localMeta?.description
  const displayImage = published?.imageUrl || localMeta?.imageDataUrl

  const [publishDescription, setPublishDescription] = useState('')
  const [publishImageUrl, setPublishImageUrl] = useState('')
  const [uploadFile, setUploadFile] = useState<File | null>(null)
  const [publishStatus, setPublishStatus] = useState<PublishStatus>({ kind: 'idle' })

  useEffect(() => {
    setPublishDescription(published?.description ?? localMeta?.description ?? '')
    setPublishImageUrl(published?.imageUrl ?? '')
    // Only seed once data first arrives — intentionally not reacting to publishDescription itself.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [published, localMeta?.description])

  async function handlePublish() {
    if (!account) return
    try {
      let imageUrl = publishImageUrl

      if (uploadFile) {
        setPublishStatus({ kind: 'signing' })
        const uploadTimestamp = Date.now()
        const uploadMessage = buildPublishMessage(routeChainId, lockAddress, uploadTimestamp)
        const uploadSignature = await signMessageAsync({ message: uploadMessage })
        setPublishStatus({ kind: 'publishing' })
        imageUrl = await uploadLockImage(routeChainId, lockAddress, uploadFile, uploadTimestamp, uploadSignature)
        setPublishImageUrl(imageUrl)
        setUploadFile(null)
      }

      setPublishStatus({ kind: 'signing' })
      const timestamp = Date.now()
      const message = buildPublishMessage(routeChainId, lockAddress, timestamp)
      const signature = await signMessageAsync({ message })
      setPublishStatus({ kind: 'publishing' })
      await publishPage(routeChainId, lockAddress, {
        description: publishDescription,
        imageUrl,
        timestamp,
        signature,
      })
      await refetchPublished()
      setPublishStatus({ kind: 'success' })
    } catch (err) {
      setPublishStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Publish failed.' })
    }
  }

  return (
    <div className="alana-shell">
      {displayImage && <img className="alana-lock-image" src={displayImage} alt="" />}

      <p className="alana-eyebrow">ALANA Protocol membership</p>
      <h2 style={{ marginBottom: 6 }}>{title}</h2>
      {displayDescription && <p style={{ opacity: 0.75, marginTop: 0 }}>{displayDescription}</p>}
      {!displayDescription && (
        <p style={{ opacity: 0.5, fontSize: '0.85rem' }}>
          This lock has no public page yet{isManager ? ' — publish one below.' : '.'}
        </p>
      )}

      <div className="alana-card" style={{ marginTop: 20 }}>
        <div className="alana-price-row">
          <span className="alana-price">{priceLabel}</span>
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
          <div className="alana-status alana-status-error">
            Insufficient {isErc20 ? (tokenSymbol ?? 'token') : 'ETH'} balance to buy this membership.
          </div>
        )}

        {isConnected && !wrongNetwork && soldOut && (
          <div className="alana-status alana-status-error">This membership is sold out.</div>
        )}

        <button
          className="alana-button"
          style={{ marginTop: 16 }}
          disabled={!isConnected || wrongNetwork || insufficientFunds || soldOut || isBusy || keyPrice === undefined}
          onClick={needsApproval ? handleApprove : handleBuy}
        >
          {status.kind === 'awaiting-signature'
            ? 'Confirm in wallet…'
            : status.kind === 'pending'
              ? status.action === 'approve'
                ? 'Approving…'
                : 'Confirming…'
              : needsApproval
                ? `Approve ${tokenSymbol ?? 'token'}`
                : hasValidKey
                  ? 'Extend Membership'
                  : 'Buy Membership'}
        </button>

        {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
        {status.kind === 'success' && <div className="alana-status alana-status-success">Purchase confirmed.</div>}
      </div>

      {isManager && (
        <div className="alana-card" style={{ marginTop: 20 }}>
          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Public page (visible to anyone, not just you)
          </p>
          <div className="alana-field">
            <label htmlFor="publishDescription">Description</label>
            <textarea
              id="publishDescription"
              rows={3}
              value={publishDescription}
              onChange={(e) => setPublishDescription(e.target.value)}
            />
          </div>
          <div className="alana-field">
            <label htmlFor="uploadFile">Cover image — upload (stored via Pinata/IPFS) or paste your own link below</label>
            <input
              id="uploadFile"
              type="file"
              accept="image/*"
              onChange={(e) => setUploadFile(e.target.files?.[0] ?? null)}
            />
          </div>
          <div className="alana-field">
            <label htmlFor="publishImageUrl">Cover image URL</label>
            <input
              id="publishImageUrl"
              type="text"
              placeholder="https://…"
              value={publishImageUrl}
              onChange={(e) => {
                setPublishImageUrl(e.target.value)
                setUploadFile(null)
              }}
            />
          </div>
          <button
            type="button"
            className="alana-button"
            disabled={publishStatus.kind === 'signing' || publishStatus.kind === 'publishing'}
            onClick={handlePublish}
          >
            {publishStatus.kind === 'signing'
              ? 'Confirm signature in wallet…'
              : publishStatus.kind === 'publishing'
                ? 'Publishing…'
                : 'Publish page'}
          </button>
          {publishStatus.kind === 'error' && <div className="alana-status alana-status-error">{publishStatus.message}</div>}
          {publishStatus.kind === 'success' && (
            <div className="alana-status alana-status-success">Published — this is now visible to anyone with the link.</div>
          )}
          <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 10 }}>
            Publishing only requires a free signature (proving you're this lock's manager), never a transaction.
          </p>
        </div>
      )}
    </div>
  )
}
