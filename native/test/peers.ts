// Runs real nodes as separate processes and checks that they find each other, agree on the
// chain and exchange messages. Usage: node native/test/peers.ts <path to quikk-node>
import { spawn } from 'node:child_process'
import { readFileSync, statSync } from 'node:fs'
import { connect } from 'node:net'
import { join } from 'node:path'
import { agree, binary, fails, peer, run, until } from './peer.ts'

await run(async () => {
  const [a, b, c, outsider] = [peer('a'), peer('b'), peer('c'), peer('outsider')]
  const ids = Object.fromEntries(await Promise.all([a, b, c, outsider].map(async (p) => [p.name, (await p.state()).me])))

  // Everybody starts alone with a chain of their own.
  await until('each node enrols itself', async () => (await Promise.all([a, b, c].map((p) => p.state()))).every((s) => s.chain.enrolled === 1))

  const { space } = await a.call('create', { name: 'Night Shift' })
  const { code } = await a.call('invite', { space })
  await b.call('accept', { code })
  await c.call('accept', { code })
  await until('separate chains merge without losing an enrolment', async () => (await agree(a, b, c)) && (await a.state()).chain.enrolled === 3)

  await a.say(space, 'hello from a')
  await until('a server message reaches everybody', () => b.heard('hello from a') && c.heard('hello from a'))

  const tag = (id: string) => String(parseInt(id.slice(0, 8), 16) % 10000).padStart(4, '0')
  await a.call('claim', { name: 'Ada' })
  await until('a handle is certified and everybody agrees', async () =>
    (await Promise.all([a, b, c].map((p) => p.state()))).every((s) => s.certs.some((x) => x.id === ids.a && x.handle === `Ada#${tag(ids.a!)}`)))
  console.log(`    hidden among ${(await b.state()).certs[0]!.crowd} enrolments`)
  await fails('one enrolment gives one certificate', 'AlreadyCertified', () => a.call('claim', { name: 'Ada2' }))
  await fails('names with a made-up number are refused', 'BadHandle', () => b.call('claim', { name: 'Ada#0001' }))
  await b.call('claim', { name: 'Ada' })
  await until('somebody else can be Ada with their own number', async () => (await c.state()).certs.some((x) => x.id === ids.b && x.handle === `Ada#${tag(ids.b!)}`))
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
  if ((await a.state()).claim.state !== 'certified') throw new Error('certificate lost after a restart')
  console.log('ok  identity and certificate survive a restart')

  // Knowing where a node is gives you the public chain and nothing else.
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

  await a.call('revoke')
  await until('a revoked identity is cut off everywhere', async () => (await Promise.all([b, c].map((p) => p.state()))).every((s) => s.certs.some((x) => x.id === ids.a && x.revoked)))
  await a.say(space, 'from a stolen key').catch(() => {})
  await b.say(space, 'after revoke')
  await until('others carry on', () => c.heard('after revoke'))
  if (b.heard('from a stolen key') || c.heard('from a stolen key')) throw new Error('a revoked identity was still heard')
  console.log('ok  messages from a revoked identity are ignored')

  if ((statSync(join(b.dir, 'identity.key')).mode & 0o077) !== 0) throw new Error('key file is readable by others')
  if (readFileSync(join(b.dir, 'chain.jsonl'), 'utf8').includes('hello')) throw new Error('a message is on the chain')
  console.log('ok  key file is private and the chain holds no messages\n\nAll peer checks passed.')
})
