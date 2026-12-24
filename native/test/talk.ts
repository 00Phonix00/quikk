// Who is typing, copying code, and calls: who is muted and how loud everybody is, in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/talk.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-talk-'))
const shots = process.argv[2]
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.send(`picture ${join(shots, name)}.bmp`) }
const where = (w: Window, name: string) => w.send<{ x: number; y: number; w: number; h: number }>(`where ${name}`)
const point = (w: Window, x: number, y: number) => w.send(`point ${x} ${y}`)
const copied = async (w: Window) => { await w.key('copy:'); return (await w.send<{ text: string }>('copied')).text }
const say = async (w: Window, text: string) => {
  // Each line is typed by itself, because a new one would end the command.
  const lines = text.split('\n')
  for (const [i, line] of lines.entries()) {
    if (i) await w.key('shift+insertNewline:')
    if (line) await w.type(line)
  }
  await w.key('insertNewline:')
}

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

  // ---------------------------------------------------------------- typing
  await a.type('thinking')
  await until('Ben sees Ana typing', () => b.sees('Ana is typing…'))
  await picture(b, '1-typing')
  check('Ana does not see herself', !(await a.sees('is typing…')))
  await a.key('insertNewline:')
  await until('it ends when she sends it', async () => (await b.sees('thinking')) && !(await b.sees('is typing…')))
  await a.type('never mind')
  await until('and starts again', () => b.sees('Ana is typing…'))
  await a.key('selectAll:'); await a.key('deleteBackward:')
  await until('and ends by itself', async () => !(await b.sees('is typing…')), 9)

  // ---------------------------------------------------------------- copying code
  await say(a, '```make\nall:\n    build it\n```')
  await until('Ben gets code', () => b.has('Copy code'))
  await b.click('Copy code')
  check('one click copies all of it', (await b.send<{ text: string }>('copied')).text === 'all:\n    build it')
  check('and says so', await b.has('Copied'))
  await picture(b, '2-copied')

  // ---------------------------------------------------------------- calls
  await a.click('Lounge'); await b.click('Lounge')
  await until('both hear each other', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))
  await a.click('Mute')
  await until('Ben sees that Ana is muted', () => b.has('Ana in voice, muted'))
  await a.click('Deafen')
  await until('or hears nothing', () => b.has('Ana in voice, deafened'))
  await picture(b, '3-muted')
  await a.click('Undeafen')
  await until('or is back', () => b.has('Ana in voice, speaking'))

  await b.click('Ana in voice, speaking')
  check('a card has a volume', (await b.sees('Volume in calls')) && (await b.sees('100%')))
  const bar = await where(b, 'Their volume')
  await point(b, bar.x + bar.w - 1, bar.y + 10); await b.send('press 1'); await b.send('release')
  check('it goes up to twice as loud', await b.sees('200%'))
  await point(b, bar.x + 1, bar.y + 10); await b.send('press 1'); await point(b, bar.x + bar.w / 4 + 3, bar.y + 10); await b.send('release')
  check('and can be dragged', await b.sees('50%'))
  await picture(b, '4-volume')
  await b.key('cancelOperation:')
  await b.click('Ana, in voice')
  check('and is remembered', await b.sees('50%'))
  await b.key('cancelOperation:')

  // ---------------------------------------------------------------- holding a key to talk
  await b.click('Settings'); await b.click('Sounds')
  check('there is a default for devices', (await b.screen()).names.filter((n) => n === 'Same as the system').length === 2)
  await picture(b, '5-sounds')
  await b.send('point 700 500'); await b.send('wheel -2000')
  await b.click('While you hold F8')
  await picture(b, '6-talk')
  await b.key('cancelOperation:')
  await until('nobody hears Ben now', () => a.has('Ben in voice'), 5)
  await b.send('hold f8')
  await until('until he holds the key', () => a.has('Ben in voice, speaking'), 5)
  await b.send('letgo f8')
  await until('and lets go', () => a.has('Ben in voice'), 5)

  // ---------------------------------------------------------------- notifications
  const shown = async () => (await b.send<{ shown: string[] }>('notices')).shown
  await a.click('general')
  await shown()
  await say(a, 'you are **here**')
  await until('the message arrives', () => b.has('general'))
  await new Promise((r) => setTimeout(r, 1700))
  check('nothing is shown while Quikk is in front', (await shown()).length === 0)
  await b.send('focus off')
  await say(a, 'and now **you** are not')
  let got: string[] = []
  await until('it is shown when it is not', async () => (got = got.concat(await shown())).length > 0)
  check('with who, where and what', got[0] === 'Ana in #general: and now you are not')
  await b.click('Settings'); await b.click('Sounds'); await b.click('Name only')
  await new Promise((r) => setTimeout(r, 1700))
  await say(a, 'a secret')
  got = []
  await until('it can leave out the message', async () => (got = got.concat(await shown())).length > 0)
  check('and then does', got[0] === 'Ana in #general: New message')
  await b.click('None')
  await new Promise((r) => setTimeout(r, 1700))
  await say(a, 'nobody is told')
  await new Promise((r) => setTimeout(r, 500))
  check('or stay away', (await shown()).length === 0)
  console.log('All good.')
} finally {
  relay.kill()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
