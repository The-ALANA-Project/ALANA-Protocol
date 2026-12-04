import { useEffect, useRef, useState, type CSSProperties } from 'react'
import { useParams, useSearchParams } from 'react-router-dom'
import { formatEther, formatUnits, isAddress, parseEther, parseUnits, zeroAddress, type Address } from 'viem'
import { useQuery } from '@tanstack/react-query'
import {
  useAccount,
  useBalance,
  useChainId,
  useConnect,
  usePublicClient,
  useReadContract,
  useSignMessage,
  useSwitchChain,
  useWriteContract,
} from 'wagmi'
import {
  ALANA_FACTORY_ABI,
  ALANA_LOCK_ABI,
  ALANA_LOCK_PRO_ABI,
  DURATION_UNITS,
  ERC20_ABI,
  formatExpiration,
  type DurationUnit,
} from '../lib/contracts'
import { Accordion } from '../components/Accordion'
import { Dropdown } from '../components/Dropdown'
import { getDeployment } from '../lib/deployments'
import { getLocalLockMeta } from '../lib/localLocks'
import { buildPublishMessage, fetchMintHistory, fetchPublishedPage, lockPageUrl, publishPage, uploadLockImage } from '../lib/pagesApi'

function formatDurationSeconds(seconds: bigint): string {
  const s = Number(seconds)
  const units: [number, string][] = [
    [86400, 'day'],
    [3600, 'hour'],
    [60, 'minute'],
  ]
  for (const [unitSeconds, label] of units) {
    if (s % unitSeconds === 0 && s >= unitSeconds) {
      const count = s / unitSeconds
      return `${count} ${label}${count === 1 ? '' : 's'}`
    }
  }
  return `${s} second${s === 1 ? '' : 's'}`
}

const KIND_COPY = {
  membership: {
    eyebrow: 'Membership',
    unitPlural: 'members',
    heldStatus: (keyLabel: string, expiry: string) => `You're a member${keyLabel} until ${expiry}`,
    giveUp: 'Give up membership',
    buyIdle: 'Get Membership',
    extendIdle: 'Extend Membership',
    soldOut: 'This membership is sold out',
    insufficientFunds: 'buy this membership',
    wrongNetwork: 'this membership',
  },
  product: {
    eyebrow: 'Product',
    unitPlural: 'owners',
    heldStatus: (keyLabel: string, expiry: string) =>
      expiry === 'No expiration (lifetime membership)' ? `You own this product${keyLabel}` : `You own this product${keyLabel} until ${expiry}`,
    giveUp: 'Give up this product',
    buyIdle: 'Buy Product',
    extendIdle: 'Buy Another',
    soldOut: 'This product is sold out',
    insufficientFunds: 'buy this product',
    wrongNetwork: 'this product',
  },
} as const

type Status =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature'; action: 'approve' | 'purchase' }
  | { kind: 'pending'; action: 'approve' | 'purchase'; hash: `0x${string}` }
  | { kind: 'success' }
  | { kind: 'error'; message: string }

type UploadStatus =
  | { kind: 'idle' }
  | { kind: 'signing' }
  | { kind: 'uploading' }
  | { kind: 'error'; message: string }

type PublishStatus = { kind: 'idle' } | { kind: 'signing' } | { kind: 'publishing' } | { kind: 'success' } | { kind: 'error'; message: string }

type ManagerStatus =
  | { kind: 'idle' }
  | { kind: 'awaiting-signature' }
  | { kind: 'pending'; hash: `0x${string}` }
  | { kind: 'error'; message: string }

