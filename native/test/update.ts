// Updates: asked for, never assumed, and only with the right signature. Everything comes from a
// server on this computer, with a key made for the test.
// First: zig build install node -Dtesting=true
//        zig build install -Dtesting=true -Dversion=0.2.0 -p <folder>
// Then: node native/test/update.ts <folder> [folder for pictures]
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { generateKeyPairSync, randomBytes } from 'node:crypto'
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { list } from '../../tools/release.ts'
import { Window, until } from './drive.ts'

const [, , next, shots] = process.argv
if (!next) throw new Error('Say where version 0.2.0 is.')
if (shots) mkdirSync(shots, { recursive: true })
const dir = mkdtempSync(join(tmpdir(), 'quikk-update-'))
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.picture(join(shots, name)) }
const pause = (ms: number) => new Promise((r) => setTimeout(r, ms))
const pair = () => {
  const p = generateKeyPairSync('ed25519')
  return { pem: p.privateKey.export({ type: 'pkcs8', format: 'pem' }) as string, hex: (p.publicKey.export({ type: 'spki', format: 'der' }) as Buffer).subarray(-32).toString('hex') }
}
const [ours, theirs] = [pair(), pair()]

const files = new Map<string, Buffer | string>()
const asked: string[] = []
const server = createServer((q, r) => {
  asked.push(q.url!)
  const f = files.get(q.url!)
  r.writeHead(f ? 200 : 404).end(f ?? 'nothing')
})
await new Promise<void>((done) => server.listen(0, '127.0.0.1', done))
const base = `http://127.0.0.1:${(server.address() as { port: number }).port}`

const asset = `Quikk-macos-${process.arch === 'arm64' ? 'aarch64' : 'x86_64'}.zip`
/** A bundle, zipped the way a release is. */
const zip = (name: string, change: (app: string) => void = () => {}) => {
  const folder = join(dir, `make-${name}`)
  cpSync(join(next, 'QuikkTest.app'), join(folder, 'Quikk.app'), { recursive: true })
  change(join(folder, 'Quikk.app'))
  execFileSync('ditto', ['-c', '-k', '--keepParent', join(folder, 'Quikk.app'), join(folder, 'out.zip')])
  return readFileSync(join(folder, 'out.zip'))
}
const good = zip('good')
const script = (text: string) => (app: string) => {
  writeFileSync(join(app, 'Contents/MacOS/Quikk'), text)
  chmodSync(join(app, 'Contents/MacOS/Quikk'), 0o755)
}

