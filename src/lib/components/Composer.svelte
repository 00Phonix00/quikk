<script lang="ts">
  import SendHorizontal from '@lucide/svelte/icons/send-horizontal'
  import Smile from '@lucide/svelte/icons/smile'
  import X from '@lucide/svelte/icons/x'
  import { app } from '../app.svelte'
  import { MAX_TEXT } from '../messages'
  import { fullName } from '../names'
  import { ME } from '../seed'
  import type { Message, User } from '../types'
  import Avatar from './Avatar.svelte'
  import EmojiPicker from './EmojiPicker.svelte'

  interface Props {
    conversationId: string
    placeholder: string
    replyTo: Message | null
    oncancelreply: () => void
  }
  let { conversationId, placeholder, replyTo, oncancelreply }: Props = $props()

  let field: HTMLTextAreaElement
  let picker = $state.raw<HTMLElement | null>(null)
  let query = $state<string | null>(null)
  let choice = $state(0)

  const text = $derived(app.drafts[conversationId] ?? '')
  const matches = $derived.by(() => {
    const q = query?.toLowerCase()
    if (q === undefined) return []
    return app.members.filter((u) => u.id !== ME && u.name.toLowerCase().startsWith(q)).slice(0, 6)
  })

  const current = $derived(matches[choice])

  $effect(() => {
    void conversationId
    void replyTo
    if (matchMedia('(hover: hover)').matches) field.focus()
  })

  function readMention() {
    const before = field.value.slice(0, field.selectionStart)
    query = /(?:^|\s)@(\w*)$/.exec(before)?.[1] ?? null
    choice = 0
  }

  function insert(value: string, replaceBefore = 0) {
    const start = field.selectionStart - replaceBefore
    const end = field.selectionEnd
    app.drafts[conversationId] = text.slice(0, start) + value + text.slice(end)
    requestAnimationFrame(() => {
      field.focus()
      field.setSelectionRange(start + value.length, start + value.length)
    })
  }

  function mention(user: User) {
    insert(`@${fullName(user)} `, (query?.length ?? 0) + 1)
    query = null
  }

  function send() {
    if (!text.trim()) return
    app.send(conversationId, text.trim(), replyTo?.id)
    app.drafts[conversationId] = ''
    query = null
    oncancelreply()
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.isComposing) return
    const picked = current
    if (picked) {
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault()
        choice = (choice + (e.key === 'ArrowDown' ? 1 : -1) + matches.length) % matches.length
        return
      }
      if (e.key === 'Enter' || e.key === 'Tab') {
        e.preventDefault()
        mention(picked)
        return
      }
      if (e.key === 'Escape') {
        query = null
        return
      }
    }
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault()
      send()
    } else if (e.key === 'Escape' && replyTo) oncancelreply()
  }
</script>

<div class="wrap">
  {#if matches.length}
    <div class="suggest" id="mention-list" role="listbox" aria-label="People to mention">
      {#each matches as user, i (user.id)}
        <button id="mention-{user.id}" role="option" aria-selected={i === choice} tabindex="-1" onpointerdown={(e) => e.preventDefault()} onclick={() => mention(user)}>
          <Avatar {user} size={24} /><span>{user.name}<span class="tag">#{user.tag}</span></span>
        </button>
      {/each}
    </div>
  {/if}

  {#if replyTo}
    <div class="reply">
      <span class="truncate">Replying to <strong>{app.user(replyTo.authorId).name}</strong></span>
      <button class="icon-btn" aria-label="Cancel reply" onclick={oncancelreply}><X size={16} /></button>
    </div>
  {/if}

  <form class={{ joined: replyTo }} onsubmit={(e) => { e.preventDefault(); send() }}>
    <textarea
      bind:this={field}
      rows="1"
      maxlength={MAX_TEXT}
      {placeholder}
      aria-label={placeholder}
      aria-controls={matches.length ? 'mention-list' : undefined}
      aria-activedescendant={current ? `mention-${current.id}` : undefined}
      value={text}
      oninput={(e) => { app.drafts[conversationId] = e.currentTarget.value; readMention() }}
      onclick={readMention}
      onblur={() => (query = null)}
      {onkeydown}
    ></textarea>
    <button type="button" class="icon-btn" title="Emoji" aria-label="Emoji" aria-expanded={!!picker} onclick={(e) => (picker = e.currentTarget)}><Smile size={21} /></button>
    <button class="send" aria-label="Send message" title="Send message" disabled={!text.trim()}><SendHorizontal size={19} /></button>
  </form>
</div>

{#if picker}<EmojiPicker anchor={picker} onpick={(emoji) => insert(emoji)} onclose={() => (picker = null)} />{/if}

<style>
  .wrap {
    position: relative;
    flex: none;
    padding: 4px 16px max(18px, env(safe-area-inset-bottom));
  }

  form {
    display: flex;
    align-items: flex-end;
    gap: 6px;
    padding: 6px 6px 6px 16px;
    border: 1px solid var(--line);
    border-radius: 13px;
    background: var(--raised);
  }

  form.joined {
    border-radius: 0 0 13px 13px;
  }

  form:focus-within {
    border-color: var(--accent);
  }

  textarea {
    flex: 1;
    min-width: 0;
    max-height: 40vh;
    padding: 7px 0;
    border: 0;
    outline: 0;
    background: none;
    resize: none;
    field-sizing: content;
  }

  textarea::placeholder {
    color: var(--muted);
  }

  .icon-btn,
  .send {
    width: 36px;
    height: 36px;
  }

  .send {
    display: grid;
    place-items: center;
    flex: none;
    border-radius: 9px;
    background: var(--accent);
    color: var(--accent-ink);
  }

  .send:disabled {
    background: transparent;
    color: var(--muted);
  }

  .reply {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 3px 6px 3px 16px;
    border-radius: 13px 13px 0 0;
    background: var(--side);
    color: var(--muted);
    font-size: 14px;
  }

  .suggest {
    position: absolute;
    left: 16px;
    right: 16px;
    bottom: 100%;
    z-index: 3;
    max-width: 380px;
    padding: 6px;
    border: 1px solid var(--line);
    border-radius: 12px;
    background: var(--raised);
    box-shadow: var(--shadow);
  }

  .suggest button {
    display: flex;
    align-items: center;
    gap: 10px;
    width: 100%;
    padding: 6px 8px;
    border-radius: 8px;
    font-weight: 600;
  }

  .suggest button:hover,
  .suggest button[aria-selected='true'] {
    background: var(--active);
  }
</style>
