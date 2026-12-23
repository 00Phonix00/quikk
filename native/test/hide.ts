// Checks that nobody learns the address of somebody they talk to, and that no relay learns both
// an address and who is behind it. Usage: node native/test/hide.ts <path to quikk-node>
import { execFileSync } from 'node:child_process'
import { fails, peer, run, until, type Peer } from './peer.ts'

/** Ports of the nodes that a program has called. */
const calls = (p: Peer) =>
  new Set(execFileSync('lsof', ['-nP', '-a', '-p', String(p.pid), '-iTCP', '-sTCP:ESTABLISHED', '-Fn'], { encoding: 'utf8' })
    .split('\n').filter((l) => l.startsWith('n')).map((l) => Number(l.split(':').at(-1))))

await run(async () => {
  const relays = [peer('r1'), peer('r2'), peer('r3')]
  const ports = await Promise.all(relays.map(async (r) => (await r.state()).port))
  const at = (i: number) => `127.0.0.1:${ports[i]}`
  await Promise.all([1, 2].map((i) => relays[i]!.call('relay', { value: at(0) })))

  // Both could be called directly, and choose not to be.
  const [a, b] = [peer('a'), peer('b')]
  await Promise.all([a, b].map((p) => p.call('direct', { value: 'off' })))
  await fails('without a relay there is no invite, rather than one with an address', 'NoRelay', () => a.call('invite'))
  const sa = await a.state()
  await a.call('relay', { value: at(0) })
  await until('a finds more relays by itself', async () => (await a.state()).relays >= 3)
  const { space } = await a.call('create', { name: 'Night Shift' })
  await until('a can be met somewhere', () => a.call('invite', { space }).then(() => true, () => false))
  const { code } = await a.call('invite', { space })
  const raw = Buffer.from(code.slice(6), 'base64url')
  if (raw.includes(`:${sa.port}`)) throw new Error('the invite code contains an address')
  console.log('ok  an invite code contains no address')

  await b.call('accept', { code })
  await until('two hidden people meet', async () => (await a.state()).online.length === 1 && (await b.state()).online.length === 1)
  await a.say(space, 'hello from nowhere')
  await until('and talk', () => b.heard('hello from nowhere'))
  /** Links that show our address: their number, and whether friends could meet us there. */
  const seen = async (p: Peer) => (await p.call('network')).links.filter((l: any) => l.outgoing && !l.hidden)
  await until('each shows its address to one relay only', async () => (await Promise.all([a, b].map(seen))).every((l) => l.length === 1))
  if ((await Promise.all([a, b].map(seen))).flat().some((l) => l.meets_us)) throw new Error('that relay knows who is there')
  console.log('ok  and that relay has no tags of theirs')

  // Somebody who cannot be called relays for nobody, so all their connections are their own.
  const lone = peer('lone', 'none')
  await lone.call('relay', { value: at(1) })
  await lone.call('accept', { code })
  await until('a newcomer joins', async () => (await lone.state()).online.length === 2)
  if (calls(lone).size !== 1) throw new Error(`the newcomer has ${calls(lone).size} connections instead of one`)
  console.log('ok  over a single connection')

  // Knowing where somebody lives is not enough to find out that it is them.
  const nosy = peer('nosy')
  const cut = raw.indexOf('127.0.0.1')
  const direct = 'quikk:' + Buffer.concat([raw.subarray(0, cut).subarray(0, raw[cut - 1] === 124 ? cut - 1 : cut), Buffer.from(`127.0.0.1:${sa.port}`)]).toString('base64url')
  await nosy.call('accept', { code: direct })
  await until('somebody with the address and a code gets through, but only by relay', async () => (await nosy.state()).online.some((o) => o.id === sa.me))
  for (const p of [nosy, a, b]) if ((await p.state()).online.some((o) => o.direct)) throw new Error('somebody hidden answered a direct call')
  console.log('ok  a direct call to somebody hidden gets no answer')
  await nosy.stop()

  // Lose the relay that a connects to.
  const front = (await seen(a))[0].address
  await relays.find((_, i) => at(i) === front)?.stop()
  await a.say(space, 'that relay is gone')
  await until('they find each other again without it', () => b.heard('that relay is gone'), 40)

  await Promise.all([a, b].map((p) => p.call('direct', { value: 'on' })))
  const open = (await a.call('invite', { space })).code
  if (!Buffer.from(open.slice(6), 'base64url').includes(`:${sa.port}`)) throw new Error('direct mode shares no address')
  await a.say(space, 'in the open')
  await until('direct connections can be turned on', async () => b.heard('in the open') && (await b.state()).online.some((o) => o.id === sa.me && o.direct), 40)
  console.log('\nAll hiding checks passed.')
})
