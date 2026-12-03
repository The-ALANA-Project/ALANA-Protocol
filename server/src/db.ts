import Database from 'better-sqlite3'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const dbPath = process.env.DB_PATH ?? path.join(__dirname, '..', 'data.sqlite')

export const db = new Database(dbPath)
db.pragma('journal_mode = WAL')

db.exec(`
  CREATE TABLE IF NOT EXISTS pages (
    chain_id INTEGER NOT NULL,
    lock_address TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    image_url TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL DEFAULT 'membership',
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (chain_id, lock_address)
  )
`)

// Added after the table already existed in some environments — ALTER TABLE has no "IF NOT
// EXISTS" for columns, so this is guarded instead of baked into the CREATE TABLE above.
try {
  db.exec(`ALTER TABLE pages ADD COLUMN kind TEXT NOT NULL DEFAULT 'membership'`)
} catch {
  // column already exists
}

export type PageRow = {
  chain_id: number
  lock_address: string
  description: string
  image_url: string
  kind: string
  updated_at: number
}

const getStmt = db.prepare<[number, string], PageRow>(
  'SELECT * FROM pages WHERE chain_id = ? AND lock_address = ?',
)
const upsertStmt = db.prepare<[number, string, string, string, string, number]>(`
  INSERT INTO pages (chain_id, lock_address, description, image_url, kind, updated_at)
  VALUES (?, ?, ?, ?, ?, ?)
  ON CONFLICT(chain_id, lock_address) DO UPDATE SET
    description = excluded.description,
    image_url = excluded.image_url,
    kind = excluded.kind,
    updated_at = excluded.updated_at
`)

export function getPage(chainId: number, lockAddress: string): PageRow | undefined {
  return getStmt.get(chainId, lockAddress.toLowerCase())
}

export function upsertPage(
  chainId: number,
  lockAddress: string,
  description: string,
  imageUrl: string,
  kind: string,
): void {
  upsertStmt.run(chainId, lockAddress.toLowerCase(), description, imageUrl, kind, Date.now())
}
