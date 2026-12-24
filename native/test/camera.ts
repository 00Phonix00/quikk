// Cameras and the sound of a shared screen in a call, in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/camera.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-camera-'))
const shots = process.argv[2]
const picture = async (w: Window, name: string) => { if (shots) await w.send(`picture ${join(shots, name)}.bmp`) }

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
  await Promise.all(([[a, 'Ana'], [b, 'Ben']] as const).map(async ([w, name]) => {
    await until(`${name} opens Quikk`, () => w.has('Username'))
    await w.type(name); await w.click('Continue')
    await w.click('Settings'); await w.click('Relays'); await w.click('Add a relay (optional)'); await w.type(`127.0.0.1:${port}`); await w.click('Add relay')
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
  await until('both are in the call', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))

  await a.click('Turn on camera')
  await until('Ana sees herself', () => a.has("Your camera"))
  await until('Ben sees Ana', () => b.has("Ana's camera"))
  await picture(b, '1-one')
  await b.click('Turn on camera')
  await until('and Ana sees Ben', () => a.has("Ben's camera"))
  await picture(a, '2-both')

  await a.click('Share your screen')
  await until('Ana shares too', () => b.has("Watch Ana's screen"))
  await picture(b, '3-offer')
  await b.click("Watch Ana's screen")
  // The buttons move once the first picture is there.
  await until('Ben sees it', async () => (await b.has('Stop watching')) && !(await b.sees("Waiting for Ana's screen")))
  await until('and hears her computer', () => b.has('Mute sound'))
  await picture(b, '4-screen')
  await b.click('Mute sound')
  await until('and can mute that alone', async () => (await b.has('Unmute sound')) && (await b.has('Ana in voice, speaking')))
  await b.click('Unmute sound')

  await b.click('general')
  await b.click('Lounge')
  await until('cameras are back after looking elsewhere', () => b.has("Ana's camera"))
  await a.click('Turn off camera')
  await until('turning it off is seen', async () => !(await b.has("Ana's camera")) && !(await a.has('Your camera')))
  await b.click('Leave voice')
  await until('leaving turns off the camera', async () => !(await a.has("Ben's camera")))
  await b.click('Join voice')
  await until('and it stays off', async () => (await b.has('Turn on camera')) && (await a.has('Ben in voice, speaking')))
  console.log('All good.')
} finally {
  relay.kill()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
