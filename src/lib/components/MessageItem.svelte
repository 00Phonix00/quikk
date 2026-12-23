<script lang="ts">
  import Pencil from '@lucide/svelte/icons/pencil'
  import Pin from '@lucide/svelte/icons/pin'
  import Reply from '@lucide/svelte/icons/reply'
  import SmilePlus from '@lucide/svelte/icons/smile-plus'
  import Trash2 from '@lucide/svelte/icons/trash-2'
  import { app } from '../app.svelte'
  import { mentions } from '../markdown'
  import { clock, MAX_TEXT } from '../messages'
  import { fullName } from '../names'
  import { ME } from '../seed'
  import type { Message, User } from '../types'
  import Avatar from './Avatar.svelte'
  import EmojiPicker from './EmojiPicker.svelte'
  import ProfileCard from './ProfileCard.svelte'
  import RichText from './RichText.svelte'

  interface Props {
    message: Message
    leads: boolean
    conversationId: string
    onreply: (message: Message) => void
    onjump: (id: string) => void
  }
  let { message, leads, conversationId, onreply, onjump }: Props = $props()

  const author = $derived(app.user(message.authorId))
  const mine = $derived(message.authorId === ME)
  const quoted = $derived(message.replyTo ? app.messages.find((m) => m.id === message.replyTo) : undefined)
  const pinged = $derived(!mine && mentions(message.text, fullName(app.me)))

  let picker = $state.raw<HTMLElement | null>(null)
  let profile = $state.raw<{ user: User; anchor: HTMLElement } | null>(null)
  let draft = $state<string | null>(null)
  let confirming = $state(false)

  function saveEdit() {
    const text = draft?.trim()
    if (text) app.edit(message, text)
    draft = null
  }

  function editKey(e: KeyboardEvent) {
    if (e.isComposing) return
    if (e.key === 'Escape') draft = null
    else if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault()
      saveEdit()
    }
  }

  function focusEnd(node: HTMLTextAreaElement) {
    node.focus()
    node.setSelectionRange(node.value.length, node.value.length)
  }
</script>

