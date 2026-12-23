<script lang="ts">
  import Plus from '@lucide/svelte/icons/plus'
  import { app } from '../app.svelte'
  import Logo from './Logo.svelte'

  const dmPings = $derived(app.data.dms.reduce((sum, id) => sum + app.unread(`dm:${id}`).pings, 0))
</script>

<nav aria-label="Servers">
  <button class={['tile home', { active: !app.serverId }]} aria-current={!app.serverId || undefined} title="Friends and messages" aria-label="Friends and messages" onclick={() => app.openHome()}>
    <span class="shape"><span class="inner"><Logo size={26} /></span></span>
    {#if dmPings}<span class="badge">{dmPings}</span>{/if}
  </button>
  <hr />
  {#each app.data.servers as server (server.id)}
    {const unread = $derived(app.serverUnread(server))}
    {const active = $derived(app.serverId === server.id)}
    <button class={['tile', { active }]} aria-current={active || undefined} title={server.name} aria-label={server.name} onclick={() => app.openServer(server.id)}>
      {#if unread.any && !active}<span class="pip"></span>{/if}
      <span class="shape"><span class="inner">{server.short}</span></span>
      {#if unread.pings}<span class="badge">{unread.pings}</span>{/if}
    </button>
  {/each}
  <button class="tile add" title="Create a server" aria-label="Create a server" onclick={() => (app.dialog = 'server')}>
    <span class="shape"><span class="inner"><Plus size={22} /></span></span>
  </button>
</nav>

<style>
  nav {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 10px;
    width: 76px;
    flex: none;
    padding: 14px 0;
    background: var(--rail);
    overflow-y: auto;
    scrollbar-width: none;
  }

  hr {
    width: 28px;
    margin: 2px 0;
    border: 0;
    border-top: 2px solid var(--line);
    flex: none;
  }

  .tile {
    position: relative;
    width: 100%;
    padding: 0 13px;
    flex: none;
  }

  .tile:focus-visible {
    outline-offset: -3px;
    border-radius: 12px;
  }

  .shape {
    display: grid;
    place-items: center;
    height: 46px;
    border-radius: 13px;
    background: var(--raised);
    color: var(--muted);
    transform: skewX(-9deg);
    transition: background 0.15s, color 0.15s;
  }

  .inner {
    display: grid;
    transform: skewX(9deg);
    font: 750 17px/1 var(--display);
  }

  .tile:hover .shape {
    background: var(--line);
    color: var(--text);
  }

  .tile.active .shape {
    --logo-cut: var(--accent);
    background: var(--accent);
    color: var(--accent-ink);
  }

  .home:not(.active) .shape {
    color: var(--accent-text);
    --logo-cut: var(--raised);
  }

  .add .shape {
    background: none;
    border: 2px dashed var(--line);
    color: var(--muted);
  }

  .pip {
    position: absolute;
    left: 0;
    top: 50%;
    width: 4px;
    height: 14px;
    margin-top: -7px;
    border-radius: 0 4px 4px 0;
    background: var(--text);
  }

  .badge {
    box-shadow: 0 0 0 3px var(--rail);
    position: absolute;
    right: 7px;
    bottom: -4px;
  }

  .badge,
  :global(.count) {
    min-width: 20px;
    height: 20px;
    padding: 0 6px;
    border-radius: 10px;
    background: var(--accent);
    color: var(--accent-ink);
    font-size: 12px;
    font-weight: 750;
    line-height: 20px;
    text-align: center;
  }
</style>
