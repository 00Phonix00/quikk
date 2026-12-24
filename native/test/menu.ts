// The menu behind the other mouse button, removing people, profile pictures and shared screens,
// in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/menu.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const photo = '/Library/User Pictures/Animals/Eagle.heic'
const dir = mkdtempSync(join(tmpdir(), 'quikk-menu-'))
const shots = process.argv[2]
const open = (name: string) => new Window(name, root, { QUIKK_DATA: join(dir, name) })
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.picture(join(shots, name)) }
const code = async (w: Window) => (await w.screen()).text.split('\n').find((l) => l.startsWith('quikk:'))!
const heard = async (w: Window) => (await w.send<{ played: string[] }>('sounds')).played.join(' ')
const menu = (w: Window, name: string) => w.send(`menu ${name}`)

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
const join_ = async (invite: string) => {
  await b.click('Create a server'); await b.click('Or join one with a code'); await b.type(invite); await b.click('Join server')
}
try {
  for (const [w, name] of [[a, 'Ana'], [b, 'Ben']] as const) {
    await until(`${name} opens Quikk`, () => w.has('Username'))
    await w.type(name); await w.click('Continue')
    await w.click('Settings')
  }
  await a.send(`pick ${dir}/nothing.png`); await a.click('Choose picture')
  check('a picture that is not one is explained', await a.sees("Quikk can't read that picture."))
  await a.send(`pick ${photo}`); await a.click('Choose picture')
  check('a picture can be chosen', (await a.has('Remove picture')) && (await a.has('Change picture')))
  await picture(a, '1-picture')
  for (const w of [a, b]) {
    await w.click('Relays'); await w.click('Add a relay (optional)'); await w.type(`127.0.0.1:${port}`); await w.click('Add relay')
    await until('a relay is connected', () => w.sees('and 1 relay.'))
    await w.key('cancelOperation:')
  }
  await until('relaying is offered', async () => (await a.has('No thanks')) && (await b.has('No thanks')))
  await a.click('No thanks'); await b.click('No thanks')
  await a.click('Your profile')
  check('a click opens my card', await a.has('More'))
  await a.click('Your profile')
  check('the next one closes it', !(await a.has('More')))
  await a.click('Your profile')
  check('and it opens again', await a.has('More'))
  await a.click('Your profile')

  await a.click('Create a server'); await a.type('Night Shift'); await a.click('Create server')
  await until('the server opens', () => a.sees('#general'))
  await menu(a, 'Night Shift')
  check('a server has a menu', (await a.has('Banned people')) && (await a.has('Leave server')))
  await picture(a, '2-server-menu')
  await a.click('Invite people')
  const first = await code(a)
  await a.key('cancelOperation:')
  await a.type('welcome'); await a.key('insertNewline:')
  await join_(first)
  await until('Ben reads along', () => b.sees('welcome'))
  await picture(b, '3-picture-in-chat')
  await b.type('buy my watches'); await b.key('insertNewline:')
  await until('Ben writes', () => a.sees('buy my watches'))

  check('no sound for what is on screen', (await heard(a)) === '')
  await a.send('focus off')
  await b.type('still there?'); await b.key('insertNewline:')
  await until('a message is heard from another window', async () => (await heard(a)) === 'message')
  const handle = /Ana#\d{4}/.exec(await b.screen().then((s) => s.text))?.[0] ?? /#\d{4}/.exec((await a.screen()).text)![0].replace(/^/, 'Ana')
  await new Promise((r) => setTimeout(r, 1500))
  await b.type(`@${handle} hello`); await b.key('insertNewline:')
  await until('a mention sounds different', async () => (await heard(a)) === 'mention')
  await a.send('focus on'); await heard(b)
  await a.click('Lounge'); await a.sees('')
  check('joining voice is heard', (await heard(a)) === 'join')
  await b.click('Lounge')
  await until('both are in voice', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))
  check('and so is somebody else', (await heard(a)) === 'join')
  await a.click('Mute'); await a.click('Unmute')
  check('muting too', (await heard(a)) === 'mute unmute')
  await heard(b)
  await a.click('Share your screen')
  await until('Ben can watch', () => b.has("Watch Ana's screen"))
  check('both hear it begin', (await heard(a)) === 'share' && (await heard(b)) === 'share')
  check('and Ana can stop', (await a.has('Stop sharing')) && (await a.sees('Showing your screen')))
  await picture(b, '3b-voice')
  await b.click("Watch Ana's screen")
  await until('Ben watches', () => b.has('Stop watching'))
  await until('and sees it', async () => !(await b.sees("Waiting for Ana's screen")))
  await new Promise((r) => setTimeout(r, 700))
  await picture(b, '3c-watching')
  console.log(`    One picture of a shared screen takes ${(await b.send<{ ms: number }>('speed')).ms.toFixed(1)} ms. Memory: Ana ${a.memory().toFixed(0)} MB, Ben ${b.memory().toFixed(0)} MB`)
  await a.click('Stop sharing')
  await until('it ends for Ben too', async () => !(await b.has('Stop watching')) && !(await b.has("Watch Ana's screen")))
  await a.click('Share your screen')
  await until('it can start again', () => b.has("Watch Ana's screen"))
  await b.click("Watch Ana's screen"); await b.click('Leave voice'); await a.click('Leave voice')
  check('leaving is heard', (await heard(a)).endsWith('leave'))
  check('leaving ends it', !(await a.has('Stop sharing')))
  await a.click('general'); await b.click('general')

  await menu(b, 'Profile of Ana')
  check('others can only block', (await b.has('Block')) && !(await b.has('Ban from server')))
  await b.key('cancelOperation:')
  await menu(a, 'Profile of Ben')
  check('the owner can kick and ban', (await a.has('Kick from server')) && (await a.has('Ban from server')))
  await picture(a, '4-person-menu')
  await a.click('Block')
  check('blocking hides messages', !(await a.sees('buy my watches')))
  await menu(a, 'Ben'); await a.click('Unblock')
  check('unblocking brings them back', await a.sees('buy my watches'))

  await a.click('Profile of Ben'); await a.click('More')
  check('the profile card leads to the same menu', await a.has('Ban from server'))
  await a.click('Ban from server')
  await picture(a, '5-ban')
  await a.click('Also remove their messages'); await a.click('Ban')
  await until('Ben is out', () => b.sees('You are no longer in this server.'))
  check('with the messages', !(await a.sees('buy my watches')))
  await picture(b, '6-out')
  await a.type('quiet at last'); await a.key('insertNewline:')
  await new Promise((r) => setTimeout(r, 800))
  check('Ben reads nothing new', !(await b.sees('quiet at last')))

  await menu(b, 'Night Shift'); await b.click('Leave server'); await b.click('Leave server')
  await until('Ben can clear it away', async () => !(await b.has('Night Shift')))
  await menu(a, 'Night Shift'); await a.click('Banned people')
  check('a list says who is banned', await a.has('Unban Ben'))
  await picture(a, '7-banned')
  await a.click('Unban Ben'); await a.key('cancelOperation:')
  await menu(a, 'Night Shift'); await a.click('Invite people')
  const second = await code(a)
  await a.key('cancelOperation:')
  await join_(second)
  await until('after an unban, a new code lets Ben back in', () => b.sees('quiet at last'))
  await b.type('sorry'); await b.key('insertNewline:')
  await until('and Ben is heard again', () => a.sees('sorry'))
  console.log('All checks passed')
} catch (e) {
  console.error(String(e))
  for (const w of [a, b]) if (shots) await w.picture(join(shots, `failed-${w.name}`)).catch(() => {})
  process.exitCode = 1
} finally {
  relay.kill()
  await Promise.all([a.close(), b.close()])
  rmSync(dir, { recursive: true, force: true })
}