<article id="m-{message.id}" class={{ leads, pinged, busy: picker || confirming }} aria-label="{author.name}, {clock(message.at)}">
  {#if message.replyTo}
    <button class="quoted" disabled={!quoted} onclick={() => quoted && onjump(quoted.id)}>
      <Reply size={14} />
      {#if quoted}
        <strong>{app.user(quoted.authorId).name}</strong><span class="truncate">{quoted.text.split('\n')[0]}</span>
      {:else}
        <span>The original message was deleted</span>
      {/if}
    </button>
  {/if}

  <div class="gutter">
    {#if leads}
      <button aria-label="Profile of {author.name}" onclick={(e) => (profile = { user: author, anchor: e.currentTarget })}><Avatar user={author} size={40} /></button>
    {:else}
      <time>{clock(message.at)}</time>
    {/if}
  </div>

  <div class="content">
    {#if leads}
      <div class="meta">
        <button class="name" onclick={(e) => (profile = { user: author, anchor: e.currentTarget })}>{author.name}</button>
        <time datetime={new Date(message.at).toISOString()}>{clock(message.at)}</time>
        {#if message.pinned}<span class="pin"><Pin size={13} />Pinned</span>{/if}
      </div>
    {/if}

    {#if draft !== null}
      <textarea bind:value={draft} maxlength={MAX_TEXT} rows={Math.min(8, draft.split('\n').length)} aria-label="Edit message" onkeydown={editKey} {@attach focusEnd}></textarea>
      <div class="edit-actions">
        <button class="btn" onclick={() => (draft = null)}>Cancel</button>
        <button class="btn primary" disabled={!draft.trim()} onclick={saveEdit}>Save</button>
      </div>
    {:else}
      <RichText text={message.text} />
      {#if message.editedAt}<small>Edited</small>{/if}
    {/if}

    {#if message.reactions.length}
      <div class="reactions">
        {#each message.reactions as reaction (reaction.emoji)}
          <button aria-pressed={reaction.users.includes(ME)} title={reaction.users.map((id) => app.user(id).name).join(', ')} onclick={() => app.react(message, reaction.emoji)}>
            {reaction.emoji} <span>{reaction.users.length}</span>
          </button>
        {/each}
      </div>
    {/if}
  </div>

  {#if draft === null}
    <div class="tools">
      {#if confirming}
        <span>Delete this message?</span>
        <button class="btn" onclick={() => (confirming = false)}>Keep</button>
        <button class="btn danger" onclick={() => app.remove(conversationId, message.id)}>Delete</button>
      {:else}
        <button class="icon-btn" title="React" aria-label="React" aria-expanded={!!picker} onclick={(e) => (picker = e.currentTarget)}><SmilePlus size={17} /></button>
        <button class="icon-btn" title="Reply" aria-label="Reply" onclick={() => onreply(message)}><Reply size={17} /></button>
        <button class="icon-btn" title={message.pinned ? 'Unpin' : 'Pin'} aria-label={message.pinned ? 'Unpin' : 'Pin'} aria-pressed={!!message.pinned} onclick={() => app.togglePin(message)}><Pin size={17} /></button>
        {#if mine}
          <button class="icon-btn" title="Edit" aria-label="Edit" onclick={() => (draft = message.text)}><Pencil size={17} /></button>
          <button class="icon-btn" title="Delete" aria-label="Delete" onclick={() => (confirming = true)}><Trash2 size={17} /></button>
        {/if}
      {/if}
    </div>
  {/if}
</article>

{#if picker}<EmojiPicker anchor={picker} onpick={(emoji) => app.react(message, emoji)} onclose={() => (picker = null)} />{/if}
{#if profile}<ProfileCard {...profile} onclose={() => (profile = null)} />{/if}

<style>
  article {
    position: relative;
    display: grid;
    grid-template-columns: 56px minmax(0, 1fr);
    padding: 2px 20px 2px 12px;
  }

  article.leads {
    margin-top: 14px;
  }

  article:hover,
  article:focus-within,
  article.busy {
    background: var(--hover);
  }

  article.pinged {
    background: color-mix(in oklab, var(--accent) 13%, transparent);
    box-shadow: inset 2px 0 var(--accent);
  }

  article:global(.flash) {
    animation: flash 1.4s ease-out;
  }

  @keyframes pop {
    50% { scale: 1.14; }
  }

  @keyframes flash {
    from { background: color-mix(in oklab, var(--accent) 22%, transparent); }
  }

  .quoted {
    grid-column: 2;
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
    padding: 2px 0;
    color: var(--muted);
    font-size: 13px;
    text-align: left;
  }

  .quoted:hover:not(:disabled) { color: var(--text); }
  .quoted strong { flex: none; }
  .quoted :global(svg) { flex: none; transform: scaleX(-1); }

  .gutter {
    grid-column: 1;
    padding-left: 4px;
  }

  .gutter time {
    display: block;
    opacity: 0;
    font-size: 11px;
    line-height: 22px;
    white-space: nowrap;
  }

  article:hover .gutter time { opacity: 1; }

  time,
  small {
    color: var(--muted);
    font-size: 12px;
  }

  .meta {
    display: flex;
    align-items: baseline;
    gap: 9px;
  }

  .name {
    font-weight: 700;
  }

  .name:hover { text-decoration: underline; }

  .pin {
    display: inline-flex;
    align-items: center;
    gap: 3px;
    color: var(--muted);
    font-size: 12px;
  }

  textarea {
    width: 100%;
    margin-top: 4px;
    padding: 10px 12px;
    border: 1px solid var(--line);
    border-radius: 9px;
    background: var(--side);
    resize: vertical;
  }

  .edit-actions {
    display: flex;
    gap: 8px;
    padding: 4px 0 8px;
  }

  .reactions {
    display: flex;
    flex-wrap: wrap;
    gap: 5px;
    padding: 5px 0 3px;
  }

  .reactions button {
    padding: 2px 9px;
    border: 1px solid var(--line);
    border-radius: 8px;
    background: var(--raised);
    font-size: 14px;
  }

  .reactions button[aria-pressed='true'] {
    border-color: var(--accent);
    background: color-mix(in oklab, var(--accent) 24%, transparent);
    animation: pop 0.22s ease-out;
  }

  .reactions span {
    font-size: 13px;
    font-weight: 650;
  }

  .tools {
    position: absolute;
    top: -16px;
    right: 20px;
    z-index: 1;
    display: flex;
    align-items: center;
    gap: 2px;
    padding: 2px;
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--raised);
    opacity: 0;
    pointer-events: none;
  }

  article:hover .tools,
  article:focus-within .tools,
  article.busy .tools {
    opacity: 1;
    pointer-events: auto;
  }

  .tools .icon-btn {
    width: 30px;
    height: 28px;
  }

  .tools span {
    padding: 0 8px;
    font-size: 14px;
  }

  .tools .btn {
    padding: 3px 10px;
    font-size: 14px;
  }

  .btn.danger {
    background: var(--alert);
    color: var(--alert-ink);
  }
</style>
