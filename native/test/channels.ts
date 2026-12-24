// Renaming, slowing down and deleting channels, in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/channels.ts [folder for pictures]
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const binary = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const dir = mkdtempSync(join(tmpdir(), 'quikk-channels-'))
const shots = process.argv[2]
if (shots) mkdirSync(shots, { recursive: true })
const open = (name: string) => new Window(name, binary, { QUIKK_DATA: join(dir, name) })
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.picture(join(shots, name)) }
const menu = (w: Window, name: string) => w.send(`menu ${name}`)
const say = async (w: Window, text: string) => { await w.type(text); await w.key('insertNewline:') }
const pause = (ms: number) => new Promise((r) => setTimeout(r, ms))
const lines = async (w: Window) => (await w.screen()).text.split('\n')

const relay = spawn(fileURLToPath(new URL('../../zig-out/bin/quikk-node-test', import.meta.url)), [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'] })
const port = await new Promise<number>((done) => {
  let text = ''
  relay.stdout.setEncoding('utf8').on('data', (d: string) => {
    const found = /"port":(\d+)/.exec((text += d))
    if (found) done(Number(found[1]))
  })
  relay.stdin.write('state {}\n')
})
const a = open('ana')
const b = open('ben')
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
  await a.click('Create a channel in Text'); await a.type('memes'); await a.click('Create channel')
  await say(a, 'first meme')
  await a.click('Invite people')
  const code = (await lines(a)).find((l) => l.startsWith('quikk:'))!
  await a.key('cancelOperation:')
  await b.click('Create a server'); await b.click('Or join one with a code'); await b.type(code); await b.click('Join server')
  await until('Ben sees both channels', async () => (await b.has('general')) && (await b.has('memes')))

  await menu(b, 'memes')
  check('others can change nothing', (await b.has('Mark as read')) && !(await b.has('Edit channel')) && !(await b.has('Delete channel')))
  await b.key('cancelOperation:')

  await menu(a, 'memes')
  await picture(a, '1-menu')
  await a.click('Edit channel')
  await a.key('selectAll:'); await a.type('Fine Art')
  check('it says what the name becomes', await a.sees('It will be called #fine-art.'))
  await a.click('10 seconds')
  await picture(a, '2-edit')
  await a.click('Save')
  await until('Ben sees the new name', async () => (await b.has('fine-art')) && !(await b.has('memes')))
  await b.click('fine-art')
  check('with its messages', await b.sees('first meme'))
  check('and the cooldown', await b.sees('One message every 10 seconds'))

  await say(b, 'one')
  await until('Ana reads it', () => a.sees('one'))
  await say(b, 'two')
  check('Ben has to wait', (await b.screen()).field === 'two' && (await b.has('You can write again soon')))
  check('and sees for how long', (await lines(b)).some((l) => /^(\d|10)s$/.test(l)))
  await picture(b, '3-wait')
  await b.click('general'); await b.type('x'); await b.key('insertNewline:')
  check('other channels are not slowed down', (await b.screen()).field === '')
  await b.click('fine-art')
  await say(a, 'quick'); await say(a, 'quicker')
  await until('the owner does not wait', async () => (await b.sees('quicker')) && !(await a.has('You can write again soon')))
  await until('the wait ends', async () => !(await b.has('You can write again soon')))
  await b.key('insertNewline:')
  await until('and it is sent', () => a.sees('two'))

  await menu(a, 'fine-art'); await a.click('Edit channel')
  check('the window remembers', (await a.screen()).field === 'fine-art')
  await a.click('Off'); await a.click('Save')
  await until('it can be turned off', async () => !(await b.sees('One message every')))
  await say(b, 'three'); await say(b, 'four')
  await until('and Ben is fast again', () => a.sees('four'))

  await menu(a, 'fine-art'); await a.click('Delete channel')
  check('deleting asks first', await a.sees('Delete #fine-art?'))
  await picture(a, '4-delete')
  await a.click('Cancel')
  check('and can be cancelled', await a.has('fine-art'))
  await menu(a, 'fine-art'); await a.click('Delete channel'); await a.click('Delete channel')
  check('it is gone', !(await a.has('fine-art')) && (await a.sees('Message #general')))
  await until('for Ben too, who lands in another channel', async () => !(await b.has('fine-art')) && (await b.sees('Message #general')))

  await b.click('Lounge')
  await until('Ben is in voice', () => b.has('Leave voice'))
  await menu(a, 'Lounge'); await a.click('Edit channel')
  check('voice has no cooldown', !(await a.sees('Cooldown')))
  await a.key('selectAll:'); await a.type('Quiet Room'); await a.click('Save')
  await until('voice can be renamed', () => b.has('Quiet Room'))
  await menu(a, 'Quiet Room'); await a.click('Delete channel'); await a.click('Delete channel')
  await until('and deleted, which ends the call', async () => !(await b.has('Leave voice')) && !(await b.has('Quiet Room')))
  await menu(a, 'general'); await a.click('Delete channel'); await a.click('Delete channel')
  await until('without channels it says so', async () => (await a.sees('No channels')) && (await b.sees('No channels')))
  await a.click('Create a channel in Text'); await a.type('fresh start'); await a.click('Create channel')
  await until('and a new one works', () => b.has('fresh-start'))
  await b.close(); b.open()
  await until('Ben still sees it that way later', async () => (await b.has('Night Shift')))
  await b.click('Night Shift')
  check('after opening Quikk again', (await b.has('fresh-start')) && !(await b.has('general')) && !(await b.has('Quiet Room')))
  await pause(0)
} finally {
  a.child.kill(); b.child.kill(); relay.kill()
  rmSync(dir, { recursive: true, force: true })
}
