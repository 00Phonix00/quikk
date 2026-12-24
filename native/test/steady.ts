// Checks from outside, as a relay or a network sees it, that a call looks the same whether
// somebody talks, is muted, or does not hold the key to talk.
// First: zig build install node -Dtesting=true
// Then: node native/test/steady.ts
import { mkdtempSync, rmSync } from 'node:fs'
import { connect, createServer, type AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-steady-'))
const relay = spawn(fileURLToPath(new URL('../../zig-out/bin/quikk-node-test', import.meta.url)), [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'] })
const port = await new Promise<number>((done) => {
  let text = ''
  relay.stdout.setEncoding('utf8').on('data', (d: string) => {
    const found = /"port":(\d+)/.exec((text += d))
    if (found) done(Number(found[1]))
  })
  relay.stdin.write('state {}\n')
})
// Stands between Ana and the relay, and notes what she sends.
let seen: { at: number; size: number }[] = []
const tap = createServer((from) => {
  const to = connect(port, '127.0.0.1')
  from.setNoDelay(); to.setNoDelay()
  from.on('data', (d) => { seen.push({ at: performance.now(), size: d.length }); to.write(d) })
  to.on('data', (d) => from.write(d))
  for (const [x, y] of [[from, to], [to, from]] as const) x.on('close', () => y.destroy()).on('error', () => y.destroy())
})
await new Promise<void>((done) => tap.listen(0, '127.0.0.1', done))
const [a, b] = ['ana', 'ben'].map((n) => new Window(n, root, { QUIKK_DATA: join(dir, n) })) as [Window, Window]
try {
  await Promise.all(([[a, 'Ana', (tap.address() as AddressInfo).port], [b, 'Ben', port]] as const).map(async ([w, name, p]) => {
    await until(`${name} opens Quikk`, () => w.has('Username'))
    await w.type(name); await w.click('Continue')
    await w.click('Settings'); await w.click('Relays'); await w.click('Add a relay (optional)'); await w.type(`127.0.0.1:${p}`); await w.click('Add relay')
    await until('a relay is connected', () => w.sees('and 1 relay.'))
    await w.key('cancelOperation:')
    await until('relaying is offered', () => w.has('No thanks'))
    await w.click('No thanks')
  }))
  await a.click('Create a server'); await a.type('Night Shift'); await a.click('Create server')
  await until('the server opens', () => a.sees('#general'))
  await a.click('Invite people')
  const invite = (await a.screen()).text.split('\n').find((l) => l.startsWith('quikk:'))!
  await a.key('cancelOperation:')
  await b.click('Create a server'); await b.click('Or join one with a code'); await b.type(invite); await b.click('Join server')
  await until('Ben is in', () => b.sees('#general'))
  await a.click('Lounge'); await b.click('Lounge')
  await until('both hear each other', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))

  const measure = async (what: string) => {
    // What changing it takes should not count.
    await new Promise((r) => setTimeout(r, 1500))
    seen = []
    const began = performance.now()
    await new Promise((r) => setTimeout(r, 4000))
    const took = (performance.now() - began) / 1000
    const got = seen
    const gaps = got.slice(1).map((s, i) => s.at - got[i]!.at).sort((x, y) => x - y)
    const usual = [...got.reduce((m, s) => m.set(s.size, (m.get(s.size) ?? 0) + 1), new Map<number, number>())].sort((x, y) => y[1] - x[1])[0]!
    const out = { rate: got.reduce((n, s) => n + s.size, 0) / took, size: usual[0], sends: got.length / took }
    console.log(`    ${what}: ${(out.rate / 1000).toFixed(2)} kB/s, ${out.sends.toFixed(1)} a second, mostly ${out.size} bytes, gaps ${gaps[Math.floor(gaps.length * 0.05)]?.toFixed(1)} to ${gaps[Math.floor(gaps.length * 0.95)]?.toFixed(1)} ms`)
    return out
  }
  const talking = await measure('talking')
  const same = (what: string, x: typeof talking) => {
    if (x.size !== talking.size || Math.abs(x.rate / talking.rate - 1) > 0.05) throw new Error(`Failed: ${what} looks different from outside`)
    console.log(`ok  ${what} looks like talking`)
  }
  await a.click('Mute')
  await until('Ben sees that Ana is muted', () => b.has('Ana in voice, muted'))
  same('being muted', await measure('muted'))
  await a.click('Unmute')
  await until('Ben hears her again', () => b.has('Ana in voice, speaking'))
  await a.click('Settings'); await a.click('Sounds')
  await a.send('point 700 500'); await a.send('wheel -2000')
  await a.click('While you hold F8'); await a.key('cancelOperation:')
  await until('Ben does not take silence for talking', () => b.has('Ana in voice'), 5)
  same('not holding the key', await measure('key up'))
  console.log('All good.')
} finally {
  relay.kill(); tap.close()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
