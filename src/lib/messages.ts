import type { Message } from './types'

export interface Row {
  message: Message
  /** First message of a run, so it shows the avatar and name. */
  leads: boolean
  /** Set when this message is the first of its day. */
  day?: string
}

export const MAX_TEXT = 4000

const RUN_GAP = 7 * 60_000

const dayKey = (at: number) => new Date(at).toDateString()

export function dayLabel(at: number, now = Date.now()): string {
  if (dayKey(at) === dayKey(now)) return 'Today'
  const yesterday = new Date(now)
  yesterday.setDate(yesterday.getDate() - 1)
  if (dayKey(at) === yesterday.toDateString()) return 'Yesterday'
  return new Date(at).toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' })
}

export function clock(at: number): string {
  return new Date(at).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
}

export function toRows(messages: readonly Message[], now = Date.now()): Row[] {
  return messages.map((message, i) => {
    const prev = messages[i - 1]
    const newDay = !prev || dayKey(prev.at) !== dayKey(message.at)
    const leads =
      newDay || !!message.replyTo || prev.authorId !== message.authorId || message.at - prev.at > RUN_GAP
    return { message, leads, day: newDay ? dayLabel(message.at, now) : undefined }
  })
}

export function toggleReaction(message: Message, emoji: string, userId: string): void {
  const found = message.reactions.find((r) => r.emoji === emoji)
  if (!found) {
    message.reactions.push({ emoji, users: [userId] })
    return
  }
  const at = found.users.indexOf(userId)
  if (at < 0) found.users.push(userId)
  else found.users.splice(at, 1)
  if (!found.users.length) message.reactions.splice(message.reactions.indexOf(found), 1)
}
