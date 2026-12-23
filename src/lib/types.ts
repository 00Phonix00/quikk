export type Presence = 'online' | 'idle' | 'busy' | 'offline'

export interface User {
  id: string
  name: string
  /** Four digits after the name, so two people can share one. */
  tag: string
  presence: Presence
  activity?: string
  bio?: string
}

export interface Channel {
  id: string
  name: string
  kind: 'text' | 'voice'
  topic?: string
}

export interface Category {
  id: string
  name: string
  channels: Channel[]
}

export interface Role {
  name: string
  members: string[]
}

export interface Server {
  id: string
  name: string
  short: string
  categories: Category[]
  roles: Role[]
}

export interface Reaction {
  emoji: string
  users: string[]
}

export interface Message {
  id: string
  authorId: string
  text: string
  at: number
  editedAt?: number
  replyTo?: string
  pinned?: boolean
  reactions: Reaction[]
}

export interface Voice {
  serverId: string
  channelId: string
}

export interface Snapshot {
  users: Record<string, User>
  servers: Server[]
  /** Keyed by conversation: a channel id, or `dm:<userId>`. */
  messages: Record<string, Message[]>
  friends: string[]
  dms: string[]
  lastRead: Record<string, number>
  voiceMembers: Record<string, string[]>
  theme: 'dark' | 'light'
}
