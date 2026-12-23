import { mentions } from './markdown'
import { toggleReaction } from './messages'
import { fullName, renameMentions, upgrade } from './names'
import { ME, seed } from './seed'
import type { Channel, Message, Presence, Server, Snapshot, User, Voice } from './types'

const STORAGE_KEY = 'quikk:v1'

export type Dialog = 'server' | 'settings' | 'switcher' | { categoryId: string } | null

const uid = () => crypto.randomUUID()

function load(): Snapshot {
  const fresh = seed()
  try {
    const saved = localStorage.getItem(STORAGE_KEY)
    return saved ? upgrade(JSON.parse(saved) as Partial<Snapshot>, fresh) : fresh
  } catch {
    return fresh
  }
}

class AppState {
  data = $state<Snapshot>(load())
  serverId = $state<string | null>('nightshift')
  /** Channel id or `dm:<userId>`; null shows the friends page. */
  conversationId = $state<string | null>('ns-patch')
  voice = $state<Voice | null>(null)
  muted = $state(false)
  deafened = $state(false)
  dialog = $state<Dialog>(null)
  navOpen = $state(false)
  membersOpen = $state(window.innerWidth > 1100)
  collapsed = $state<Record<string, boolean>>({})
  drafts = $state<Record<string, string>>({})

  #lastChannel: Record<string, string> = { nightshift: 'ns-patch' }
  me = $derived(this.data.users[ME]!)
  server = $derived(this.data.servers.find((s) => s.id === this.serverId))
  channel = $derived(this.server?.categories.flatMap((c) => c.channels).find((c) => c.id === this.conversationId))
  dmUser = $derived(this.conversationId?.startsWith('dm:') ? this.data.users[this.conversationId.slice(3)] : undefined)
  messages = $derived((this.conversationId && this.data.messages[this.conversationId]) || [])
  names = $derived(new Set(Object.values(this.data.users).map(fullName)))
  members = $derived.by<User[]>(() => {
    const ids = this.server ? this.server.roles.flatMap((r) => r.members) : this.dmUser ? [this.dmUser.id, ME] : []
    return ids.flatMap((id) => this.data.users[id] ?? [])
  })
  voiceChannel = $derived.by<Channel | undefined>(() =>
    this.data.servers.find((s) => s.id === this.voice?.serverId)?.categories.flatMap((c) => c.channels).find((c) => c.id === this.voice?.channelId),
  )

  user(id: string): User {
    return this.data.users[id] ?? { id, name: 'Unknown', tag: '0000', presence: 'offline' }
  }

  unread(conversationId: string): { any: boolean; pings: number } {
    const since = this.data.lastRead[conversationId] ?? 0
    const fresh = (this.data.messages[conversationId] ?? []).filter((m) => m.at > since && m.authorId !== ME)
    const pings = conversationId.startsWith('dm:') ? fresh.length : fresh.filter((m) => mentions(m.text, fullName(this.me))).length
    return { any: fresh.length > 0, pings }
  }

  serverUnread(server: Server): { any: boolean; pings: number } {
    const all = server.categories.flatMap((c) => c.channels).map((c) => this.unread(c.id))
    return { any: all.some((u) => u.any), pings: all.reduce((sum, u) => sum + u.pings, 0) }
  }

  markRead(conversationId: string): void {
    this.data.lastRead[conversationId] = Date.now()
  }

  openHome(): void {
    this.serverId = null
    this.conversationId = null
  }

  openServer(id: string): void {
    const server = this.data.servers.find((s) => s.id === id)
    if (!server) return
    const channels = server.categories.flatMap((c) => c.channels)
    const last = this.#lastChannel[id]
    this.serverId = id
    this.conversationId = (channels.find((c) => c.id === last) ?? channels.find((c) => c.kind === 'text'))?.id ?? null
  }

  openChannel(serverId: string, channelId: string): void {
    this.serverId = serverId
    this.conversationId = channelId
    this.#lastChannel[serverId] = channelId
    this.navOpen = false
  }

  openDm(userId: string): void {
    if (!this.data.dms.includes(userId)) this.data.dms.unshift(userId)
    this.data.messages[`dm:${userId}`] ??= []
    this.serverId = null
    this.conversationId = `dm:${userId}`
    this.navOpen = false
  }

  send(conversationId: string, text: string, replyTo?: string): void {
    const list = (this.data.messages[conversationId] ??= [])
    list.push({ id: uid(), authorId: ME, text, at: Date.now(), replyTo, reactions: [] })
    this.markRead(conversationId)
  }

  edit(message: Message, text: string): void {
    if (message.text === text) return
    message.text = text
    message.editedAt = Date.now()
  }

  remove(conversationId: string, messageId: string): void {
    const list = this.data.messages[conversationId]
    if (list) this.data.messages[conversationId] = list.filter((m) => m.id !== messageId)
  }

  react(message: Message, emoji: string): void {
    toggleReaction(message, emoji, ME)
  }

  togglePin(message: Message): void {
    message.pinned = !message.pinned
  }

  setProfile(name: string, bio: string): void {
    const before = fullName(this.me)
    this.me.name = name
    this.me.bio = bio
    if (fullName(this.me) !== before) renameMentions(this.data.messages, before, fullName(this.me))
  }

  setPresence(value: Presence): void {
    this.me.presence = value
  }

  createServer(name: string): void {
    const id = uid()
    const general = uid()
    const short = name.split(/\s+/).map((w) => [...w][0] ?? '').slice(0, 2).join('').toUpperCase()
    this.data.servers.push({
      id,
      name,
      short,
      categories: [
        { id: uid(), name: 'Text', channels: [{ id: general, name: 'general', kind: 'text' }] },
        { id: uid(), name: 'Voice', channels: [{ id: uid(), name: 'Lounge', kind: 'voice' }] },
      ],
      roles: [{ name: 'Members', members: [ME] }],
    })
    this.data.messages[general] = []
    this.openChannel(id, general)
  }

  createChannel(categoryId: string, name: string, kind: Channel['kind']): void {
    const server = this.server
    const category = server?.categories.find((c) => c.id === categoryId)
    if (!server || !category) return
    const id = uid()
    category.channels.push({ id, name, kind })
    this.collapsed[categoryId] = false
    if (kind === 'text') this.data.messages[id] = []
    this.openChannel(server.id, id)
  }

  joinVoice(serverId: string, channelId: string): void {
    this.leaveVoice()
    this.voice = { serverId, channelId }
    ;(this.data.voiceMembers[channelId] ??= []).push(ME)
  }

  leaveVoice(): void {
    if (!this.voice) return
    const { channelId } = this.voice
    this.data.voiceMembers[channelId] = (this.data.voiceMembers[channelId] ?? []).filter((id) => id !== ME)
    this.voice = null
  }

  toggleMute(): void {
    this.muted = !this.muted
    if (!this.muted) this.deafened = false
  }

  /** Deafening also mutes, because nobody expects a reply from someone who can't hear. */
  toggleDeafen(): void {
    this.deafened = !this.deafened
    this.muted = this.deafened
  }

  save(): void {
    const data = $state.snapshot(this.data)
    // A reload always drops the call, so never store yourself as connected.
    for (const [id, users] of Object.entries(data.voiceMembers)) data.voiceMembers[id] = users.filter((u) => u !== ME)
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(data))
    } catch (error) {
      console.warn('Quikk could not save to this browser', error)
    }
  }

  reset(): void {
    this.voice = null
    this.drafts = {}
    this.data = seed()
    this.openServer('nightshift')
  }
}

export const app = new AppState()
