// Pictures and files in messages, from one window to another, also when one of them is away.
// First: zig build install node -Dtesting=true
// Then: node native/test/files.ts [folder for pictures]
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { randomBytes } from 'node:crypto'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-files-'))
const shots = process.argv[2]
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.send(`picture ${join(shots, name)}.bmp`) }
const kept = (who: string) => { try { return readdirSync(join(dir, who, 'files')).filter((f) => !f.includes('.')).length } catch { return 0 } }
const weight = (folder: string): number => readdirSync(folder, { withFileTypes: true }).reduce((n, f) => n + (f.isDirectory() ? weight(join(folder, f.name)) : statSync(join(folder, f.name)).size), 0)

/** A picture as a file: colours that change slowly, with a sharp square in it. */
const bmp = (w: number, h: number) => {
  const out = Buffer.alloc(54 + w * h * 4)
  out.write('BM'); out.writeUInt32LE(out.length, 2); out[10] = 54; out[14] = 40
  out.writeInt32LE(w, 18); out.writeInt32LE(-h, 22); out[26] = 1; out[28] = 32
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const inside = x > w / 4 && x < w / 2 && y > h / 4 && y < h / 2
    out.set(inside ? [255, 255, 255, 255] : [(x * 255) / w, (y * 255) / h, 120, 255], 54 + (y * w + x) * 4)
  }
  return out
}
const [photo, notes, big, huge] = ['holiday.bmp', 'notes.bin', 'big.bin', 'huge.bin'].map((n) => join(dir, n)) as [string, string, string, string]
writeFileSync(photo, bmp(1600, 900))
const bytes = randomBytes(300_000), many = randomBytes(6_000_000)
writeFileSync(notes, bytes); writeFileSync(big, many); writeFileSync(huge, Buffer.alloc(26 << 20))

const relay = spawn(fileURLToPath(new URL('../../zig-out/bin/quikk-node-test', import.meta.url)), [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'] })
const port = await new Promise<number>((done) => {
  let text = ''
  relay.stdout.setEncoding('utf8').on('data', (d: string) => {
    const found = /"port":(\d+)/.exec((text += d))
    if (found) done(Number(found[1]))
  })
  relay.stdin.write('state {}\n')
})
const [a, b] = ['ana', 'ben'].map((n) => new Window(n, root, { QUIKK_DATA: join(dir, n) })) as [Window, Window]
try {
  for (const [w, name] of [[a, 'Ana'], [b, 'Ben']] as const) {
    await until(`${name} opens Quikk`, () => w.has('Username'))
    await w.type(name); await w.click('Continue')
    await w.click('Settings'); await w.click('Relays'); await w.click('Add a relay (optional)'); await w.type(`127.0.0.1:${port}`); await w.click('Add relay')
    await until('a relay is connected', () => w.sees('and 1 relay.'))
    await w.key('cancelOperation:')
  }
  await until('relaying is offered', async () => (await a.has('No thanks')) && (await b.has('No thanks')))
  await a.click('No thanks'); await b.click('No thanks')
  await a.click('Create a server'); await a.type('Night Shift'); await a.click('Create server')
  await until('the server opens', () => a.sees('#general'))
  await a.click('Invite people')
  const invite = (await a.screen()).text.split('\n').find((l) => l.startsWith('quikk:'))!
  await a.key('cancelOperation:')
  await b.click('Create a server'); await b.click('Or join one with a code'); await b.type(invite); await b.click('Join server')
  await until('Ben is in', () => b.sees('#general'))

  // ---------------------------------------------------------------- both online
  const before = weight(join(dir, 'relay'))
  await a.send(`drop ${photo}`)
  check('a picture waits above the message box', await a.has('Remove holiday.png'))
  await a.send(`pick ${notes}`); await a.click('Attach a file')
  check('and so does a file', await a.has('Remove notes.bin'))
  await picture(a, '7-tray')
  await a.send(`drop ${huge}`)
  check('one that is too large does not', (await a.sees('huge.bin is too large. Files can be up to 25 MB.')) && !(await a.has('Remove huge.bin')))
  await a.click('Dismiss')
  await a.type('look at **this**'); await a.key('insertNewline:')
  check('the box is empty again', !(await a.has('Remove notes.bin')))
  await until('Ben gets the picture', () => b.has('Picture: holiday.png'))
  await until('and the file', () => b.has('Save notes.bin'))
  await picture(b, '8-files')
  const saved = join(dir, 'saved')
  await b.send(`pick ${saved}`); await b.click('Save notes.bin')
  check('which is the same file', readFileSync(saved).equals(bytes))
  await b.click('Picture: holiday.png')
  check('the picture opens', await b.has('Save picture'))
  await picture(b, '9-viewer')
  await b.send(`pick ${saved}.png`); await b.click('Save picture')
  check('and is saved as a PNG', readFileSync(`${saved}.png`).subarray(1, 4).toString() === 'PNG')
  if (shots) writeFileSync(join(shots, 'saved.png'), readFileSync(`${saved}.png`))
  await b.key('cancelOperation:')
  check('nothing readable is on the disk', !readdirSync(join(dir, 'ben', 'files')).some((f) => readFileSync(join(dir, 'ben', 'files', f)).includes(bytes.subarray(0, 64))))

  // ---------------------------------------------------------------- one of them away
  await a.send('menu Profile of Ana'); await a.key('cancelOperation:')
  await a.send('hover Ben'); await a.send('menu Ben'); await a.click('Message')
  await until('Ana writes to Ben', () => a.has('Message @Ben').then(async (x) => x || (await a.sees('This is the start of your messages'))))
  await b.close()
  await until('Ben is away', async () => !(await a.sees('Online — 2')), 15)
  await a.send(`drop ${big}`); await a.key('insertNewline:')
  await until('Ana sees that it waits', () => a.sees('Goes out when Ben is online'), 40)
  await picture(a, '10-waits')
  await a.send('screen')
  b.open()
  await until('Ben is back', () => b.has('Settings'))
  await until('and gets it', async () => kept('ben') === 3, 60)
  await until('Ana sees that it went out', async () => !(await a.sees('Goes out when Ben is online')))
  const grown = weight(join(dir, 'relay')) - before
  check(`the relay kept nothing of it (${grown} bytes more)`, grown < 100_000)

  // ---------------------------------------------------------------- deleting
  await a.click('Night Shift'); await a.click('general')
  await a.send('menu Picture: holiday.png'); await a.click('Delete'); await a.click('Delete message')
  await until('deleting the message deletes the files', async () => kept('ana') === 1 && kept('ben') === 1)
  console.log('All good.')
} finally {
  relay.kill()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
