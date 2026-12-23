// Kicking and banning, with real nodes. The one removed must get nothing more, whichever way
// they try, and everybody else must not notice. Usage: node native/test/ban.ts [quikk-node]
import { fails, peer, run, until } from './peer.ts'

const pause = (ms: number) => new Promise((r) => setTimeout(r, ms))

await run(async () => {
  // The relay also keeps messages for whoever is away.
  const relay = peer('relay')
  const [owner, friend, away, bad] = ['owner', 'friend', 'away', 'bad'].map((n) => peer(n, 'none')) as [any, any, any, any]
  const ids = Object.fromEntries(await Promise.all([owner, friend, away, bad].map(async (p) => [p.name, (await p.state()).me])))
  const at = `127.0.0.1:${(await relay.state()).port}`
  for (const p of [owner, friend, away, bad]) await p.call('relay', { value: at })
  await until('the owner can be met', () => owner.call('invite').then(() => true, () => false))

  const { space, seed } = await owner.call('create', { name: 'Night Shift' })
  const first = { t: 'server', name: 'Night Shift', seed }
  await owner.call('post', { space, body: JSON.stringify(first) })
  const old = (await owner.call('invite', { space })).code
  for (const p of [friend, away, bad]) await p.call('accept', { code: old })
  const has = async (p: any, id: string) => (await p.state()).online.some((o: any) => o.id === id)
  const mine = async (p: any) => (await p.state()).spaces.find((s: any) => s.id === space)
  await owner.say(space, 'welcome')
  await until('everybody is in', () => [friend, away, bad].every((p) => p.heard('welcome')))
  await until('everybody knows who owns the server', async () => (await Promise.all([owner, friend, away, bad].map(mine))).every((s) => s.owner === ids.owner))
  for (const [p, text] of [[friend, 'friend here'], [away, 'away here'], [bad, 'bad here']] as const) await p.say(space, text)
  await until('everybody hears everybody', () => [owner, friend, away, bad].every((p) => ['friend here', 'away here', 'bad here'].every((t) => p.heard(t))))

  await fails('only the owner can remove people', 'NotTheOwner', () => bad.call('remove', { space, id: ids.friend, value: 'ban' }))
  // Claiming the server with a seed that does not make its key changes nothing.
  await bad.call('post', { space, body: JSON.stringify({ ...first, seed: 'ab'.repeat(32) }) })
  await pause(500)
  if ((await mine(friend)).owner !== ids.owner) throw new Error('somebody else became the owner')
  console.log('ok  nobody can claim somebody else\'s server')

  await away.stop()
  await owner.call('remove', { space, id: ids.bad, value: 'ban' })
  await until('the one banned is told', async () => (await mine(bad)).outside)
  await until('everybody else knows', async () => (await mine(friend)).gone.includes(ids.bad))
  await fails('the one banned cannot post', 'Removed', () => bad.say(space, 'still here?'))
  await owner.say(space, 'secret one')
  await until('members go on talking', () => friend.heard('secret one'))
  await until('and no longer share the server with them', async () => !(await has(owner, ids.bad)) && !(await has(friend, ids.bad)))

  // Somebody who was away meets only the relay and the friend, and has just the old key.
  away.start()
  await until('somebody who was away catches up', () => away.heard('secret one'))
  if ((await mine(away)).outside) throw new Error('a member was locked out')
  await away.say(space, 'i am back')
  await until('and can talk again', () => owner.heard('i am back') && friend.heard('i am back'))

  // Everybody away at once, so it can only come from the relay.
  await friend.stop()
  await owner.say(space, 'secret two')
  await pause(1500)
  await owner.stop()
  await away.stop()
  friend.start()
  await until('messages kept by the relay use the new key', () => friend.heard('secret two'))
  owner.start()
  away.start()

  const late = peer('late', 'none')
  await late.call('relay', { value: at })
  await late.call('accept', { code: old })
  await bad.call('accept', { code: old })
  await pause(4000)
  if (late.events.some((e) => JSON.parse(e.body).text?.startsWith('secret'))) throw new Error('an old invite code still works')
  console.log('ok  old invite codes stop working')
  if (bad.events.some((e: any) => JSON.parse(e.body).text?.startsWith('secret'))) throw new Error('the one banned read a message')
  console.log('ok  the one banned reads nothing more')
  const fresh = (await owner.call('invite', { space })).code
  await late.call('accept', { code: fresh })
  await until('a new code lets a new person in', () => late.heard('secret one') && late.heard('secret two'))
  await bad.call('accept', { code: fresh })
  await pause(3000)
  if (bad.events.some((e: any) => JSON.parse(e.body).text?.startsWith('secret'))) throw new Error('a banned person came back with a new code')
  console.log('ok  a ban holds even with a new code')

  await owner.call('unban', { space, id: ids.bad })
  await bad.call('accept', { code: (await owner.call('invite', { space })).code })
  await owner.say(space, 'welcome back')
  await until('after an unban a new code works', () => bad.heard('welcome back'))

  // A kick is the same without the ban.
  await owner.call('remove', { space, id: ids.friend, value: 'kick' })
  await until('the one kicked is out', async () => (await mine(friend)).outside)
  await owner.say(space, 'without friend')
  await until('the others stay', () => away.heard('without friend') && late.heard('without friend'))
  if (friend.heard('without friend')) throw new Error('somebody kicked still reads along')
  await friend.call('accept', { code: (await owner.call('invite', { space })).code })
  await owner.say(space, 'friend is back')
  await until('somebody kicked can return with a new code', () => friend.heard('friend is back'))
  await friend.say(space, 'sorry')
  await until('and is heard again', () => owner.heard('sorry') && away.heard('sorry'))
})
