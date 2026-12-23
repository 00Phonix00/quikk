<script lang="ts">
  import ChevronDown from '@lucide/svelte/icons/chevron-down'
  import Hash from '@lucide/svelte/icons/hash'
  import Plus from '@lucide/svelte/icons/plus'
  import Volume2 from '@lucide/svelte/icons/volume-2'
  import { app } from '../app.svelte'
  import type { Channel, Server } from '../types'
  import Avatar from './Avatar.svelte'

  let { server }: { server: Server } = $props()

  function open(channel: Channel) {
    if (channel.kind === 'voice' && app.voice?.channelId !== channel.id) app.joinVoice(server.id, channel.id)
    app.openChannel(server.id, channel.id)
  }
</script>

<header>
  <h1 class="truncate">{server.name}</h1>
</header>
<nav aria-label="Channels">
  {#each server.categories as category (category.id)}
    {const closed = $derived(app.collapsed[category.id])}
    <div class="category">
      <button class="toggle" aria-expanded={!closed} onclick={() => (app.collapsed[category.id] = !closed)}>
        <span class={['chevron', { closed }]}><ChevronDown size={14} /></span>{category.name}
      </button>
      <button class="icon-btn" title="Create a channel in {category.name}" aria-label="Create a channel in {category.name}" onclick={() => (app.dialog = { categoryId: category.id })}><Plus size={16} /></button>
    </div>
    {#each category.channels as channel (channel.id)}
      {const active = $derived(app.conversationId === channel.id)}
      {const unread = $derived(app.unread(channel.id))}
      <!-- A closed category still shows what needs attention. -->
      {#if !closed || active || unread.any}
        <button class={['channel', { active, unread: unread.any }]} aria-current={active ? 'page' : undefined} onclick={() => open(channel)}>
          {#if channel.kind === 'voice'}<Volume2 size={18} />{:else}<Hash size={18} />{/if}
          <span class="truncate">{channel.name}</span>
          {#if unread.pings}<span class="count">{unread.pings}</span>{/if}
        </button>
      {/if}
      {#if channel.kind === 'voice' && !closed}
        {#each app.data.voiceMembers[channel.id] ?? [] as id (id)}
          <div class="caller"><Avatar user={app.user(id)} size={22} /><span class="truncate">{app.user(id).name}</span></div>
        {/each}
      {/if}
    {/each}
  {/each}
</nav>

<style>
  header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    height: 56px;
    flex: none;
    padding: 0 10px 0 16px;
    border-bottom: 1px solid var(--line);
  }

  h1 {
    font: 700 18px/1.2 var(--display);
  }

  nav {
    flex: 1;
    padding: 6px 8px 16px;
    overflow-y: auto;
  }

  .category {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-top: 12px;
    color: var(--muted);
  }

  .toggle {
    display: flex;
    align-items: center;
    gap: 4px;
    flex: 1;
    padding: 4px 2px;
    font-size: 13px;
    font-weight: 650;
    text-align: left;
  }

  .toggle:hover {
    color: var(--text);
  }

  .chevron {
    display: grid;
    transition: rotate 0.15s;
  }

  .chevron.closed {
    rotate: -90deg;
  }

  .category .icon-btn {
    width: 28px;
    height: 28px;
  }

  .channel {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    margin: 1px 0;
    padding: 7px 8px;
    border-radius: 8px;
    color: var(--muted);
    text-align: left;
  }

  .channel :global(svg) {
    flex: none;
  }

  .channel span:first-of-type {
    flex: 1;
  }

  .channel:hover {
    background: var(--hover);
    color: var(--text);
  }

  .channel.unread {
    color: var(--text);
    font-weight: 700;
  }

  .channel.active {
    background: var(--active);
    color: var(--text);
    font-weight: 600;
  }

  .channel.active :global(svg) {
    color: var(--accent-text);
  }

  .caller {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 4px 8px 4px 34px;
    color: var(--muted);
    font-size: 14px;
  }
</style>
