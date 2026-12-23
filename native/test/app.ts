// Two copies of the real app talk to each other through a relay, with their addresses hidden.
// First: zig build install node -Dtesting=true
// Then: node native/test/app.ts [folder for pictures]
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawn } from 'node:child_process'
import { Window, until } from './drive.ts'

const root = process.env.QUIKK_APP ?? new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url).pathname
const dir = mkdtempSync(join(tmpdir(), 'quikk-app-'))
const shots = process.argv[2]
const open = (name: string) => new Window(name, root, { QUIKK_DATA: join(dir, name) })
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const picture = async (w: Window, name: string) => { if (shots) await w.picture(join(shots, name)) }
const pasteboard = async (w: Window) => (await w.screen()).text.split('\n').find((l) => l.startsWith('quikk:'))!

const relay = spawn(new URL('../../zig-out/bin/quikk-node-test', import.meta.url).pathname, [join(dir, 'relay'), '0'], { stdio: ['pipe', 'pipe', 'ignore'] })
const port = await new Promise<number>((done) => {
  let text = ''
  relay.stdout.setEncoding('utf8').on('data', (d: string) => {
    text += d
    const found = /"port":(\d+)/.exec(text)
    if (found) done(Number(found[1]))
  })
  relay.stdin.write('state {}\n')
})

