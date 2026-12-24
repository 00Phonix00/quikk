// Selecting text with the mouse, code in colour, and the window of a call, in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/look.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-look-'))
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

  // ---------------------------------------------------------------- selecting
  await say(a, 'hello **brave** new world')
  await until('it is sent', () => a.sees('hello **brave** new world'))
  const face = await where(a, 'Profile of Ana')
  const x = face.x + 52
  const first = face.y + 21.75 + 11
  await point(a, x + 1, first); await a.send('press 1'); await point(a, x + 700, first); await a.send('release')
  check('a drag selects what people see', (await copied(a)) === 'hello brave new world')
  await picture(a, '1-selected')
  await point(a, x + 700, first); await a.send('press 1'); await point(a, x - 40, first); await a.send('release')
  check('backwards too', (await copied(a)) === 'hello brave new world')
  await point(a, x + 50, first); await a.send('press 2'); await a.send('release')
  check('two clicks take a word', (await copied(a)) === 'brave')
  await a.send('press 3'); await a.send('release')
  check('three take the message', (await copied(a)) === 'hello brave new world')
  await a.type('draft')
  await a.key('selectAll:')
  check('the box one writes in comes first', (await copied(a)) === 'draft')
  await a.key('deleteBackward:')

  await say(a, 'second 🎉 line\nand third')
  await until('it is sent', () => a.sees('and third'))
  const top = await where(a, 'Profile of Ana')
  await point(a, x + 1, top.y + 33); await a.send('press 1'); await point(a, x + 700, top.y + 33 + 21.75 * 2 + 4); await a.send('release')
  check('a drag goes over several messages', (await copied(a)) === 'hello brave new world\nsecond 🎉 line\nand third')
  await a.click('Members'); await a.click('Members')
  await a.send('copied')
  await point(a, x + 1, top.y + 33); await a.send('press 1'); await a.send('release')
  await a.key('copy:')
  check('a click alone selects nothing', (await copied(a)).startsWith('hello brave'))

  const his = await where(b, 'Profile of Ana')
  const third = his.y + 21.75 * 3 + 15
  await point(b, his.x + 60, third); await b.send('press 3'); await b.send('release')
  check('others can select it as well', (await copied(b)) === 'second 🎉 line\nand third')
  await point(a, x + 20, top.y + 21.75 * 3 + 15)
  await a.click('Delete'); await a.click('Delete message')
  await until('it is deleted', async () => !(await b.sees('and third')))
  await b.key('copy:')
  check('and what was selected with it', !(await b.sees('and third')))

  await say(a, '👍👎❤️🔥😂🎉👀🙏😀😊😉😍 our own')
  await say(a, '🦄🥑🇫🇷🧀🎂 from the system')
  await until('emoji arrive', () => b.sees('from the system'))
  await picture(b, '2-emoji')

  // ---------------------------------------------------------------- code
  await say(a, 'look:\n```py\n@cache\ndef greet(name: str) -> str:\n    """Says hello."""\n    # nobody is left out\n    if name is None:\n        return "hello, you"\n    return f"hello, {name}" * 2\n```')
  await say(a, '```rust\nfn main() {\n    let x: Option<&\'static str> = Some("hi"); // here\n    println!("{:?} {}", x, 0xFF);\n}\n```')
  await say(a, '```json\n{ "name": "quikk", "stars": 42, "good": true }\n```')
  await until('Ben gets the code', () => b.sees('"stars": 42'))
  await picture(b, '2-code')
  await b.click('Settings'); await b.click('Appearance').catch(() => {}); await b.click('Light').catch(() => {}); await b.key('cancelOperation:')
  await picture(b, '3-code-light')

  // ---------------------------------------------------------------- the call
  await a.click('Lounge')
  await until('Ana is in voice', () => a.has('Leave voice'))
  await picture(a, '4-alone')
  await b.click('Lounge')
  await until('both hear each other', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))
  await a.click('Mute')
  await picture(a, '5-both')
  await a.click('Share your screen')
  await until('Ben can watch', () => b.has("Watch Ana's screen"))
  await picture(b, '6-live')
  await b.click("Watch Ana's screen")
  await until('and sees it', async () => (await b.has('Stop watching')) && !(await b.sees("Waiting for Ana's screen")))
  await new Promise((r) => setTimeout(r, 500))
  await picture(b, '7-watching')
  await b.click('Full screen')
  check('full screen hides the rest', !(await b.has('Settings')) && (await b.has('Leave full screen')))
  await picture(b, '8-full')
  await b.key('cancelOperation:')
  check('escape brings it back', await b.has('Settings'))
  await b.click('Full screen')
  await a.click('Stop sharing')
  await until('it ends for Ben too', async () => !(await b.has('Stop watching')))
  check('who watched can still leave full screen', await b.has('Leave full screen'))
  await b.click('Leave voice')
  check('leaving a full call brings the window back', (await b.has('Settings')) && !(await b.has('Leave full screen')))
  check('and joining is offered', await b.has('Join voice'))
  await a.send('size 760 480')
  check('a small window still has every control', (await a.has('Leave voice')) && (await a.has('Share your screen')) && (await a.has('Full screen')))
  await picture(a, '9-small')
  console.log('All good.')
} finally {
  relay.kill()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
