// Runs real nodes as separate processes and checks that they find each other and exchange
// messages. Usage: node native/test/peers.ts <path to quikk-node>
import { spawn } from 'node:child_process'
import { statSync } from 'node:fs'
import { connect } from 'node:net'
import { join } from 'node:path'
import { binary, peer, run, until } from './peer.ts'

await run(async () => {
  const [a, b, c, outsider] = [peer('a'), peer('b'), peer('c'), peer('outsider')]
  const ids = Object.fromEntries(await Promise.all([a, b, c, outsider].map(async (p) => [p.name, (await p.state()).me])))

  const numbers = await Promise.all([a, b, c].map(async (p) => (await p.state()).number))
  if (new Set(numbers).size !== 3 || !numbers.every((x) => /^\d{12}$/.test(x))) throw new Error(`odd numbers: ${numbers}`)
  console.log('ok  everybody has a number of their own')

  const { space } = await a.call('create', { name: 'Night Shift' })
  const { code } = await a.call('invite', { space })
  await b.call('accept', { code })
  await c.call('accept', { code })
  await a.say(space, 'hello from a')
  await until('a server message reaches everybody', () => b.heard('hello from a') && c.heard('hello from a'))

  const twin = spawn(binary, [a.dir, '0'], { stdio: 'ignore' })
  const code2 = await new Promise((done) => twin.once('exit', done))
  if (code2 === 0) throw new Error('a second program opened the same data folder')
  console.log('ok  a second program cannot open the same data folder')

  // B opens a direct conversation with A, whom B only knows from the server.
  await b.call('message', { id: ids.a })
  await until('a direct conversation opens on both sides', async () => (await a.state()).spaces.some((s) => s.peer === ids.b))
  const direct = (await b.state()).spaces.find((s) => s.peer === ids.a)!.id
  await b.say(direct, 'just for a')
  await until('a direct message arrives', () => a.heard('just for a'))

  await a.stop()
  await until('the others notice that a left', async () => !(await b.state()).online.some((o) => o.id === ids.a))
  await b.say(space, 'a is away')
  await until('members reach each other without the inviter', () => c.heard('a is away'))
  await b.say(direct, 'read this later')

  a.start()
  await until('a catches up after a restart', () => a.heard('a is away') && a.heard('read this later'))
  if ((await a.state()).me !== ids.a) throw new Error('identity changed after a restart')
  if ((await a.state()).number !== numbers[0]) throw new Error('number changed after a restart')
  console.log('ok  identity and number survive a restart')

  // Knowing where a node is gives you nothing.
  const friend = await outsider.call('invite')
  await c.call('accept', { code: friend.code })
  await until('a friend code connects two people', async () => (await outsider.state()).spaces.some((s) => s.peer === ids.c))
  await new Promise((r) => setTimeout(r, 1500))
  if (outsider.events.length || c.events.some((e) => JSON.parse(e.body).text === 'just for a')) throw new Error('a private message leaked')
  if ((await outsider.state()).spaces.some((s) => s.name === 'Night Shift')) throw new Error('a server leaked')
  console.log('ok  outsiders and other members see no private messages')

  // Junk on the port must not hurt anybody.
  const port = (await b.state()).port
  await Promise.all([Buffer.alloc(5000, 7), Buffer.from('GET / HTTP/1.1\r\n\r\n'), Buffer.alloc(31)].map((junk) =>
    new Promise<void>((done) => { const s = connect(port, '127.0.0.1', () => { s.end(junk); setTimeout(() => { s.destroy(); done() }, 300) }); s.on('error', () => {}) })))
  await c.say(space, 'still here')
  await until('junk connections change nothing', () => b.heard('still here'))

  // C is away while A gives up its key, and has to hear of it from B.
  await c.stop()
  await a.call('retire')
  await until('a friend hears that a key was given up', async () => (await b.state()).retired.includes(ids.a!))
  await a.stop()
  c.start()
  await until('somebody who was away hears it from others', async () => (await c.state()).retired.includes(ids.a!))
  a.start()
  await a.say(space, 'from a stolen key').catch(() => {})
  await b.say(space, 'after retiring')
  await until('others carry on', () => c.heard('after retiring'))
  await new Promise((r) => setTimeout(r, 1500))
  if (b.heard('from a stolen key') || c.heard('from a stolen key')) throw new Error('a retired key was still heard')
  console.log('ok  messages from a retired key are ignored')
  if ((await outsider.state()).retired.length) throw new Error('a stranger was told who retired')
  await Promise.all([b.stop()]); b.start()
  await until('it is remembered after a restart', async () => (await b.state()).retired.includes(ids.a!))

  if ((statSync(join(b.dir, 'identity.key')).mode & 0o077) !== 0) throw new Error('key file is readable by others')
  console.log('ok  key file is private\n\nAll peer checks passed.')
})