const open = (name: string, news = '/release.txt') => {
  const app = join(dir, name, 'Quikk.app')
  cpSync(fileURLToPath(new URL('../../zig-out/QuikkTest.app', import.meta.url)), app, { recursive: true })
  // A shell in front keeps the input open while one version hands over to the next.
  const start = join(dir, name, 'data.sh')
  writeFileSync(start, `#!/bin/sh\n"${app}/Contents/MacOS/Quikk"\nsleep 60\n`, { mode: 0o755 })
  return new Window(name, start, { QUIKK_DATA: join(dir, name, 'data'), QUIKK_UPDATE_KEY: ours.hex, QUIKK_NEWS_URL: base + news, QUIKK_FILES_URL: `${base}/files/` })
}
const installed = (name: string) => execFileSync(join(dir, name, 'Quikk.app/Contents/MacOS/Quikk'), ['--version'], { encoding: 'utf8' }).trim()
const name = async (w: Window, as: string) => {
  await until(`${as} opens Quikk`, () => w.has('Username'))
  await w.type(as); await w.click('Continue')
}
const windows: Window[] = []
let relay: ReturnType<typeof spawn> | undefined
try {
  const a = open('ana'); windows.push(a)
  await name(a, 'Ana')
  check('it asks once there is a name', (await a.sees('Keep Quikk up to date?')) && (await a.has('Turn on')) && (await a.has('Not now')))
  await picture(a, '1-ask')
  await pause(1500)
  check('and does nothing before there is an answer', asked.length === 0)
  await a.key('cancelOperation:')
  a.child.stdin!.end(); await pause(300); a.child.kill(); a.open()
  await until('Ana opens Quikk again', () => a.has('Settings'))
  await pause(1500)
  check('closing the question means no, and it is not asked again', !(await a.sees('Keep Quikk up to date?')) && asked.length === 0)
  await a.click('Settings'); await a.click('Updates')
  await picture(a, '2-off')
  check('nothing was installed', (await a.sees(`You have version ${installed('ana').slice(6)}.`)) && asked.length === 0)

  // Everything that must not be installed.
  const old = installed('ana')
  const refused = async (what: string, news: string, bytes: Buffer, says: string) => {
    files.set('/release.txt', news); files.set(`/files/0.2.0/${asset}`, bytes)
    await (await a.has('Check now') ? a.click('Check now') : a.click('By itself'))
    await until(what, () => a.sees(says))
    check('  and the old one stays', installed('ana') === old && readdirSync(join(dir, 'ana')).sort().join() === 'Quikk.app,data,data.sh')
  }
  const real = list('0.2.0', [{ name: asset, bytes: good }], ours.pem)
  await refused('news signed by somebody else is refused', list('0.2.0', [{ name: asset, bytes: good }], theirs.pem), good, 'did not match its signature')
  await picture(a, '3-refused')
  await refused('changed news is refused', real.replace('0.2.0', '0.3.0'), good, 'did not match its signature')
  await refused('no news at all is only said', '', good, 'GitHub could not be reached')
  const damaged = Buffer.from(good); damaged[damaged.length >> 1]! ^= 1
  await refused('a damaged file is refused', real, damaged, 'did not match its signature')
  await refused('and one that is cut short', real, good.subarray(0, good.length - 100), 'did not match its signature')
  await refused('and one that is too long', real, Buffer.concat([good, randomBytes(100)]), 'did not match its signature')
  // The newest news counts, so the next ones have newer versions.
  const broken = zip('broken', script('#!/bin/sh\nexit 1\n'))
  files.set(`/files/0.2.1/${asset}`, broken)
  await refused('a program that does not start is refused', list('0.2.1', [{ name: asset, bytes: broken }], ours.pem), good, 'does not start on this computer')
  const lying = zip('lying', script('#!/bin/sh\necho quikk 9.9.9\n'))
  files.set(`/files/0.2.2/${asset}`, lying)
  await refused('and one that is another version', list('0.2.2', [{ name: asset, bytes: lying }], ours.pem), good, 'does not start on this computer')
  await refused('and one that is for other computers', list('0.2.3', [{ name: 'Quikk-other.zip', bytes: good }], ours.pem), good, 'no new version for this kind of computer')

  // A good one.
  files.set('/release.txt', real); files.set(`/files/0.2.0/${asset}`, good)
  const b = open('ben'); windows.push(b)
  await name(b, 'Ben')
  await b.click('Turn on')
  await b.click('Settings'); await b.click('Updates')
  await until('Ben gets the new version', () => b.sees('Version 0.2.0 is installed'))
  await picture(b, '4-ready')
  check('it is in place, with nothing left over', installed('ben') === 'quikk 0.2.0' && readdirSync(join(dir, 'ben')).sort().join() === 'Quikk.app,data,data.sh')
  check('and signed', spawnSync('codesign', ['--verify', '--deep', join(dir, 'ben', 'Quikk.app')]).status === 0)
  check('the running one is still the old one', !(await b.sees('You have version 0.2.0.')))
  // The new one takes over the input and output, so the test can go on with it.
  b.child.stdin!.write('click Restart now\n')
  await pause(2500)
  await until('it restarts into the new version', () => b.has('Settings'))
  await b.click('Settings'); await b.click('Updates')
  check('which says so', await b.sees('You have version 0.2.0.'))
  await until('and is up to date', () => b.sees('This is the newest version.'))
  check('with everything still there', (await b.sees('Ben')) && !(await b.sees('Keep Quikk up to date?')))

  // News travels between people, without GitHub.
  relay = spawn(fileURLToPath(new URL('../../zig-out/bin/quikk-node-test', import.meta.url)), [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'], env: { ...process.env, QUIKK_UPDATE_KEY: ours.hex } })
  const port = await new Promise<number>((done) => {
    let text = ''
    relay!.stdout!.setEncoding('utf8').on('data', (d: string) => {
      const found = /"port":(\d+)/.exec((text += d))
      if (found) done(Number(found[1]))
    })
    relay!.stdin!.write('state {}\n')
  })
  const c = open('cem', '/nothing-here'); windows.push(c)
  await name(c, 'Cem'); await c.click('Turn on')
  const d = open('dua', '/nothing-here'); windows.push(d)
  await name(d, 'Dua'); await d.click('Not now')
  const connect = async (w: Window) => {
    if (!(await w.has('Relays'))) await w.click('Settings')
    await w.click('Relays'); await w.click('Add a relay (optional)'); await w.type(`127.0.0.1:${port}`); await w.click('Add relay')
    await until(`${w.name} is connected`, () => w.sees('and 1 relay.'))
    await w.click('Updates')
  }
  await connect(c); await connect(d)
  await until('nobody has heard anything yet', async () => (await c.sees('GitHub could not be reached')) && !(await d.sees('is out')))
  const last = zip('last')
  files.set('/release.txt', list('0.3.0', [{ name: asset, bytes: last }], ours.pem))
  files.set(`/files/0.3.0/${asset}`, last)
  await connect(a)
  const from = asked.length
  await a.click('Check now')
  await until('Dua hears of it through the relay', () => d.sees('Version 0.3.0 is out.'))
  await picture(d, '5-out')
  await until('and Cem fetches it', async () => asked.slice(from).filter((x) => x === `/files/0.3.0/${asset}`).length === 2)
  check('but nobody else does', installed('dua') === old && !existsSync(join(dir, 'dua', '.quikk-update')))
  const e = open('eli', '/nothing-here'); windows.push(e)
  await name(e, 'Eli'); await e.click('Not now'); await connect(e)
  await until('somebody who comes later hears it from the relay', () => e.sees('Version 0.3.0 is out.'))
} finally {
  for (const w of windows) { w.child.stdin?.end(); w.child.kill() }
  relay?.kill()
  server.close(); server.closeAllConnections()
  await pause(300)
  rmSync(dir, { recursive: true, force: true })
}
