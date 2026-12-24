// A relay that updates itself, and one whose new version does not work. Linux only. On a Mac it
// runs in Docker, with alpine:3.22.
// First: zig build install -Dtarget=<arch>-linux-musl -Dtesting=true -p <old>
//        zig build install -Dtarget=<arch>-linux-musl -Dtesting=true -Dversion=0.2.0 -p <new>
// Then: node native/test/update-relay.ts <old> <new>
import { spawn, type ChildProcess } from 'node:child_process'
import { generateKeyPairSync } from 'node:crypto'
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { list } from '../../tools/release.ts'

const [, , old, next] = process.argv
if (!old || !next) throw new Error('Say where both versions are.')
const mac = process.platform === 'darwin'
const dir = mkdtempSync(join(tmpdir(), 'quikk-relay-update-'))
const at = (x: string) => (mac ? '/w' : dir) + x
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const until = async (what: string, test: () => boolean, seconds = 20) => {
  const start = Date.now()
  while (!test()) {
    if (Date.now() - start > seconds * 1000) throw new Error(`Timed out: ${what}`)
    await new Promise((r) => setTimeout(r, 100))
  }
  console.log(`ok  ${what} (${((Date.now() - start) / 1000).toFixed(1)}s)`)
}
const key = generateKeyPairSync('ed25519')
const pem = key.privateKey.export({ type: 'pkcs8', format: 'pem' }) as string
const hex = (key.publicKey.export({ type: 'spki', format: 'der' }) as Buffer).subarray(-32).toString('hex')
const asset = `quikk-relay-linux-${process.arch === 'arm64' ? 'aarch64' : 'x86_64'}`
const good = readFileSync(join(next, 'bin/quikk-test'))
const broken = Buffer.from('#!/bin/sh\n[ "$1" = --version ] && echo "quikk 0.2.0" && exit\necho broken\nexit 1\n')
const files = new Map<string, Buffer | string>([
  ['/good/release.txt', list('0.2.0', [{ name: asset, bytes: good }], pem)], [`/good/0.2.0/${asset}`, good],
  ['/broken/release.txt', list('0.2.0', [{ name: asset, bytes: broken }], pem)], [`/broken/0.2.0/${asset}`, broken],
])
const server = createServer((q, r) => r.writeHead(files.has(q.url!) ? 200 : 404).end(files.get(q.url!) ?? ''))
await new Promise<void>((done) => server.listen(0, '127.0.0.1', done))
const port = (server.address() as { port: number }).port
const base = `http://${mac ? 'host.docker.internal' : '127.0.0.1'}:${port}`
copyFileSync(join(old, 'bin/quikk-test'), join(dir, 'quikk')); chmodSync(join(dir, 'quikk'), 0o755)

const running = new Set<ChildProcess>()
const start = (name: string, from: string, listen: number) => {
  mkdirSync(join(dir, name), { recursive: true })
  const env = { QUIKK_NO_SEEDS: '1', QUIKK_UPDATE_KEY: hex, QUIKK_NEWS_URL: `${base}/${from}/release.txt`, QUIKK_FILES_URL: `${base}/${from}/` }
  const command = [at('/quikk'), '--headless', '--update', '--data', at(`/${name}`), '--port', String(listen)]
  const child = mac
    ? spawn('docker', ['run', '--rm', '-i', '--name', `quikk-test-${process.pid}-${name}`, '-v', `${dir}:/w`, ...Object.entries(env).flatMap(([k, v]) => ['-e', `${k}=${v}`]), 'alpine:3.22', ...command])
    : spawn(command[0]!, command.slice(1), { env: { ...process.env, ...env } })
  const p = { text: '', code: null as number | null, child }
  running.add(child)
  for (const s of [child.stdout!, child.stderr!]) s.setEncoding('utf8').on('data', (d: string) => { p.text += d; if (process.env.VERBOSE) process.stderr.write(d) })
  child.on('exit', (code) => { p.code = code ?? -1; running.delete(child) })
  return p
}
try {
  const a = start('a', 'good', 47201)
  await until('the installed version starts', () => a.text.includes('Quikk relay 0.1.'))
  await until('it finds a new one and becomes it', () => a.text.includes('Quikk relay 0.2.0 started on port 47201'))
  const since = Date.now()
  check('without stopping in between', a.code === null && existsSync(join(dir, 'a', 'quikk-latest')))
  check('what was installed is untouched', readFileSync(join(dir, 'quikk')).equals(readFileSync(join(old, 'bin/quikk-test'))))

  for (const time of ['first', 'second', 'third']) {
    const b = start('b', 'broken', 47202)
    await until(`a version that fails is tried a ${time} time`, () => b.code !== null)
    check('  and stops', b.text.includes('broken') && b.code === 1)
  }
  const b = start('b', 'broken', 47202)
  await until('then the installed one goes on', () => b.text.includes('does not work') && b.text.includes('Quikk relay 0.1.'))
  await new Promise((r) => setTimeout(r, 3000))
  check('and does not fetch it again', b.code === null && !b.text.includes('Installed a new version'))
  await until('one that keeps running counts as good', () => !existsSync(join(dir, 'a', 'quikk-latest.tries')), 70 - (Date.now() - since) / 1000)
  check('and still runs', a.code === null)
} finally {
  for (const c of running) c.kill('SIGTERM')
  await until('everything stops', () => running.size === 0, 15).catch(() => {})
  server.close(); server.closeAllConnections()
  rmSync(dir, { recursive: true, force: true })
}
