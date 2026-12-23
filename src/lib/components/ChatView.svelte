<script lang="ts">
  import { tick } from 'svelte'
  import AtSign from '@lucide/svelte/icons/at-sign'
  import Hash from '@lucide/svelte/icons/hash'
  import Pin from '@lucide/svelte/icons/pin'
  import Search from '@lucide/svelte/icons/search'
  import Users from '@lucide/svelte/icons/users'
  import { app } from '../app.svelte'
  import { clock, dayLabel, toRows } from '../messages'
  import { ME } from '../seed'
  import type { Message } from '../types'
  import Avatar from './Avatar.svelte'
  import Composer from './Composer.svelte'
  import MemberList from './MemberList.svelte'
  import MessageItem from './MessageItem.svelte'
  import Popover from './Popover.svelte'
  import TopBar from './TopBar.svelte'

  // The parent re-creates this view for each conversation, so the id never changes here.
  let { conversationId }: { conversationId: string } = $props()

  let scroller: HTMLElement
  let replyTo = $state.raw<Message | null>(null)
  let panel = $state.raw<{ kind: 'search' | 'pins'; anchor: HTMLElement } | null>(null)
  let query = $state('')

  const rows = $derived(toRows(app.messages))
  const title = $derived(app.dmUser?.name ?? app.channel?.name ?? '')
  const results = $derived.by(() => {
    if (panel?.kind === 'pins') return app.messages.filter((m) => m.pinned)
    const q = query.trim().toLowerCase()
    return q ? app.messages.filter((m) => m.text.toLowerCase().includes(q)).reverse() : []
  })

  // Where unread messages began when the conversation was opened.
  // svelte-ignore state_referenced_locally
  const openedAt = app.data.lastRead[conversationId] ?? 0
  const firstUnread = $derived(app.messages.find((m) => m.at > openedAt && m.authorId !== ME)?.id)

  $effect(() => {
    void app.messages.length
    app.markRead(conversationId)
    void tick().then(() => scroller?.scrollTo({ top: scroller.scrollHeight }))
  })

  function openPanel(kind: 'search' | 'pins', anchor: HTMLElement) {
    query = ''
    panel = { kind, anchor }
  }

  function jump(id: string) {
    panel = null
    const node = document.getElementById(`m-${id}`)
    if (!node) return
    node.scrollIntoView({ block: 'center' })
    node.classList.remove('flash')
    void node.offsetWidth
    node.classList.add('flash')
  }
</script>

<TopBar {title} note={app.dmUser ? app.dmUser.activity : app.channel?.topic}>
  {#snippet icon()}{#if app.dmUser}<AtSign size={20} />{:else}<Hash size={20} />{/if}{/snippet}
  <button class="icon-btn" title="Search messages" aria-label="Search messages" onclick={(e) => openPanel('search', e.currentTarget)}><Search size={19} /></button>
  <button class="icon-btn" title="Pinned messages" aria-label="Pinned messages" onclick={(e) => openPanel('pins', e.currentTarget)}><Pin size={19} /></button>
  <button class="icon-btn" title="Members" aria-label="Members" aria-pressed={app.membersOpen} onclick={() => (app.membersOpen = !app.membersOpen)}><Users size={19} /></button>
</TopBar>

{#if panel}
  {#key panel}
    <Popover anchor={panel.anchor} label={panel.kind === 'pins' ? 'Pinned messages' : 'Search messages'} onclose={() => (panel = null)}>
      <div class="panel">
        {#if panel.kind === 'search'}
          <!-- svelte-ignore a11y_autofocus -->
          <input autofocus bind:value={query} placeholder="Search {title}" aria-label="Search {title}" />
        {:else}
          <h2>Pinned messages</h2>
        {/if}
        <div class="results">
          {#each results as message (message.id)}
            <button onclick={() => jump(message.id)}>
              <strong>{app.user(message.authorId).name}</strong>
              <time>{dayLabel(message.at)}, {clock(message.at)}</time>
              <span>{message.text}</span>
            </button>
          {:else}
            <p>
              {#if panel.kind === 'pins'}Nothing pinned yet. Use the pin button on a message to keep it here.
              {:else if query.trim()}No messages match “{query}”.
              {:else}Type a word to search this conversation.{/if}
            </p>
          {/each}
        </div>
      </div>
    </Popover>
  {/key}
{/if}

<div class="split">
  <section aria-label="Conversation">
    <div class="scroll" bind:this={scroller}>
      <div class="log" role="log">
        <div class="intro">
          {#if app.dmUser}
            <Avatar user={app.dmUser} size={64} />
            <h2>{app.dmUser.name}</h2>
            <p>This is the start of your messages with {app.dmUser.name}<span class="tag">#{app.dmUser.tag}</span>.</p>
          {:else}
            <h2>#{title}</h2>
            <p>{app.messages.length ? 'This is where the channel starts.' : 'Nothing here yet. Send the first message.'}</p>
          {/if}
        </div>
        {#each rows as { message, leads, day } (message.id)}
          {#if day}<div class="rule"><span>{day}</span></div>{/if}
          {#if message.id === firstUnread}<div class="rule new"><span>New</span></div>{/if}
          <MessageItem {message} {leads} {conversationId} onreply={(m) => (replyTo = m)} onjump={jump} />
        {/each}
      </div>
    </div>
    <Composer {conversationId} {replyTo} placeholder="Message {app.dmUser ? '@' : '#'}{title}" oncancelreply={() => (replyTo = null)} />
  </section>
  {#if app.membersOpen}<MemberList />{/if}
</div>

<style>
  .split {
    position: relative;
    display: flex;
    flex: 1;
    min-height: 0;
  }

  section {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
  }

  .scroll {
    display: flex;
    flex: 1;
    min-height: 0;
    overflow-y: auto;
  }

  .log {
    width: 100%;
    margin-top: auto;
    padding-bottom: 18px;
  }

  .intro {
    padding: 32px 20px 12px;
    color: var(--muted);
  }

  .intro h2 {
    margin: 8px 0 2px;
    color: var(--text);
    font: 750 30px/1.15 var(--display);
    overflow-wrap: anywhere;
  }

  .rule {
    display: flex;
    align-items: center;
    gap: 12px;
    margin: 20px 20px 0;
    color: var(--muted);
    font-size: 13px;
    font-weight: 600;
  }

  .rule::before,
  .rule::after {
    content: '';
    flex: 1;
    height: 1px;
    background: var(--line);
  }

  .rule.new { color: var(--accent-text); }
  .rule.new::before { background: var(--accent); }
  .rule.new::after { content: none; }

  .panel {
    width: min(380px, calc(100vw - 18px));
    padding: 12px;
  }

  .panel h2 {
    padding: 2px 6px;
    font: 700 17px/1.3 var(--display);
  }

  .panel input {
    width: 100%;
    padding: 8px 10px;
    border: 1px solid var(--line);
    border-radius: 8px;
    background: var(--side);
  }

  .results {
    max-height: 50vh;
    margin-top: 8px;
    overflow-y: auto;
  }

  .results button {
    width: 100%;
    padding: 8px;
    border-radius: 9px;
    text-align: left;
  }

  .results button:hover { background: var(--hover); }
  .results time { color: var(--muted); font-size: 12px; }

  .results span {
    display: -webkit-box;
    overflow: hidden;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 3;
    line-clamp: 3;
    overflow-wrap: anywhere;
  }

  .results p { padding: 8px; color: var(--muted); }
</style>
