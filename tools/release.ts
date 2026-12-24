// Signs a release, so that copies of Quikk accept it as an update.
//
//   node tools/release.ts key          makes the key, once
//   node tools/release.ts sign v0.2.0  downloads what GitHub built and signs a list of it
//
// The key stays on this computer. Whoever has it can replace everybody's Quikk. If it is lost,
// people have to download the next version themselves, so keep a copy somewhere safe.
import { createHash, createPrivateKey, createPublicKey, generateKeyPairSync, sign, verify } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('..', import.meta.url))
const file = process.env.QUIKK_RELEASE_KEY ?? join(homedir(), '.config', 'quikk', 'release.key')
const publicFile = join(root, 'native/core/release.pub')
const fail = (why: string): never => { console.error(why); process.exit(1) }
const raw = (key: ReturnType<typeof createPublicKey>) => (key.export({ type: 'spki', format: 'der' }) as Buffer).subarray(-32).toString('hex')

/** What everybody checks: `release.txt`. */
export function list(version: string, files: { name: string; bytes: Buffer }[], pem: string) {
  const lines = files.map((f) => `${createHash('sha256').update(f.bytes).digest('hex')} ${f.bytes.length} ${f.name}\n`)
  const body = `quikk release 1\nversion ${version}\n${lines.join('')}`
  return `${body}signature ${sign(null, Buffer.from(`quikk/release/v1\n${body}`), createPrivateKey(pem)).toString('hex')}\n`
}

const names = ['aarch64', 'x86_64'].flatMap((a) => [`Quikk-macos-${a}.zip`, `Quikk-windows-${a}.exe`, `Quikk-linux-${a}.AppImage`, `quikk-relay-linux-${a}`])

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [, , what, tag] = process.argv
  if (what === 'key') {
    if (existsSync(file)) fail(`There is a key already, in ${file}.`)
    const pair = generateKeyPairSync('ed25519')
    mkdirSync(dirname(file), { recursive: true, mode: 0o700 })
    writeFileSync(file, pair.privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600, flag: 'wx' })
    writeFileSync(publicFile, `${raw(pair.publicKey)}\n`)
    console.log(`The key is in ${file}. Its public half is in native/core/release.pub.`)
  } else if (what === 'sign' && /^v\d+\.\d+\.\d+$/.test(tag ?? '')) {
    if (statSync(file).mode & 0o077) fail(`Others can read ${file}. Fix that first: chmod 600 ${file}`)
    const pem = readFileSync(file, 'utf8')
    if (raw(createPublicKey(pem)) !== readFileSync(publicFile, 'utf8').trim()) fail('This key does not belong to native/core/release.pub.')
    const files = await Promise.all(names.map(async (name) => {
      const r = await fetch(`https://github.com/00Phonix00/quikk/releases/download/${tag}/${name}`)
      if (!r.ok) fail(`${name} is not in ${tag} (${r.status}).`)
      return { name, bytes: Buffer.from(await r.arrayBuffer()) }
    }))
    const text = list(tag!.slice(1), files, pem)
    const cut = text.lastIndexOf('signature ')
    if (!verify(null, Buffer.from(`quikk/release/v1\n${text.slice(0, cut)}`), createPublicKey(pem), Buffer.from(text.slice(cut + 10).trim(), 'hex'))) fail('The signature is wrong.')
    writeFileSync(join(root, 'release.txt'), text)
    console.log(`${text}\nCommit and push release.txt to tell everybody.`)
  } else fail('Usage: node tools/release.ts key, or node tools/release.ts sign v1.2.3')
}
