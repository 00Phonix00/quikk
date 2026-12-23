<script lang="ts">
  import Search from '@lucide/svelte/icons/search'
  import Users from '@lucide/svelte/icons/users'
  import { app } from '../app.svelte'
  import Avatar from './Avatar.svelte'

  function friends() {
    app.openHome()
    app.navOpen = false
  }
</script>

<header>
  <button onclick={() => (app.dialog = 'switcher')}><Search size={16} />Find a chat</button>
</header>
<nav aria-label="Direct messages">
  <button class={['item', { active: !app.conversationId }]} onclick={friends}><Users size={20} /><span>Friends</span></button>
  <h2>Direct messages</h2>
  {#each app.data.dms as id (id)}
    {const user = $derived(app.user(id))}
    {const { pings } = $derived(app.unread(`dm:${id}`))}
    <button class={['item', { active: app.conversationId === `dm:${id}`, unread: pings }]} onclick={() => app.openDm(id)}>
      <Avatar {user} size={32} presence />
      <span class="truncate">{user.name}</span>
      {#if pings}<span class="count">{pings}</span>{/if}
    </button>
  {/each}
</nav>

<style>
  header {
    display: flex;
    align-items: center;
    height: 56px;
    flex: none;
    padding: 0 10px;
    border-bottom: 1px solid var(--line);
  }

  header button {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    padding: 7px 10px;
    border-radius: 8px;
    background: var(--rail);
    color: var(--muted);
  }

  header button:hover {
    color: var(--text);
  }

  nav {
    flex: 1;
    padding: 10px 8px;
    overflow-y: auto;
  }

  h2 {
    padding: 16px 8px 6px;
    color: var(--muted);
    font-size: 13px;
    font-weight: 650;
  }

  .item {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    min-height: 44px;
    margin: 1px 0;
    padding: 5px 8px;
    border-radius: 9px;
    color: var(--muted);
    font-weight: 550;
    text-align: left;
  }

  .item > span.truncate {
    flex: 1;
  }

  .item:hover {
    background: var(--hover);
    color: var(--text);
  }

  .item.active {
    background: var(--active);
    color: var(--text);
  }

  .item.active > :global(svg) {
    color: var(--accent-text);
  }

  .item.unread {
    color: var(--text);
    font-weight: 700;
  }
</style>
