const PINATA_V3_UPLOAD_URL = 'https://uploads.pinata.cloud/v3/files'

export function pinataConfigured(): boolean {
  return Boolean(process.env.PINATA_JWT)
}

type PinataV3Response = {
  data?: { cid?: string }
  error?: unknown
}

/// Uploads a file to Pinata's V3 Files API and returns a gateway URL for it. The API key (a JWT,
/// scoped to Files:Write only) lives solely in this server's environment — never sent to or
/// visible from the browser.
export async function uploadToPinata(
  buffer: Buffer,
  filename: string,
  mimetype: string,
): Promise<string> {
  const jwt = process.env.PINATA_JWT
  if (!jwt) throw new Error('PINATA_JWT is not configured on the server')

  const form = new FormData()
  form.append('file', new Blob([new Uint8Array(buffer)], { type: mimetype }), filename)
  form.append('network', 'public') // must be publicly retrievable — strangers view these pages

  const res = await fetch(PINATA_V3_UPLOAD_URL, {
    method: 'POST',
    headers: { Authorization: `Bearer ${jwt}` },
    body: form,
  })

  const body = (await res.json().catch(() => null)) as PinataV3Response | null

  if (!res.ok || !body?.data?.cid) {
    throw new Error(`Pinata upload failed (${res.status}): ${JSON.stringify(body).slice(0, 300)}`)
  }

  const gatewayBase = process.env.PINATA_GATEWAY_URL ?? 'https://gateway.pinata.cloud/ipfs'
  return `${gatewayBase.replace(/\/$/, '')}/${body.data.cid}`
}
