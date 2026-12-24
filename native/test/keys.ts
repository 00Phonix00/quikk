// Uses the app the way somebody would who moves to a new computer, or whose keychain says no.
// Needs `zig build install -Dtesting=true`. The keychain is one of its own, never yours.
// Usage: node native/test/keys.ts [folder for pictures]
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { until, Window } from './drive.ts'

const shots = process.argv[2]
if (shots) mkdirSync(shots, { recursive: true })
const root = mkdtempSync(join(tmpdir(), 'quikk-keys-'))
const binary = process.env.QUIKK_APP ?? fileURLToPath(new URL('../../zig-out/QuikkTest.app/Contents/MacOS/Quikk', import.meta.url))
const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
const keychain = join(root, 'test.keychain')
const security = (...args: string[]) => execFileSync('security', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
const before = security('list-keychains')
const opened: Window[] = []
const open = (folder: string, store: string | null) => {
  const w = new Window(folder, binary, { QUIKK_DATA: join(root, folder), ...(store ? { QUIKK_KEYCHAIN: store } : {}) })
  opened.push(w)
  return w
}
const picture = async (w: Window, name: string) => { if (shots) await w.picture(join(shots, name)) }
const has = (folder: string, file: string) => existsSync(join(root, folder, file))
const number = async (w: Window) => /#\d{4}-\d{4}-\d{4}/.exec((await w.screen()).text)![0]
const say = async (w: Window, text: string) => { await w.type(text); await w.key('insertNewline:') }

try {
  security('create-keychain', '-p', 'test', keychain)
  security('set-keychain-settings', keychain)

  const a = open('ana', keychain)
  await until('the window opens', () => a.has('Username'))
  await picture(a, '1-welcome')
  check('nothing is kept before there is a name', !has('ana', 'identity.pub') && !has('ana', 'identity.key'))
  await a.key('cancelOperation:')
  check('and the page cannot be left', (await a.has('Username')) && !(await a.has('Close')))
  await a.type('Ana'); await a.click('Continue')
  check('the key is in the keychain', has('ana', 'identity.pub') && !has('ana', 'identity.key'))
  const id = readFileSync(join(root, 'ana', 'identity.pub'), 'utf8')
  check('under its name', security('find-generic-password', '-a', id, keychain).includes('Quikk'))
  await a.click('Create a server'); await a.type('Night Shift'); await a.click('Create server')
  await until('the server is there', () => a.sees('#general'))
  await say(a, 'remember the milk')

  await a.click('Settings')
  const mine = await number(a)
  await a.click('Recovery')
  check('it says where the key is', await a.sees('keychain'))
  check('words are hidden until asked for', !(await a.has('Hide words')))
  await picture(a, '2-recovery')
  await a.click('Show words')
  check('asking opens a warning first', (await a.sees('Show your recovery words?')) && !(await a.has('Hide words')))
  await a.type('quik'); await a.key('insertNewline:')
  check('which wants the whole word', (await a.has('Type quikk to continue')) && !(await a.sees('could not confirm')))
  await picture(a, '2b-confirm')
  await a.type('k'); await a.click('Continue')
  check('then the computer has to agree', (await a.sees('could not confirm that it is you')) && !(await a.has('Hide words')))
  await a.key('cancelOperation:')
  check('without that they stay hidden', !(await a.has('Hide words')))
  await a.send('owner yes')
  await a.click('Show words')
  check('and it starts from the beginning', (await a.screen()).field === '')
  await a.type('QUIKK'); await a.key('insertNewline:')
  check('with it they are shown', await a.has('Hide words'))
  await picture(a, '3-words')
  const list = new Set(readFileSync(new URL('../core/words/english.txt', import.meta.url), 'utf8').trim().split('\n'))
  const text = (await a.screen()).text.split('\n')
  const words = Array.from({ length: 24 }, (_, i) => text[text.lastIndexOf(String(i + 1)) + 1]!)
  check('there are 24 of them', words.every((w) => list.has(w)))
  await a.click('Appearance'); await a.click('Recovery')
  check('and they hide again', !(await a.has('Hide words')))
  await a.send('owner impossible')
  await a.click('Show words'); await a.type('quikk'); await a.click('Continue')
  check('nobody is locked out where the computer has no password', await a.has('Hide words'))
  await a.click('Hide words')
  const backup = join(root, 'backup.quikk')
  await a.send(`pick ${join(root, 'no', 'such', 'folder')}`); await a.click('Save backup')
  check('a backup that fails says so', (await a.sees('could not be written')) && !(await a.sees('Saved')))
  await a.send(`pick ${backup}`); await a.click('Save backup')
  check('a backup is saved', (await a.sees('Saved')) && (statSync(backup).mode & 0o077) === 0)
  check('and gives nothing away', ['Ana', 'Night Shift', 'milk', id].every((x) => !readFileSync(backup).includes(x)))
  await a.close()

  a.open()
  await until('the keychain opens it next time', () => a.has('Night Shift'))
  await a.close()

  // The keychain does not have it, as after moving the folder to another computer.
  const c = open('ana', join(root, 'none.keychain'))
  await until('without its key it asks', () => c.has('Try again'))
  await picture(c, '4-unlock')
  check('and keeps everything', has('ana', 'identity.pub') && has('ana', 'events.sealed'))
  await c.click('Try again')
  check('trying again changes nothing', await c.sees('still not there'))
  await c.click('Recovery words'); await c.type('abandon abandn')
  await c.type(' ')
  check('a mistyped word is named', await c.sees('"abandn" is not a recovery word.'))
  await c.key('selectAll:'); await c.type(`${'abandon '.repeat(23)}art`)
  await c.click('Unlock')
  check('other words do not open it', await c.sees('for another account'))
  await c.key('selectAll:'); await c.type([words[1], words[0], ...words.slice(2)].join(' '))
  await c.click('Unlock')
  check('swapped words are noticed', words[0] === words[1] || (await c.sees("don't belong together")) || (await c.sees('for another account')))
  await c.click('Recovery words'); await c.key('selectAll:'); await c.type(words.join(' '))
  await c.click('Unlock')
  await until('the right ones do', () => c.has('Night Shift'))
  check('without a keychain the key is a file', has('ana', 'identity.key'))
  await c.click('Settings'); await c.click('Recovery')
  check('and it says so', await c.sees('the key is in a file'))
  await c.close()

  // A new computer.
  const d = open('new', keychain)
  await until('a new computer starts fresh', () => d.has('Restore an account'))
  await d.click('Restore an account')
  await d.type(words.map((w, i) => `${i + 1}. ${w}`).join(' '))
  check('numbers between the words are fine', await d.sees('24 of 24 words'))
  writeFileSync(join(root, 'letter.txt'), 'dear diary')
  await d.send(`pick ${join(root, 'letter.txt')}`); await d.click('Choose file'); await d.click('Restore')
  check('a wrong file is refused', await d.sees('not a Quikk backup'))
  await d.send(`pick ${backup}`); await d.click('Choose file')
  await picture(d, '5-restore')
  await d.click('Restore')
  await until('servers are back', () => d.has('Night Shift'))
  await d.click('Night Shift')
  await until('and messages', () => d.sees('remember the milk'))
  await say(d, 'did it')
  await d.click('Settings')
  check('with the same name and number', (await number(d)) === mine && (await d.sees('Ana')))
  await d.close()
  d.open()
  await until('it stays that way', () => d.has('Night Shift'))
  await d.close()

  const e = open('words', keychain)
  await until('words alone', () => e.has('Restore an account'))
  await e.click('Restore an account'); await e.type(words.join(' ')); await e.click('Restore')
  await until('ask for a name', () => e.has('Username'))
  check('and offer nothing twice', !(await e.has('Restore an account')))
  await e.type('Ana'); await e.click('Continue'); await e.click('Settings')
  check('but the number is back', (await number(e)) === mine)
  await e.close()

  // Without the words.
  renameSync(join(root, 'new'), join(root, 'lost'))
  const f = open('lost', join(root, 'none.keychain'))
  await until('somebody without their words', () => f.has("I don't have my words"))
  await f.click("I don't have my words")
  await picture(f, '6-start-over')
  await f.click('Start with a new account')
  await until('can start over', () => f.has('Username'))
  check('while the old files stay', readdirSync(join(root, 'lost')).some((x) => x.startsWith('events.sealed.old-')))
  await f.type('Ana'); await f.click('Continue'); await f.click('Settings')
  check('with another number', (await number(f)) !== mine)
  check('your own keychains were left alone', security('list-keychains') === before)
  console.log('All checks passed')
} catch (e) {
  console.error(String(e))
  for (const w of opened) if (shots && w.child.exitCode === null && !w.child.killed) await w.picture(join(shots, `failed-${w.name}`)).catch(() => {})
  process.exitCode = 1
} finally {
  await Promise.all(opened.filter((w) => w.child.exitCode === null && w.child.signalCode === null).map((w) => w.close()))
  try { security('delete-keychain', keychain) } catch {}
  rmSync(root, { recursive: true, force: true })
}