export function LockPage() {
  const params = useParams<{ chainId: string; address: string }>()
  const lockAddress = params.address as Address
  const routeChainId = Number(params.chainId)

  // Referral capture: a `?ref=0x...` link. Persisted to localStorage (keyed per lock, not
  // globally) so it survives a wallet-connect redirect/reload between landing on the link and
  // actually buying — read once on mount, not re-derived from the URL on every render, so the
  // referral still "sticks" even if the visitor navigates around the page and the query string
  // falls away.
  const [searchParams] = useSearchParams()
  const referralStorageKey = `alana-referrer:${routeChainId}:${lockAddress?.toLowerCase()}`
  const [referrer] = useState<Address>(() => {
    const fromUrl = searchParams.get('ref')
    if (fromUrl && isAddress(fromUrl)) {
      localStorage.setItem(referralStorageKey, fromUrl)
      return fromUrl as Address
    }
    const stored = localStorage.getItem(referralStorageKey)
    if (stored && isAddress(stored)) return stored as Address
    return zeroAddress
  })

  const connectedChainId = useChainId()
  const { address: account, isConnected } = useAccount()
  const { connectors, connect, isPending: isConnectPending } = useConnect()
  const { switchChain } = useSwitchChain()
  const publicClient = usePublicClient({ chainId: routeChainId })
  const { writeContractAsync } = useWriteContract()
  const { signMessageAsync } = useSignMessage()
  const [status, setStatus] = useState<Status>({ kind: 'idle' })

  const localMeta = getLocalLockMeta(routeChainId, lockAddress)
  const wrongNetwork = isConnected && connectedChainId !== routeChainId
  const deployment = getDeployment(routeChainId)

  // A lock's page works regardless of which tier it was created as (Lite or Pro) or which
  // browser created it — the tier is read from the factory's own record of which template this
  // address was cloned from, not assumed or stored locally.
  const { data: implementationRaw } = useReadContract({
    address: deployment?.factory,
    abi: ALANA_FACTORY_ABI,
    functionName: 'implementationOf',
    args: [lockAddress],
    chainId: routeChainId,
    query: { enabled: Boolean(deployment?.factory) },
  })
  const implementation = implementationRaw as Address | undefined
  const isPro = Boolean(
    implementation && deployment && implementation.toLowerCase() === deployment.proTemplate.toLowerCase(),
  )

  const base = { address: lockAddress, abi: isPro ? ALANA_LOCK_PRO_ABI : ALANA_LOCK_ABI, chainId: routeChainId } as const

  const { data: nameRaw, refetch: refetchName } = useReadContract({ ...base, functionName: 'name' })
  const { data: symbolRaw, refetch: refetchSymbol } = useReadContract({ ...base, functionName: 'symbol' })
  const { data: keyPriceRaw, refetch: refetchKeyPrice } = useReadContract({ ...base, functionName: 'keyPrice' })
  const { data: expirationDurationRaw, refetch: refetchExpirationDuration } = useReadContract({
    ...base,
    functionName: 'expirationDuration',
  })
  const { data: maxKeysRaw, refetch: refetchMaxKeys } = useReadContract({ ...base, functionName: 'maxKeys' })
  const { data: totalSupplyRaw, refetch: refetchTotalSupply } = useReadContract({ ...base, functionName: 'totalSupply' })
  const { data: transferableRaw } = useReadContract({ ...base, functionName: 'transferable' })
  const { data: paymentTokenRaw } = useReadContract({ ...base, functionName: 'paymentToken' })
  const { data: isManagerRaw, refetch: refetchIsManager } = useReadContract({
    ...base,
    functionName: 'isLockManager',
    args: [account as Address],
    query: { enabled: Boolean(account) },
  })
  const { data: managersRaw, refetch: refetchManagers } = useReadContract({ ...base, functionName: 'getLockManagers' })
  const { data: salesPausedRaw, refetch: refetchSalesPaused } = useReadContract({ ...base, functionName: 'salesPaused' })
  const { data: ownerRaw, refetch: refetchOwner } = useReadContract({ ...base, functionName: 'owner' })
  const { data: burnReducesSupplyRaw, refetch: refetchBurnReducesSupply } = useReadContract({
    ...base,
    functionName: 'burnReducesSupply',
  })
  const { data: refundPenaltyBpsRaw, refetch: refetchRefundPenaltyBps } = useReadContract({
    ...base,
    functionName: 'refundPenaltyBps',
  })
  const { data: lifetimeRefundWindowSecondsRaw, refetch: refetchLifetimeRefundWindowSeconds } = useReadContract({
    ...base,
    functionName: 'lifetimeRefundWindowSeconds',
  })
  const { data: defaultReferrerFeeBpsRaw, refetch: refetchDefaultReferrerFeeBps } = useReadContract({
    ...base,
    functionName: 'defaultReferrerFeeBps',
  })

  const accountEnabled = { query: { enabled: Boolean(account) } }
  // Anyone's own accrued referral earnings on this lock — not manager-gated, since any connected
  // wallet could be a referrer (they don't need to be a manager to have shared a referral link).
  const { data: referrerBalanceRaw, refetch: refetchReferrerBalance } = useReadContract({
    ...base,
    functionName: 'referrerBalance',
    args: [account as Address],
    ...accountEnabled,
  })
  const { data: hasValidKeyRaw, refetch: refetchHasValidKey } = useReadContract({
    ...base,
    functionName: 'getHasValidKey',
    args: [account as Address],
    ...accountEnabled,
  })
  // Lite: a single key per wallet, looked up directly. Pro: looked up via enumeration — the UI
  // shows the wallet's first key, which matches Lite's behavior exactly when maxKeysPerAddress is
  // the default of 1; wallets holding more than one key just see that first key's status here.
  const { data: liteExpirationRaw, refetch: refetchLiteExpiration } = useReadContract({
    ...base,
    functionName: 'keyExpirationTimestampFor',
    args: [account as Address],
    query: { enabled: !isPro && Boolean(account) },
  })
  const { data: liteTokenIdRaw, refetch: refetchLiteTokenId } = useReadContract({
    ...base,
    functionName: 'keyOf',
    args: [account as Address],
    query: { enabled: !isPro && Boolean(account) },
  })
  const { data: totalKeysRaw, refetch: refetchTotalKeys } = useReadContract({
    ...base,
    functionName: 'totalKeys',
    args: [account as Address],
    query: { enabled: isPro && Boolean(account) },
  })
  const totalKeysForAccount = totalKeysRaw as bigint | undefined
  const { data: proTokenIdRaw, refetch: refetchProTokenId } = useReadContract({
    ...base,
    functionName: 'tokenOfOwnerByIndex',
    args: [account as Address, 0n],
    query: { enabled: isPro && Boolean(account) && Boolean(totalKeysForAccount && totalKeysForAccount > 0n) },
  })
  const { data: proExpirationRaw, refetch: refetchProExpiration } = useReadContract({
    ...base,
    functionName: 'keyExpirationTimestampForId',
    args: [proTokenIdRaw as bigint],
    query: { enabled: isPro && proTokenIdRaw !== undefined },
  })
  const { data: maxKeysPerAddressRaw, refetch: refetchMaxKeysPerAddress } = useReadContract({
    ...base,
    functionName: 'maxKeysPerAddress',
    query: { enabled: isPro },
  })

  const name = nameRaw as string | undefined
  const symbol = symbolRaw as string | undefined
  const keyPrice = keyPriceRaw as bigint | undefined
  const expirationDuration = expirationDurationRaw as bigint | undefined
  const maxKeys = maxKeysRaw as bigint | undefined
  const totalSupply = totalSupplyRaw as bigint | undefined
  const transferable = transferableRaw as boolean | undefined
  const hasValidKey = hasValidKeyRaw as boolean | undefined
  const expirationTimestamp = (isPro ? proExpirationRaw : liteExpirationRaw) as bigint | undefined
  const tokenId = (isPro ? proTokenIdRaw : liteTokenIdRaw) as bigint | undefined
  const paymentToken = paymentTokenRaw as Address | undefined
  const isManager = Boolean(isManagerRaw)
  const managers = (managersRaw as Address[] | undefined) ?? []
  const maxKeysPerAddress = maxKeysPerAddressRaw as bigint | undefined
  const primaryOwner = ownerRaw as Address | undefined
  const refundPenaltyBps = refundPenaltyBpsRaw as bigint | undefined
  const lifetimeRefundWindowSeconds = lifetimeRefundWindowSecondsRaw as bigint | undefined
  const defaultReferrerFeeBps = defaultReferrerFeeBpsRaw as bigint | undefined
  const referrerBalance = referrerBalanceRaw as bigint | undefined

  // Lets the member see the exact amount (or why it's 0) before committing to a cancelAndRefund
  // transaction, instead of a contract revert being the first feedback.
  const { data: previewRefundRaw, refetch: refetchPreviewRefund } = useReadContract({
    ...base,
    functionName: 'previewRefund',
    args: [tokenId as bigint],
    query: { enabled: Boolean(account) && hasValidKey && tokenId !== undefined },
  })
  const [previewRefundAmount, previewRefundEligible] = (previewRefundRaw as [bigint, boolean] | undefined) ?? [
    undefined,
    undefined,
  ]

  async function refetchKeyData() {
    await Promise.all([
      refetchHasValidKey(),
      refetchTotalSupply(),
      refetchMaxKeys(), // burning can shrink maxKeys when burnReducesSupply is on
      refetchPreviewRefund(),
      ...(isPro
        ? [refetchTotalKeys(), refetchProTokenId(), refetchProExpiration()]
        : [refetchLiteTokenId(), refetchLiteExpiration()]),
    ])
  }

  // Covers every manager edit that changes one of the lock's own display fields — without this,
  // a successful on-chain update (price, supply cap, duration, name) would leave the page showing
  // stale values until a manual reload.
  async function refetchLockConfig() {
    await Promise.all([refetchName(), refetchSymbol(), refetchKeyPrice(), refetchExpirationDuration(), refetchMaxKeys()])
  }
  const salesPaused = Boolean(salesPausedRaw)
  const burnReducesSupply = Boolean(burnReducesSupplyRaw)

  const {
    data: published,
    refetch: refetchPublished,
  } = useQuery({
    queryKey: ['publishedPage', routeChainId, lockAddress],
    queryFn: () => fetchPublishedPage(routeChainId, lockAddress),
  })

  const isErc20 = Boolean(paymentToken && paymentToken !== zeroAddress)

  // Mint history: backed by the server's incremental event indexer (server/src/indexer.ts)
  // instead of a live getLogs-from-block-0 scan — that re-read a lock's entire history on every
  // page load, which doesn't scale once a lock has real transaction volume.
  const { data: mintHistory, refetch: refetchMintHistory } = useQuery({
    queryKey: ['mintHistory', routeChainId, lockAddress],
    queryFn: () => fetchMintHistory(routeChainId, lockAddress),
  })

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

  // What the lock itself currently holds — shown next to "Withdraw" so a manager knows what
  // they're about to move, instead of pressing "Withdraw all" blind.
  const { data: lockNativeBalance, refetch: refetchLockNativeBalance } = useBalance({
    address: lockAddress,
    chainId: routeChainId,
    query: { enabled: !isErc20 },
  })
  const { data: lockTokenBalanceRaw, refetch: refetchLockTokenBalance } = useReadContract({
    ...erc20Base,
    functionName: 'balanceOf',
    args: [lockAddress],
    query: { enabled: isErc20 },
  })
  const lockBalanceLabel = isErc20
    ? lockTokenBalanceRaw !== undefined
      ? `${formatUnits(lockTokenBalanceRaw as bigint, tokenDecimals ?? 6)} ${tokenSymbol ?? 'token'}`
      : undefined
    : lockNativeBalance
      ? `${formatEther(lockNativeBalance.value)} ETH`
      : undefined
  async function refetchLockBalance() {
    await (isErc20 ? refetchLockTokenBalance() : refetchLockNativeBalance())
  }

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
        abi: base.abi,
        functionName: 'purchase',
        // Pro's purchase takes an extra tokenIdToExtend arg — 0n mints a new key under the
        // wallet's limit, or extends its only key if maxKeysPerAddress is 1 (matching Lite).
        // referrer is whatever `?ref=` link (if any) brought this visitor here; zeroAddress if none.
        args: isPro ? [account, 0n, keyPrice, referrer] : [account, keyPrice, referrer],
        value: isErc20 ? 0n : keyPrice,
        chainId: routeChainId,
      })
      setStatus({ kind: 'pending', action: 'purchase', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await Promise.all([
        refetchKeyData(),
        refetchLockBalance(),
        refetchMintHistory(),
        ...(isErc20 ? [refetchTokenBalance(), refetchAllowance()] : []),
      ])
      setStatus({ kind: 'success' })
    } catch (err) {
      setStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Transaction failed.' })
    }
  }

  const kind = published?.kind ?? localMeta?.kind ?? 'membership'
  const copy = KIND_COPY[kind]
  const title = String(name ?? (kind === 'product' ? 'Product' : 'Membership'))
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
  const [publishKind, setPublishKind] = useState<'membership' | 'product'>('membership')
  const publishKindLabel = publishKind === 'product' ? 'product' : 'membership'
  const publishKindLabelCapitalized = publishKind === 'product' ? 'Product' : 'Membership'
  const [uploadStatus, setUploadStatus] = useState<UploadStatus>({ kind: 'idle' })
  const [publishStatus, setPublishStatus] = useState<PublishStatus>({ kind: 'idle' })
  const [newManagerAddress, setNewManagerAddress] = useState('')
  const [managerStatus, setManagerStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [withdrawRecipient, setWithdrawRecipient] = useState('')
  const [withdrawTokenOverride, setWithdrawTokenOverride] = useState('')
  const [withdrawStatus, setWithdrawStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [pauseStatus, setPauseStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [burnReducesSupplyStatus, setBurnReducesSupplyStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newPrice, setNewPrice] = useState('')
  const [priceStatus, setPriceStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [burnStatus, setBurnStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newMaxKeys, setNewMaxKeys] = useState('')
  const [maxKeysStatus, setMaxKeysStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newDurationValue, setNewDurationValue] = useState('')
  const [newDurationUnit, setNewDurationUnit] = useState<DurationUnit>('days')
  const [newIsLifetime, setNewIsLifetime] = useState(false)
  const [durationStatus, setDurationStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newName, setNewName] = useState('')
  const [newSymbol, setNewSymbol] = useState('')
  const [renameStatus, setRenameStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newMaxKeysPerAddress, setNewMaxKeysPerAddress] = useState('')
  const [maxKeysPerAddressStatus, setMaxKeysPerAddressStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newRefundPenaltyPercent, setNewRefundPenaltyPercent] = useState('')
  const [refundPenaltyStatus, setRefundPenaltyStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newLifetimeRefundWindowDays, setNewLifetimeRefundWindowDays] = useState('')
  const [lifetimeRefundWindowStatus, setLifetimeRefundWindowStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [cancelRefundStatus, setCancelRefundStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [newDefaultReferrerFeePercent, setNewDefaultReferrerFeePercent] = useState('')
  const [defaultReferrerFeeStatus, setDefaultReferrerFeeStatus] = useState<ManagerStatus>({ kind: 'idle' })
  const [withdrawReferrerFeesStatus, setWithdrawReferrerFeesStatus] = useState<ManagerStatus>({ kind: 'idle' })

  useEffect(() => {
    setPublishDescription(published?.description ?? localMeta?.description ?? '')
    // A locally-pasted image link (not a browser-local data: URL from a file upload) is already a
    // real, publicly-reachable URL — carry it over so the creator isn't asked to set the same
    // cover image twice.
    const localImageLink = localMeta?.imageDataUrl && !localMeta.imageDataUrl.startsWith('data:') ? localMeta.imageDataUrl : ''
    setPublishImageUrl(published?.imageUrl ?? localImageLink)
    setPublishKind(published?.kind ?? localMeta?.kind ?? 'membership')
    // Only seed once data first arrives — intentionally not reacting to publishDescription itself.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [published, localMeta?.description, localMeta?.imageDataUrl, localMeta?.kind])

  async function handleUploadImage(file: File) {
    try {
      setUploadStatus({ kind: 'signing' })
      const timestamp = Date.now()
      const message = buildPublishMessage(routeChainId, lockAddress, timestamp)
      const signature = await signMessageAsync({ message })
      setUploadStatus({ kind: 'uploading' })
      const imageUrl = await uploadLockImage(routeChainId, lockAddress, file, timestamp, signature)
      setPublishImageUrl(imageUrl)
      setUploadStatus({ kind: 'idle' })
    } catch (err) {
      setUploadStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Upload failed.' })
    }
  }

  async function handlePublish() {
    if (!account) return
    try {
      setPublishStatus({ kind: 'signing' })
      const timestamp = Date.now()
      const message = buildPublishMessage(routeChainId, lockAddress, timestamp)
      const signature = await signMessageAsync({ message })
      setPublishStatus({ kind: 'publishing' })
      await publishPage(routeChainId, lockAddress, {
        description: publishDescription,
        imageUrl: publishImageUrl,
        kind: publishKind,
        timestamp,
        signature,
      })
      await refetchPublished()
      setPublishStatus({ kind: 'success' })
    } catch (err) {
      setPublishStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Publish failed.' })
    }
  }

  async function handleAddManager() {
    if (!isAddress(newManagerAddress) || !publicClient) return
    try {
      setManagerStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'addLockManager',
        args: [newManagerAddress],
        chainId: routeChainId,
      })
      setManagerStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchManagers()
      setNewManagerAddress('')
      setManagerStatus({ kind: 'idle' })
    } catch (err) {
      setManagerStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to add manager.' })
    }
  }

  async function handleRemoveManager(manager: Address) {
    if (!publicClient) return
    try {
      setManagerStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'removeLockManager',
        args: [manager],
        chainId: routeChainId,
      })
      setManagerStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await Promise.all([refetchManagers(), refetchIsManager(), refetchOwner()])
      setManagerStatus({ kind: 'idle' })
    } catch (err) {
      setManagerStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to remove manager.' })
    }
  }

  async function handleWithdraw() {
    const recipient = withdrawRecipient || account
    if (!recipient || !isAddress(recipient) || !publicClient) return
    if (withdrawTokenOverride && !isAddress(withdrawTokenOverride)) {
      setWithdrawStatus({ kind: 'error', message: 'Enter a valid token address to recover, or leave it blank.' })
      return
    }
    try {
      setWithdrawStatus({ kind: 'awaiting-signature' })
      const tokenToWithdraw = withdrawTokenOverride || paymentToken || zeroAddress
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'withdraw',
        args: [tokenToWithdraw, recipient, 0n], // 0 = withdraw the full available balance
        chainId: routeChainId,
      })
      setWithdrawStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLockBalance()
      setWithdrawStatus({ kind: 'idle' })
    } catch (err) {
      setWithdrawStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Withdrawal failed.' })
    }
  }

  async function handleTogglePause() {
    if (!publicClient) return
    try {
      setPauseStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setSalesPaused',
        args: [!salesPaused],
        chainId: routeChainId,
      })
      setPauseStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchSalesPaused()
      setPauseStatus({ kind: 'idle' })
    } catch (err) {
      setPauseStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to update sales status.' })
    }
  }

  async function handleToggleBurnReducesSupply() {
    if (!publicClient) return
    try {
      setBurnReducesSupplyStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setBurnReducesSupply',
        args: [!burnReducesSupply],
        chainId: routeChainId,
      })
      setBurnReducesSupplyStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchBurnReducesSupply()
      setBurnReducesSupplyStatus({ kind: 'idle' })
    } catch (err) {
      setBurnReducesSupplyStatus({
        kind: 'error',
        message: err instanceof Error ? err.message : 'Failed to update burn behavior.',
      })
    }
  }

  async function handleUpdatePrice() {
    if (!publicClient) return
    let parsedPrice: bigint
    try {
      parsedPrice = isErc20 ? parseUnits(newPrice || '0', tokenDecimals ?? 6) : parseEther(newPrice || '0')
    } catch {
      setPriceStatus({ kind: 'error', message: 'Enter a valid price.' })
      return
    }
    try {
      setPriceStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'updateKeyPrice',
        args: [parsedPrice],
        chainId: routeChainId,
      })
      setPriceStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLockConfig()
      setNewPrice('')
      setPriceStatus({ kind: 'idle' })
    } catch (err) {
      setPriceStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to update price.' })
    }
  }

  async function handleUpdateMaxKeys() {
    if (!publicClient) return
    const parsed = Number(newMaxKeys)
    if (!Number.isInteger(parsed) || parsed < 1) {
      setMaxKeysStatus({ kind: 'error', message: 'Enter a whole number of at least 1.' })
      return
    }
    try {
      setMaxKeysStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'updateMaxKeys',
        args: [BigInt(parsed)],
        chainId: routeChainId,
      })
      setMaxKeysStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLockConfig()
      setNewMaxKeys('')
      setMaxKeysStatus({ kind: 'idle' })
    } catch (err) {
      setMaxKeysStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to update supply cap.' })
    }
  }

  async function handleUpdateExpirationDuration() {
    if (!publicClient) return
    const seconds = newIsLifetime ? 0n : BigInt(Number(newDurationValue) || 0) * BigInt(DURATION_UNITS[newDurationUnit])
    if (!newIsLifetime && (!newDurationValue || Number(newDurationValue) < 1)) {
      setDurationStatus({ kind: 'error', message: 'Enter a duration of at least 1, or choose lifetime.' })
      return
    }
    try {
      setDurationStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'updateExpirationDuration',
        args: [seconds],
        chainId: routeChainId,
      })
      setDurationStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLockConfig()
      setNewDurationValue('')
      setDurationStatus({ kind: 'idle' })
    } catch (err) {
      setDurationStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to update duration.' })
    }
  }

  async function handleRename() {
    if (!publicClient || !newName || !newSymbol) return
    try {
      setRenameStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setNameAndSymbol',
        args: [newName, newSymbol],
        chainId: routeChainId,
      })
      setRenameStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLockConfig()
      setNewName('')
      setNewSymbol('')
      setRenameStatus({ kind: 'idle' })
    } catch (err) {
      setRenameStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to rename.' })
    }
  }

  async function handleUpdateMaxKeysPerAddress() {
    if (!publicClient) return
    const parsed = Number(newMaxKeysPerAddress)
    if (!Number.isInteger(parsed) || parsed < 1) {
      setMaxKeysPerAddressStatus({ kind: 'error', message: 'Enter a whole number of at least 1.' })
      return
    }
    try {
      setMaxKeysPerAddressStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'updateMaxKeysPerAddress',
        args: [BigInt(parsed)],
        chainId: routeChainId,
      })
      setMaxKeysPerAddressStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchMaxKeysPerAddress()
      setNewMaxKeysPerAddress('')
      setMaxKeysPerAddressStatus({ kind: 'idle' })
    } catch (err) {
      setMaxKeysPerAddressStatus({
        kind: 'error',
        message: err instanceof Error ? err.message : 'Failed to update keys-per-wallet limit.',
      })
    }
  }

  async function handleUpdateRefundPenalty() {
    if (!publicClient) return
    const percent = Number(newRefundPenaltyPercent)
    if (!Number.isFinite(percent) || percent < 0 || percent > 100) {
      setRefundPenaltyStatus({ kind: 'error', message: 'Enter a percentage between 0 and 100.' })
      return
    }
    try {
      setRefundPenaltyStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setRefundPenaltyBps',
        args: [BigInt(Math.round(percent * 100))],
        chainId: routeChainId,
      })
      setRefundPenaltyStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchRefundPenaltyBps()
      await refetchPreviewRefund()
      setNewRefundPenaltyPercent('')
      setRefundPenaltyStatus({ kind: 'idle' })
    } catch (err) {
      setRefundPenaltyStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to update refund penalty.' })
    }
  }

  async function handleUpdateLifetimeRefundWindow() {
    if (!publicClient) return
    const days = Number(newLifetimeRefundWindowDays)
    if (!Number.isFinite(days) || days < 0) {
      setLifetimeRefundWindowStatus({ kind: 'error', message: 'Enter a number of days (0 disables it).' })
      return
    }
    try {
      setLifetimeRefundWindowStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setLifetimeRefundWindowSeconds',
        args: [BigInt(Math.round(days * 86400))],
        chainId: routeChainId,
      })
      setLifetimeRefundWindowStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchLifetimeRefundWindowSeconds()
      await refetchPreviewRefund()
      setNewLifetimeRefundWindowDays('')
      setLifetimeRefundWindowStatus({ kind: 'idle' })
    } catch (err) {
      setLifetimeRefundWindowStatus({
        kind: 'error',
        message: err instanceof Error ? err.message : 'Failed to update lifetime refund window.',
      })
    }
  }

  async function handleCancelAndRefund() {
    if (tokenId === undefined || !publicClient) return
    try {
      setCancelRefundStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'cancelAndRefund',
        args: [tokenId],
        chainId: routeChainId,
      })
      setCancelRefundStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchKeyData()
      await refetchLockBalance()
      setCancelRefundStatus({ kind: 'idle' })
    } catch (err) {
      setCancelRefundStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to cancel and refund.' })
    }
  }

  async function handleUpdateDefaultReferrerFee() {
    if (!publicClient) return
    const percent = Number(newDefaultReferrerFeePercent)
    if (!Number.isFinite(percent) || percent < 0 || percent > 100) {
      setDefaultReferrerFeeStatus({ kind: 'error', message: 'Enter a percentage between 0 and 100.' })
      return
    }
    try {
      setDefaultReferrerFeeStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'setDefaultReferrerFeeBps',
        args: [BigInt(Math.round(percent * 100))],
        chainId: routeChainId,
      })
      setDefaultReferrerFeeStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchDefaultReferrerFeeBps()
      setNewDefaultReferrerFeePercent('')
      setDefaultReferrerFeeStatus({ kind: 'idle' })
    } catch (err) {
      setDefaultReferrerFeeStatus({
        kind: 'error',
        message: err instanceof Error ? err.message : 'Failed to update default referral fee.',
      })
    }
  }

  async function handleWithdrawReferrerFees() {
    if (!publicClient) return
    try {
      setWithdrawReferrerFeesStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'withdrawReferrerFees',
        args: [],
        chainId: routeChainId,
      })
      setWithdrawReferrerFeesStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchReferrerBalance()
      setWithdrawReferrerFeesStatus({ kind: 'idle' })
    } catch (err) {
      setWithdrawReferrerFeesStatus({
        kind: 'error',
        message: err instanceof Error ? err.message : 'Failed to withdraw referral earnings.',
      })
    }
  }

  async function handleBurn() {
    if (tokenId === undefined || !publicClient) return
    try {
      setBurnStatus({ kind: 'awaiting-signature' })
      const hash = await writeContractAsync({
        address: lockAddress,
        abi: base.abi,
        functionName: 'burn',
        args: [tokenId],
        chainId: routeChainId,
      })
      setBurnStatus({ kind: 'pending', hash })
      await publicClient.waitForTransactionReceipt({ hash })
      await refetchKeyData()
      setBurnStatus({ kind: 'idle' })
    } catch (err) {
      setBurnStatus({ kind: 'error', message: err instanceof Error ? err.message : 'Failed to give up membership.' })
    }
  }

  function handleBuyButtonClick() {
    if (!isConnected) {
      if (connectors[0]) connect({ connector: connectors[0] })
      return
    }
    if (needsApproval) {
      handleApprove()
    } else {
      handleBuy()
    }
  }

  // On mobile the claim grid collapses to a single column (image, then description/price/button
  // stacked below it), so the card's side notches should sit in the gap between those two
  // blocks rather than at a fixed 50% — which, depending on description length, could land level
  // with the image instead. Measured directly off the actual layout (image height varies with
  // viewport width via its 1:1 aspect-ratio) rather than guessed as a percentage.
  const ticketCardRef = useRef<HTMLDivElement>(null)
  const claimImageWrapperRef = useRef<HTMLDivElement>(null)
  const [mobileNotchY, setMobileNotchY] = useState<number | null>(null)

  useEffect(() => {
    const cardEl = ticketCardRef.current
    const imageEl = claimImageWrapperRef.current
    if (!cardEl || !imageEl) return

    function recompute() {
      if (!cardEl || !imageEl) return
      const cardTop = cardEl.getBoundingClientRect().top
      const imageBottom = imageEl.getBoundingClientRect().bottom
      setMobileNotchY(imageBottom - cardTop + 28) // +28 = half the claim-grid's mobile 56px row-gap
    }

    recompute()
    const observer = new ResizeObserver(recompute)
    observer.observe(imageEl)
    return () => observer.disconnect()
  }, [displayImage])

  return (
    <div className="alana-shell alana-shell-wide">
      <p className="alana-eyebrow">{copy.eyebrow}</p>
      <h1 className="alana-claim-title">{title}</h1>

      <div className="alana-ticket-shadow">
        <div
          className="alana-ticket-card"
          ref={ticketCardRef}
          style={mobileNotchY !== null ? ({ '--mobile-notch-y': `${mobileNotchY}px` } as CSSProperties) : undefined}
        >
          <div className="alana-claim-grid">
          <div ref={claimImageWrapperRef}>
            {displayImage ? (
              <img className="alana-claim-image" src={displayImage} alt="" />
            ) : (
              <div className="alana-claim-image alana-lock-image-placeholder">No image yet</div>
            )}
          </div>

        <div>
          {displayDescription && <p className="alana-claim-description">{displayDescription}</p>}
          {!displayDescription && (
            <p className="alana-claim-description" style={{ opacity: 0.5, fontSize: '0.85rem' }}>
              This lock has no public page yet{isManager ? ' — publish one below.' : '.'}
            </p>
          )}

          <p className="alana-claim-price">{priceLabel}</p>
          <p className="alana-claim-meta">
            {totalSupply !== undefined && maxKeys !== undefined ? `${totalSupply} / ${maxKeys} ${copy.unitPlural}` : ''}
            {expirationDuration === 0n ? ' · Lifetime' : ''}
          </p>

          {isConnected && account && hasValidKey && (
            <div className="alana-status alana-status-success">
              {copy.heldStatus(
                tokenId ? ` (key #${tokenId.toString()})` : '',
                expirationTimestamp !== undefined ? formatExpiration(expirationTimestamp) : '…',
              )}
            </div>
          )}

          {salesPaused && (
            <div className="alana-status alana-status-info">New purchases are currently paused by the lock manager.</div>
          )}

          {isConnected && wrongNetwork && (
            <div className="alana-status alana-status-info" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>Wrong network — {copy.wrongNetwork} is on chain {routeChainId}.</span>
              <button className="alana-button alana-button-secondary" style={{ width: 'auto' }} onClick={() => switchChain({ chainId: routeChainId })}>
                Switch
              </button>
            </div>
          )}

          {isConnected && !wrongNetwork && insufficientFunds && (
            <div className="alana-status alana-status-error">
              Insufficient {isErc20 ? (tokenSymbol ?? 'token') : 'ETH'} balance to {copy.insufficientFunds}.
            </div>
          )}

          {isConnected && !wrongNetwork && soldOut && (
            <div className="alana-status alana-status-error">{copy.soldOut}.</div>
          )}

          <button
            className="alana-button"
            style={{ marginTop: 16 }}
            disabled={
              (isConnected && (wrongNetwork || insufficientFunds || soldOut || salesPaused)) ||
              isBusy ||
              isConnectPending ||
              (isConnected && keyPrice === undefined)
            }
            onClick={handleBuyButtonClick}
          >
            {!isConnected
              ? isConnectPending
                ? 'Connecting…'
                : 'Connect Wallet'
              : status.kind === 'awaiting-signature'
                ? 'Confirm in wallet…'
                : status.kind === 'pending'
                  ? status.action === 'approve'
                    ? 'Approving…'
                    : 'Confirming…'
                  : needsApproval
                    ? `Approve ${tokenSymbol ?? 'token'}`
                    : hasValidKey
                      ? copy.extendIdle
                      : copy.buyIdle}
          </button>

          {status.kind === 'error' && <div className="alana-status alana-status-error">{status.message}</div>}
          {status.kind === 'success' && <div className="alana-status alana-status-success">Purchase confirmed.</div>}
          </div>
          </div>
        </div>
      </div>

      <div style={{ marginTop: 28 }}>
        <Accordion title="Details">
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginBottom: 12, flexWrap: 'wrap' }}>
            <span style={{ opacity: 0.7 }}>Lock address:</span>
            <span style={{ fontFamily: 'var(--alana-font-mono)', fontSize: '0.8rem' }}>{lockAddress}</span>
            <button
              type="button"
              className="alana-link-button"
              style={{ marginBottom: 0, fontSize: '0.8rem' }}
              onClick={() => navigator.clipboard.writeText(lockAddress)}
            >
              Copy
            </button>
          </div>

          <p style={{ margin: '0 0 10px' }}>
            {transferable === undefined
              ? ''
              : transferable
                ? 'Keys are transferable.'
                : 'Keys are soulbound — they cannot be transferred once purchased.'}
          </p>

          <p style={{ margin: '0 0 10px' }}>
            {expirationDuration === undefined
              ? ''
              : expirationDuration === 0n
                ? `This ${kind} never expires once purchased.`
                : `Access lasts ${formatDurationSeconds(expirationDuration)} from the moment of purchase.`}
          </p>

          {isConnected && account && hasValidKey && previewRefundEligible && previewRefundAmount !== undefined && (
            <>
              <button
                type="button"
                className="alana-link-button"
                style={{ marginBottom: 0 }}
                disabled={cancelRefundStatus.kind === 'awaiting-signature' || cancelRefundStatus.kind === 'pending'}
                onClick={handleCancelAndRefund}
              >
                {cancelRefundStatus.kind === 'awaiting-signature'
                  ? 'Confirm…'
                  : cancelRefundStatus.kind === 'pending'
                    ? 'Cancelling…'
                    : `Cancel & get refund (${isErc20 ? formatUnits(previewRefundAmount, tokenDecimals ?? 6) : formatEther(previewRefundAmount)} ${isErc20 ? (tokenSymbol ?? 'token') : 'ETH'})`}
              </button>
              {cancelRefundStatus.kind === 'error' && (
                <div className="alana-status alana-status-error">{cancelRefundStatus.message}</div>
              )}
            </>
          )}

          {isConnected && account && hasValidKey && (
            <>
              <button
                type="button"
                className="alana-link-button"
                style={{ marginBottom: 0 }}
                disabled={burnStatus.kind === 'awaiting-signature' || burnStatus.kind === 'pending'}
                onClick={handleBurn}
              >
                {burnStatus.kind === 'awaiting-signature' ? 'Confirm…' : burnStatus.kind === 'pending' ? 'Burning…' : copy.giveUp}
              </button>
              {burnStatus.kind === 'error' && <div className="alana-status alana-status-error">{burnStatus.message}</div>}
            </>
          )}

          {isConnected && account && (
            <div style={{ marginTop: 24 }}>
              <p className="alana-section-label">Referral link</p>
              <p style={{ fontSize: '0.85rem', opacity: 0.7, margin: '0 0 8px', wordBreak: 'break-all' }}>
                {`${lockPageUrl(routeChainId, lockAddress)}?ref=${account}`}
              </p>
              {referrerBalance !== undefined && referrerBalance > 0n && (
                <>
                  <p style={{ fontSize: '0.85rem', margin: '0 0 8px' }}>
                    You've earned{' '}
                    {isErc20 ? formatUnits(referrerBalance, tokenDecimals ?? 6) : formatEther(referrerBalance)}{' '}
                    {isErc20 ? (tokenSymbol ?? 'token') : 'ETH'} in referral fees on this lock.
                  </p>
                  <button
                    type="button"
                    className="alana-link-button"
                    style={{ marginBottom: 0 }}
                    disabled={
                      withdrawReferrerFeesStatus.kind === 'awaiting-signature' || withdrawReferrerFeesStatus.kind === 'pending'
                    }
                    onClick={handleWithdrawReferrerFees}
                  >
                    {withdrawReferrerFeesStatus.kind === 'awaiting-signature'
                      ? 'Confirm…'
                      : withdrawReferrerFeesStatus.kind === 'pending'
                        ? 'Withdrawing…'
                        : 'Withdraw referral earnings'}
                  </button>
                  {withdrawReferrerFeesStatus.kind === 'error' && (
                    <div className="alana-status alana-status-error">{withdrawReferrerFeesStatus.message}</div>
                  )}
                </>
              )}
            </div>
          )}

          <p className="alana-section-label" style={{ marginTop: 24 }}>
            Mint history
          </p>
          {!mintHistory || mintHistory.length === 0 ? (
            <p style={{ opacity: 0.6, margin: 0 }}>No keys minted yet.</p>
          ) : (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              {mintHistory.map((entry) => (
                <div
                  key={`${entry.transactionHash}-${entry.logIndex}`}
                  style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', fontSize: '0.85rem' }}
                >
                  <span style={{ fontFamily: 'var(--alana-font-mono)' }}>{entry.recipient}</span>
                  <span style={{ opacity: 0.7 }}>key #{entry.tokenId.toString()}</span>
                  <span style={{ opacity: 0.7 }}>
                    {entry.granted
                      ? 'Granted'
                      : isErc20
                        ? `${formatUnits(entry.pricePaid, tokenDecimals ?? 6)} ${tokenSymbol ?? 'token'}`
                        : `${formatEther(entry.pricePaid)} ETH`}
                  </span>
                  <span style={{ opacity: 0.5 }}>{new Date(Number(entry.timestamp) * 1000).toLocaleDateString()}</span>
                </div>
              ))}
            </div>
          )}
        </Accordion>
      </div>

      {isManager && (
        <div className="alana-card" style={{ marginTop: 20 }}>
          <p className="alana-eyebrow" style={{ marginBottom: 2 }}>
            Public page
          </p>
          <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 0, marginBottom: 14 }}>
            This editing panel is only visible to you, the manager — once published, the result
            below is visible to anyone with the link.
          </p>

          <div className="alana-field" style={{ flexDirection: 'row', alignItems: 'center', gap: 8, marginBottom: 20 }}>
            <input type="text" readOnly value={lockPageUrl(routeChainId, lockAddress)} style={{ flex: 1 }} />
            <button
              type="button"
              className="alana-button alana-button-secondary"
              style={{ width: 'auto', flexShrink: 0 }}
              onClick={() => navigator.clipboard.writeText(lockPageUrl(routeChainId, lockAddress))}
            >
              Copy link
            </button>
          </div>

          <div className="alana-form-grid" style={{ marginBottom: 20 }}>
            <div className="alana-form-col">
              {(publishImageUrl || localMeta?.imageDataUrl) && (
                <img
                  className="alana-lock-image"
                  src={publishImageUrl || localMeta?.imageDataUrl || undefined}
                  alt=""
                  style={{ width: 160, marginBottom: 8 }}
                />
              )}
              {!publishImageUrl && localMeta?.imageDataUrl && (
                <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 0, marginBottom: 14 }}>
                  This image was only uploaded to this browser when the lock was created — upload
                  it again below to make it public.
                </p>
              )}

              <div className="alana-field">
                <label htmlFor="uploadFile">Upload a {publishKindLabel} image (stored via Pinata/IPFS)</label>
                <input
                  id="uploadFile"
                  type="file"
                  accept="image/*"
                  disabled={uploadStatus.kind === 'signing' || uploadStatus.kind === 'uploading'}
                  onChange={(e) => {
                    const file = e.target.files?.[0]
                    if (file) handleUploadImage(file)
                  }}
                />
                {uploadStatus.kind === 'signing' && <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>Confirm signature in wallet…</p>}
                {uploadStatus.kind === 'uploading' && <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>Uploading…</p>}
                {uploadStatus.kind === 'error' && <div className="alana-status alana-status-error">{uploadStatus.message}</div>}
              </div>

              <div className="alana-field">
                <label htmlFor="publishImageUrl">
                  {publishKindLabelCapitalized} image URL (pre-filled from the image you set when
                  creating this lock, if any — upload above to replace it)
                </label>
                <input
                  id="publishImageUrl"
                  type="text"
                  placeholder="https://…"
                  value={publishImageUrl}
                  onChange={(e) => setPublishImageUrl(e.target.value)}
                />
              </div>
            </div>

            <div className="alana-form-col">
              <div className="alana-field">
                <label htmlFor="publishKind">This is a</label>
                <Dropdown
                  value={publishKind}
                  onChange={(v) => setPublishKind(v as 'membership' | 'product')}
                  options={[
                    { value: 'membership', label: 'Membership' },
                    { value: 'product', label: 'Product' },
                  ]}
                />
                <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
                  Only affects the language shown on this page (e.g. "members" vs. "owners") —
                  locks created before this setting existed default to Membership until you set
                  this once.
                </p>
              </div>

              <div className="alana-field" style={{ flex: 1, display: 'flex', flexDirection: 'column' }}>
                <label htmlFor="publishDescription">Description</label>
                <textarea
                  id="publishDescription"
                  style={{ flex: 1, resize: 'vertical', minHeight: 100 }}
                  value={publishDescription}
                  onChange={(e) => setPublishDescription(e.target.value)}
                />
              </div>
            </div>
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
                : 'Publish Page'}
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

      {isManager && (
        <div className="alana-card" style={{ marginTop: 20 }}>
          <p className="alana-eyebrow" style={{ marginBottom: 2 }}>
            Manager tools
          </p>
          <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 0, marginBottom: 14 }}>
            Everything below is only visible to you, the manager.
          </p>

          <p style={{ fontSize: '0.9rem', marginTop: 0, marginBottom: 14 }}>
            Available to withdraw: <strong>{lockBalanceLabel ?? '…'}</strong>
          </p>

          <div className="alana-field">
            <label htmlFor="withdrawRecipient">Withdraw funds to</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="withdrawRecipient"
                type="text"
                placeholder={account ?? '0x…'}
                style={{ flex: 1 }}
                value={withdrawRecipient}
                onChange={(e) => setWithdrawRecipient(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={withdrawStatus.kind === 'awaiting-signature' || withdrawStatus.kind === 'pending'}
                onClick={handleWithdraw}
              >
                {withdrawStatus.kind === 'awaiting-signature' ? 'Confirm…' : withdrawStatus.kind === 'pending' ? 'Withdrawing…' : 'Withdraw All'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Sends this lock's entire {isErc20 ? (tokenSymbol ?? 'token') : 'ETH'} balance — leave blank to withdraw
              to your own connected wallet.
            </p>
            <input
              type="text"
              placeholder="Recover a different token instead (optional token address)"
              style={{ marginTop: 8 }}
              value={withdrawTokenOverride}
              onChange={(e) => setWithdrawTokenOverride(e.target.value)}
            />
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Only needed to recover a token sent to this lock by mistake — leave blank to withdraw this
              lock's own {isErc20 ? (tokenSymbol ?? 'token') : 'ETH'}.
            </p>
            {withdrawStatus.kind === 'error' && <div className="alana-status alana-status-error">{withdrawStatus.message}</div>}
          </div>

          <div className="alana-divider" />

          <div className="alana-field">
            <label htmlFor="newPrice">Update price ({isErc20 ? (tokenSymbol ?? 'token') : 'ETH'})</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newPrice"
                type="number"
                min="0"
                step="any"
                style={{ flex: 1 }}
                value={newPrice}
                onChange={(e) => setNewPrice(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={!newPrice || priceStatus.kind === 'awaiting-signature' || priceStatus.kind === 'pending'}
                onClick={handleUpdatePrice}
              >
                {priceStatus.kind === 'awaiting-signature' ? 'Confirm…' : priceStatus.kind === 'pending' ? 'Updating…' : 'Update'}
              </button>
            </div>
            {priceStatus.kind === 'error' && <div className="alana-status alana-status-error">{priceStatus.message}</div>}
          </div>

          <div className="alana-divider" />

          <div className="alana-checkbox-row">
            <input
              id="salesPaused"
              type="checkbox"
              checked={salesPaused}
              disabled={pauseStatus.kind === 'awaiting-signature' || pauseStatus.kind === 'pending'}
              onChange={handleTogglePause}
            />
            <label htmlFor="salesPaused">Pause new purchases (existing members are never affected)</label>
          </div>
          {pauseStatus.kind === 'error' && <div className="alana-status alana-status-error">{pauseStatus.message}</div>}

          <div className="alana-divider" />

          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Edit lock settings
          </p>

          <div className="alana-field">
            <label htmlFor="newMaxKeys">Supply cap (max keys)</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newMaxKeys"
                type="number"
                min="1"
                step="1"
                style={{ flex: 1 }}
                placeholder={maxKeys !== undefined ? maxKeys.toString() : undefined}
                value={newMaxKeys}
                onChange={(e) => setNewMaxKeys(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={!newMaxKeys || maxKeysStatus.kind === 'awaiting-signature' || maxKeysStatus.kind === 'pending'}
                onClick={handleUpdateMaxKeys}
              >
                {maxKeysStatus.kind === 'awaiting-signature' ? 'Confirm…' : maxKeysStatus.kind === 'pending' ? 'Updating…' : 'Update'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Requires a transaction, like any on-chain change. Can't be set below the number of keys already issued.
            </p>
            {maxKeysStatus.kind === 'error' && <div className="alana-status alana-status-error">{maxKeysStatus.message}</div>}

            <div className="alana-checkbox-row" style={{ marginTop: 10 }}>
              <input
                id="burnReducesSupply"
                type="checkbox"
                checked={burnReducesSupply}
                disabled={burnReducesSupplyStatus.kind === 'awaiting-signature' || burnReducesSupplyStatus.kind === 'pending'}
                onChange={handleToggleBurnReducesSupply}
              />
              <label htmlFor="burnReducesSupply">
                Burning a key permanently shrinks the supply cap (off: the slot reopens for someone else)
              </label>
            </div>
            {burnReducesSupplyStatus.kind === 'error' && (
              <div className="alana-status alana-status-error">{burnReducesSupplyStatus.message}</div>
            )}
          </div>

          <div className="alana-divider" />

          <div className="alana-field">
            <label htmlFor="newDurationValue">Access duration for new purchases</label>
            <div className="alana-checkbox-row" style={{ marginBottom: 8 }}>
              <input
                id="newIsLifetime"
                type="checkbox"
                checked={newIsLifetime}
                onChange={(e) => setNewIsLifetime(e.target.checked)}
              />
              <label htmlFor="newIsLifetime">Lifetime (never expires)</label>
            </div>
            <div style={{ display: 'flex', gap: 8 }}>
              {!newIsLifetime && (
                <>
                  <input
                    id="newDurationValue"
                    type="number"
                    min="1"
                    style={{ flex: 1 }}
                    value={newDurationValue}
                    onChange={(e) => setNewDurationValue(e.target.value)}
                  />
                  <Dropdown
                    value={newDurationUnit}
                    onChange={(v) => setNewDurationUnit(v as DurationUnit)}
                    style={{ flex: '0 0 130px' }}
                    options={[
                      { value: 'minutes', label: 'minutes' },
                      { value: 'hours', label: 'hours' },
                      { value: 'days', label: 'days' },
                    ]}
                  />
                </>
              )}
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={durationStatus.kind === 'awaiting-signature' || durationStatus.kind === 'pending'}
                onClick={handleUpdateExpirationDuration}
              >
                {durationStatus.kind === 'awaiting-signature' ? 'Confirm…' : durationStatus.kind === 'pending' ? 'Updating…' : 'Update'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Only applies to purchases made after this change — members who already joined keep the
              expiration they were given.
            </p>
            {durationStatus.kind === 'error' && <div className="alana-status alana-status-error">{durationStatus.message}</div>}
          </div>

          <div className="alana-divider" />

          <div className="alana-field">
            <label htmlFor="newName">Rename</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newName"
                type="text"
                placeholder={name}
                style={{ flex: 1 }}
                value={newName}
                onChange={(e) => setNewName(e.target.value)}
              />
              <input
                type="text"
                placeholder={symbol}
                style={{ flex: '0 0 100px' }}
                value={newSymbol}
                onChange={(e) => setNewSymbol(e.target.value.toUpperCase())}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={!newName || !newSymbol || renameStatus.kind === 'awaiting-signature' || renameStatus.kind === 'pending'}
                onClick={handleRename}
              >
                {renameStatus.kind === 'awaiting-signature' ? 'Confirm…' : renameStatus.kind === 'pending' ? 'Renaming…' : 'Rename'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Changes the name and symbol shown in wallets and marketplaces.
            </p>
            {renameStatus.kind === 'error' && <div className="alana-status alana-status-error">{renameStatus.message}</div>}
          </div>

          {isPro && (
            <>
              <div className="alana-divider" />
              <div className="alana-field">
                <label htmlFor="newMaxKeysPerAddress">Keys per wallet</label>
              <div style={{ display: 'flex', gap: 8 }}>
                <input
                  id="newMaxKeysPerAddress"
                  type="number"
                  min="1"
                  step="1"
                  style={{ flex: 1 }}
                  placeholder={maxKeysPerAddress !== undefined ? maxKeysPerAddress.toString() : undefined}
                  value={newMaxKeysPerAddress}
                  onChange={(e) => setNewMaxKeysPerAddress(e.target.value)}
                />
                <button
                  type="button"
                  className="alana-button alana-button-secondary"
                  style={{ width: 134, flexShrink: 0 }}
                  disabled={
                    !newMaxKeysPerAddress ||
                    maxKeysPerAddressStatus.kind === 'awaiting-signature' ||
                    maxKeysPerAddressStatus.kind === 'pending'
                  }
                  onClick={handleUpdateMaxKeysPerAddress}
                >
                  {maxKeysPerAddressStatus.kind === 'awaiting-signature'
                    ? 'Confirm…'
                    : maxKeysPerAddressStatus.kind === 'pending'
                      ? 'Updating…'
                      : 'Update'}
                </button>
              </div>
              <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
                Lowering this never takes away keys a wallet already holds — it only stops that wallet
                from acquiring more until it's back under the new limit.
              </p>
                {maxKeysPerAddressStatus.kind === 'error' && (
                  <div className="alana-status alana-status-error">{maxKeysPerAddressStatus.message}</div>
                )}
              </div>
            </>
          )}

          <div className="alana-divider" />

          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Refund policy
          </p>

          <div className="alana-field">
            <label htmlFor="newRefundPenaltyPercent">Refund penalty (%)</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newRefundPenaltyPercent"
                type="number"
                min="0"
                max="100"
                step="any"
                style={{ flex: 1 }}
                placeholder={refundPenaltyBps !== undefined ? (Number(refundPenaltyBps) / 100).toString() : undefined}
                value={newRefundPenaltyPercent}
                onChange={(e) => setNewRefundPenaltyPercent(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={!newRefundPenaltyPercent || refundPenaltyStatus.kind === 'awaiting-signature' || refundPenaltyStatus.kind === 'pending'}
                onClick={handleUpdateRefundPenalty}
              >
                {refundPenaltyStatus.kind === 'awaiting-signature' ? 'Confirm…' : refundPenaltyStatus.kind === 'pending' ? 'Updating…' : 'Update'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Withheld from any self-service <code>cancelAndRefund</code> — 0 means a full prorated refund.
            </p>
            {refundPenaltyStatus.kind === 'error' && <div className="alana-status alana-status-error">{refundPenaltyStatus.message}</div>}

            <div style={{ marginTop: 14 }}>
              <label htmlFor="newLifetimeRefundWindowDays">Lifetime-key refund window (days)</label>
              <div style={{ display: 'flex', gap: 8, marginTop: 6 }}>
                <input
                  id="newLifetimeRefundWindowDays"
                  type="number"
                  min="0"
                  step="any"
                  style={{ flex: 1 }}
                  placeholder={
                    lifetimeRefundWindowSeconds !== undefined ? (Number(lifetimeRefundWindowSeconds) / 86400).toString() : undefined
                  }
                  value={newLifetimeRefundWindowDays}
                  onChange={(e) => setNewLifetimeRefundWindowDays(e.target.value)}
                />
                <button
                  type="button"
                  className="alana-button alana-button-secondary"
                  style={{ width: 134, flexShrink: 0 }}
                  disabled={
                    !newLifetimeRefundWindowDays ||
                    lifetimeRefundWindowStatus.kind === 'awaiting-signature' ||
                    lifetimeRefundWindowStatus.kind === 'pending'
                  }
                  onClick={handleUpdateLifetimeRefundWindow}
                >
                  {lifetimeRefundWindowStatus.kind === 'awaiting-signature'
                    ? 'Confirm…'
                    : lifetimeRefundWindowStatus.kind === 'pending'
                      ? 'Updating…'
                      : 'Update'}
                </button>
              </div>
              <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
                A lifetime {kind === 'product' ? 'product' : 'membership'} never expires, so there's no "time
                remaining" to prorate a refund by — instead, self-service refund is only available within this
                many days of purchase. 0 (default) disables it entirely; you can still refund someone manually
                at your discretion.
              </p>
              {lifetimeRefundWindowStatus.kind === 'error' && (
                <div className="alana-status alana-status-error">{lifetimeRefundWindowStatus.message}</div>
              )}
            </div>
          </div>

          <div className="alana-divider" />

          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Referral program
          </p>

          <div className="alana-field">
            <label htmlFor="newDefaultReferrerFeePercent">Default referral fee (%)</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newDefaultReferrerFeePercent"
                type="number"
                min="0"
                max="100"
                step="any"
                style={{ flex: 1 }}
                placeholder={defaultReferrerFeeBps !== undefined ? (Number(defaultReferrerFeeBps) / 100).toString() : undefined}
                value={newDefaultReferrerFeePercent}
                onChange={(e) => setNewDefaultReferrerFeePercent(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={
                  !newDefaultReferrerFeePercent ||
                  defaultReferrerFeeStatus.kind === 'awaiting-signature' ||
                  defaultReferrerFeeStatus.kind === 'pending'
                }
                onClick={handleUpdateDefaultReferrerFee}
              >
                {defaultReferrerFeeStatus.kind === 'awaiting-signature'
                  ? 'Confirm…'
                  : defaultReferrerFeeStatus.kind === 'pending'
                    ? 'Updating…'
                    : 'Update'}
              </button>
            </div>
            <p style={{ fontSize: '0.8rem', opacity: 0.6, margin: '4px 0 0' }}>
              Paid out of this lock's own proceeds, never added to what the buyer pays — anyone who shares their
              own link (shown to each connected wallet under "Referral link" below) earns this rate on purchases
              it brings in. Negotiate a different rate for a specific referrer with{' '}
              <code>setReferrerFeeBps</code> directly for now — no table UI for custom overrides yet.
            </p>
            {defaultReferrerFeeStatus.kind === 'error' && (
              <div className="alana-status alana-status-error">{defaultReferrerFeeStatus.message}</div>
            )}
          </div>

          <div className="alana-divider" />

          <p className="alana-eyebrow" style={{ marginBottom: 10 }}>
            Lock managers
          </p>
          <p style={{ fontSize: '0.8rem', opacity: 0.6, marginTop: 0, marginBottom: 14 }}>
            The first manager in this list is shown as this collection's creator on marketplaces
            like OpenSea — reordering happens automatically if that manager is removed, the next
            one in line takes over.
          </p>
          {managers.map((manager) => (
            <div key={manager} className="alana-wallet-box" style={{ marginBottom: 8, justifyContent: 'space-between' }}>
              <span style={{ fontSize: '0.85rem' }}>
                {manager}
                {primaryOwner && manager.toLowerCase() === primaryOwner.toLowerCase() && (
                  <span className="alana-eyebrow" style={{ marginLeft: 8 }}>
                    Primary (shown as creator)
                  </span>
                )}
              </span>
              <button
                type="button"
                className="alana-link-button"
                style={{ marginBottom: 0 }}
                disabled={managers.length === 1 || managerStatus.kind === 'awaiting-signature' || managerStatus.kind === 'pending'}
                onClick={() => handleRemoveManager(manager)}
              >
                Remove
              </button>
            </div>
          ))}
          <div className="alana-field" style={{ marginTop: 14 }}>
            <label htmlFor="newManager">Add another manager</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                id="newManager"
                type="text"
                placeholder="0x…"
                style={{ flex: 1 }}
                value={newManagerAddress}
                onChange={(e) => setNewManagerAddress(e.target.value)}
              />
              <button
                type="button"
                className="alana-button alana-button-secondary"
                style={{ width: 134, flexShrink: 0 }}
                disabled={!isAddress(newManagerAddress) || managerStatus.kind === 'awaiting-signature' || managerStatus.kind === 'pending'}
                onClick={handleAddManager}
              >
                {managerStatus.kind === 'awaiting-signature' ? 'Confirm…' : managerStatus.kind === 'pending' ? 'Adding…' : 'Add'}
              </button>
            </div>
          </div>
          {managerStatus.kind === 'error' && <div className="alana-status alana-status-error">{managerStatus.message}</div>}
        </div>
      )}
    </div>
  )
}