const a = open('ana')
const b = open('ben')
try {
  await until('both windows open', async () => a.has('Username'))
  await until('second window too', () => b.has('Username'))
  await picture(a, '1-first-start')
  await a.type('no spaces!')
  check('odd names are refused', (await a.sees('Use 2 to 20 letters')) && !(await a.has('Continue')))
  await a.key('selectAll:')
  await a.type('Ana'); await a.click('Continue')
  await b.type('Ben'); await b.key('insertNewline:')
  check('a name is all it asks for', !(await a.has('Username')) && !(await b.has('Username')))
  await b.click('Settings'); await b.click('About you'); await b.type('Night owl'); await b.click('Save profile')
  check('a saved profile says so', await b.sees('Saved'))
  await b.click('Settings')
  check('the settings button also closes them', !(await b.has('Save profile')))
  const tag = /#\d{4}/.exec((await a.screen()).text)![0]
  await picture(a, '2-friends')

  await a.click('Add friend')
  check('without a relay it says what to do', await a.sees('No relay is connected'))
  await a.key('cancelOperation:'); await a.click('Dismiss')
  await a.click('Settings')
  await a.click('Sounds')
  check('sounds can be turned down', (await a.has('Quiet')) && (await a.has('Off')))
  await picture(a, '2a-sounds')
  await a.click('Privacy')
  check('addresses are hidden from the start', await a.sees('Everything goes through relays.'))
  await a.click('Relays')
  await a.click('Add a relay (optional)'); await a.type('nonsense'); await a.click('Add relay')
  check('a bad relay is explained', await a.sees('Write it like example.org:47110.'))
  await a.key('selectAll:'); await a.type(`127.0.0.1:${port}`); await a.click('Add relay')
  await until('the relay is connected', () => a.sees('and 1 relay.'))
  await picture(a, '2b-settings')
  await a.key('cancelOperation:')
  await until('Ana is asked about relaying', () => a.has('Be a relay'))
  check('with what it costs', (await a.sees('About 100 MB an hour')) && (await a.sees('Your IP address becomes public')))
  await picture(a, '2c-relay')
  await a.click('No thanks')
  await until('Ana can be met', async () => {
    await a.click('Add friend')
    if ((await a.screen()).text.includes('quikk:')) return true
    await a.key('cancelOperation:'); await a.click('Dismiss')
    return false
  })
  await picture(a, '3-add-friend')
  const code = await pasteboard(a)
  await a.click('Close')
  await b.click('Add friend')
  await b.click('Their code'); await b.type('nonsense'); await b.click('Add friend')
  check('a bad code is explained', await b.sees('That code is not complete'))
  await b.key('selectAll:'); await b.type(code); await b.key('insertNewline:')
  await until('Ben is asked too', () => b.has('Be a relay'))
  await b.click('Be a relay')
  await until('Ben is in a conversation with Ana', () => b.sees(`This is the start of your messages with Ana${tag}`))
  await until('Ana sees Ben as a friend', () => a.sees('Ben'))
  await until('typing works at once', async () => (await b.screen()).field !== null)
  await b.type('hey Ana, **big** news'); await b.key('insertNewline:')
  await until('Ana gets it', async () => (await a.click('Friends and messages'), (await a.has('Ben'))))
  await a.click('Ben')
  await until('and reads it', () => a.sees('hey Ana, **big** news'))

  await a.click('Create a server'); await a.type('Night Shift'); await a.click('Create server')
  await until('the server opens on its first channel', () => a.sees('#general'))
  await a.type('is anybody **awake**?'); await a.key('insertNewline:')
  await a.click('Invite people')
  await picture(a, '4-invite')
  const invite = await pasteboard(a)
  await a.key('cancelOperation:')
  await b.click('Create a server'); await b.click('Or join one with a code'); await b.type(invite); await b.click('Join server')
  await until('Ben reads what was said before', () => b.sees('is anybody **awake**?'))

  await b.type('@an')
  check('names are suggested', await b.has(`Ana${tag}`))
  await picture(b, '5-suggest')
  await b.key('insertTab:')
  await b.type('always, see https://example.org/a_b and `code`')
  await b.key('insertNewline:')
  await until('Ana is mentioned', () => a.sees(`@Ana${tag} always`))
  await b.key('shift+insertNewline:'); await b.key('selectAll:'); await b.key('deleteBackward:')
  await b.type('> quoted'); await b.key('shift+insertNewline:'); await b.type('```ts'); await b.key('shift+insertNewline:')
  await b.type('const x = 1'); await b.key('shift+insertNewline:'); await b.type('```'); await b.key('insertNewline:')
  await until('code and quotes arrive', () => a.sees('const x = 1'))

  await a.click('Profile of Ben')
  check('the profile says the name is not certified', await a.sees('Name not certified'))
  await picture(a, '6-profile')
  await a.key('cancelOperation:')

  await a.send('hover Profile of Ben')
  await a.click('React'); await a.type('fire'); await a.click('fire')
  await until('Ben sees the reaction', () => b.has('🔥'))
  await b.click('🔥')
  await until('and joins in', async () => (await a.screen()).text.includes('\n2\n'))
  await a.send('hover Profile of Ben'); await a.click('Reply'); await a.type('nice'); await a.key('insertNewline:')
  await until('Ben gets the reply', () => b.has('Go to the original message'))
  await a.hoverAt('Profile of Ana')
  await a.click('Pin')
  await until('a pin reaches Ben', () => b.sees('Pinned'))
  await b.click('Pinned messages')
  check('and is listed', (await b.screen()).names.some((n) => n.startsWith('Go to: ')))
  await b.key('cancelOperation:')

  await a.click('Edit'); await a.key('selectAll:'); await a.type('is everybody awake?'); await a.click('Save')
  await until('an edit reaches Ben', async () => (await b.sees('is everybody awake?')) && (await b.sees('Edited')))
  await b.click('Search messages'); await b.type('everybody')
  check('search finds it', await b.has('Go to: is everybody awake?'))
  await picture(b, '7-search')
  await b.key('cancelOperation:')
  await a.hoverAt('Profile of Ana')
  await a.click('Delete'); await a.click('Delete message')
  await until('a deleted message disappears for Ben', async () => !(await b.sees('is everybody awake?')))

  await a.click('Lounge'); await b.click('Lounge')
  await until('both are in voice and hear each other', async () => (await a.has('Ben in voice, speaking')) && (await b.has('Ana in voice, speaking')))
  await picture(a, '7b-voice')
  await b.click('Mute')
  await until('muting is heard, or rather not', async () => (await a.has('Ben in voice')) && !(await a.has('Ben in voice, speaking')))
  await b.click('Leave voice')
  await until('leaving is seen', async () => !(await a.has('Ben in voice')))
  await a.click('Leave voice'); await b.click('Mute').catch(() => b.click('Unmute'))
  await a.click('general'); await b.click('general')

  await a.click('Create a channel in Text'); await a.type('Late Snacks'); await a.key('insertNewline:')
  await until('a new channel reaches Ben', () => b.has('late-snacks'))
  await a.click('general')

  await a.click('Settings'); await a.click('Certified name'); await a.click('Certify name')
  await until('the name is certified', () => a.sees(`Ana${tag} is certified as yours`), 60)
  await picture(a, '8-certified')
  await a.key('cancelOperation:')
  await b.click('Ana')
  await until('Ben sees that it is certified', () => b.sees('Certified name'), 30)
  await b.key('cancelOperation:')

  for (let i = 1; i <= 130; i++) await b.type(`line ${i} of a longer talk, to fill the page`).then(() => b.key('insertNewline:'))
  await until('a long talk arrives', () => a.sees('line 130 of'))
  check('and the newest is in view', !(await a.sees('line 1 of')))
  const fast = await a.send<{ ms: number }>('speed')
  await a.send('point 600 300'); await a.send('wheel 90000'); await a.send('wheel 90000')
  await until('scrolling up reaches the start', () => a.sees('This is where the channel starts.'))
  await a.key('findChat:')
  await a.type('late'); await a.key('insertNewline:')
  check('jumping to a channel by name', (await a.screen()).text.includes('Nothing here yet'))
  await a.click('general')
  await picture(a, '9-chat')
  await a.click('Settings'); await a.click('Appearance'); await a.click('Light'); await a.key('cancelOperation:')
  check('Escape leads back to the conversation', await a.sees('line 130 of'))
  await picture(a, '10-light')

  await b.close(); await until('Ana sees Ben leave', () => a.sees('Offline (1)'))
  b.open()
  await until('Ben is back, with everything', async () => (await b.click('Night Shift').then(() => true, () => false)) && (await b.sees('line 130 of')))
  await new Promise((r) => setTimeout(r, 1500))
  console.log(`One picture takes ${fast.ms.toFixed(1)} ms. Memory: Ana ${a.memory().toFixed(0)} MB, Ben ${b.memory().toFixed(0)} MB`)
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
