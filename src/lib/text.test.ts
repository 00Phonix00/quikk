import { describe, expect, it } from 'vitest'
import { faceFor } from './face'
import { mentions, parse, parseInline } from './markdown'
import { toggleReaction, toRows } from './messages'
import { fullName, upgrade, validName } from './names'
import { ME, seed } from './seed'
import type { Message, Snapshot } from './types'

const names = new Set(['Juno#4821'])
const msg = (id: string, authorId: string, at: number, extra: Partial<Message> = {}): Message => ({
  id,
  authorId,
  at,
  text: id,
  reactions: [],
  ...extra,
})

describe('markdown', () => {
  it('nests styles', () => {
    expect(parseInline('**a *b***', names)[0]).toMatchObject({ type: 'bold' })
    expect(parseInline('**hi @Juno#4821**', names)).toEqual([
      { type: 'bold', children: [{ type: 'text', value: 'hi ' }, { type: 'mention', name: 'Juno#4821' }] },
    ])
  })
  it('leaves code and unknown names alone', () => {
    expect(parseInline('`**x**`', names)).toEqual([{ type: 'code', value: '**x**' }])
    expect(parseInline('hey @Juno#0000 @Juno', names)).toEqual([{ type: 'text', value: 'hey @Juno#0000 @Juno' }])
    expect(parseInline('me@Juno#4821', names)).toEqual([{ type: 'text', value: 'me@Juno#4821' }])
  })
  it('links only http and drops trailing punctuation', () => {
    expect(parseInline('see https://a.dev/x.', names)[1]).toEqual({ type: 'link', href: 'https://a.dev/x' })
    expect(parseInline('javascript:alert(1)', names)).toEqual([{ type: 'text', value: 'javascript:alert(1)' }])
  })
  it('keeps HTML as plain text', () => {
    expect(parseInline('<img src=x>', names)).toEqual([{ type: 'text', value: '<img src=x>' }])
  })
  it('splits fences and quotes', () => {
    expect(parse('> q\nafter\n```ts\nlet a\n```', names).map((b) => b.type)).toEqual(['quote', 'text', 'code'])
  })
  it('matches whole names', () => {
    expect(mentions('yo @Juno#4821!', 'Juno#4821')).toBe(true)
    expect(mentions('yo @Juno#48210', 'Juno#4821')).toBe(false)
  })
})

describe('messages', () => {
  const noon = new Date(2026, 4, 10, 12).getTime()
  it('groups close messages by one author', () => {
    const rows = toRows([msg('1', 'a', noon), msg('2', 'a', noon + 60_000), msg('3', 'b', noon + 70_000)], noon)
    expect(rows.map((r) => r.leads)).toEqual([true, false, true])
    expect(rows.map((r) => r.day)).toEqual(['Today', undefined, undefined])
  })
  it('breaks a run on a gap, a reply or a new day', () => {
    const rows = toRows(
      [
        msg('1', 'a', noon),
        msg('2', 'a', noon + 8 * 60_000),
        msg('3', 'a', noon + 9 * 60_000, { replyTo: '1' }),
        msg('4', 'a', noon + 86_400_000),
      ],
      noon + 86_400_000,
    )
    expect(rows.every((r) => r.leads)).toBe(true)
    expect(rows.map((r) => r.day)).toEqual(['Yesterday', undefined, undefined, 'Today'])
  })
  it('adds and removes reactions', () => {
    const m = msg('1', 'a', noon)
    toggleReaction(m, '🔥', 'a')
    toggleReaction(m, '🔥', 'b')
    expect(m.reactions).toEqual([{ emoji: '🔥', users: ['a', 'b'] }])
    toggleReaction(m, '🔥', 'a')
    toggleReaction(m, '🔥', 'b')
    expect(m.reactions).toEqual([])
  })
})

describe('faces', () => {
  it('stays the same for one person and differs between people', () => {
    const ids = Object.keys(seed().users).filter((id) => id !== ME)
    const faces = ids.map((id) => faceFor(id))
    expect(ids.map((id) => faceFor(id))).toEqual(faces)
    expect(new Set(faces.map((f) => f.eyes + f.mouth)).size).toBe(ids.length)
  })
})

describe('names', () => {
  it('follow the rules of the chain', () => {
    expect(['Ana', 'a_1', 'x'.repeat(20)].every(validName)).toBe(true)
    expect(['a', '', 'x'.repeat(21), 'Ana B', 'Ana#1234', 'Zoë'].some(validName)).toBe(false)
  })
  it('come along when older saved data is opened', () => {
    const old = {
      users: {
        me: { id: 'me', name: 'Night Owl', handle: 'you', presence: 'idle', bio: 'kept' },
        juno: { id: 'juno', name: 'Juno Abara', handle: 'juno', presence: 'online' },
      },
      messages: { 'dm:juno': [msg('1', 'me', 1, { text: 'hey @juno, not @junos or me@juno.dev' }), msg('2', 'juno', 2, { text: '@you hi' })] },
      theme: 'light',
    } as unknown as Partial<Snapshot>
    const now = upgrade(old, seed())
    expect(now.users.me).toEqual({ id: 'me', name: 'Night_Owl', tag: '0427', presence: 'idle', bio: 'kept' })
    expect(fullName(now.users.juno!)).toBe('Juno#4821')
    expect(now.messages['dm:juno']!.map((m) => m.text)).toEqual(['hey @Juno#4821, not @junos or me@juno.dev', '@Night_Owl#0427 hi'])
    expect(now.theme).toBe('light')
    expect(upgrade(structuredClone(now), seed())).toEqual(now)
  })
})
