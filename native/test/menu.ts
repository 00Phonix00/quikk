// The menu behind the other mouse button, removing people, and profile pictures, in two windows.
// First: zig build install node -Dtesting=true
// Then: node native/test/menu.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url).pathname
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
const menu = (w: Window, name: string) => w.send(`menu ${name}`)

const relay = spawn(new URL('../../zig-out/bin/quikk-node-test', import.meta.url).pathname, [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'] })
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
