import type { Snapshot, User } from './types'

/** A username as others type it, such as `Juno#4821`. */
export const fullName = (u: Pick<User, 'name' | 'tag'>): string => `${u.name}#${u.tag}`

export const validName = (name: string): boolean => /^\w{2,20}$/.test(name)

/** Mentions are stored in full, so they have to follow a rename. */
export function renameMentions(messages: Snapshot['messages'], from: string, to: string): void {
  const old = new RegExp(`(?<![\\w@])@${from}\\b`, 'g')
  for (const list of Object.values(messages)) for (const m of list) m.text = m.text.replace(old, `@${to}`)
}

/** Brings data saved before names had a number up to date. */
export function upgrade(saved: Partial<Snapshot>, fresh: Snapshot): Snapshot {
  const data: Snapshot = { ...fresh, ...saved }
  for (const [id, user] of Object.entries(data.users)) {
    const { handle, ...rest } = user as User & { handle?: string }
    if (handle === undefined) continue
    const known = fresh.users[id]
    const typed = rest.name.trim().replace(/\W+/g, '_').slice(0, 20)
    // The people in the demo have new names; your own stays as close as the rules allow.
    const name = known && id !== 'me' ? known.name : validName(typed) ? typed : 'You'
    const next = { ...rest, name, tag: known?.tag ?? '0000' }
    data.users[id] = next
    renameMentions(data.messages, handle, fullName(next))
  }
  return data
}
