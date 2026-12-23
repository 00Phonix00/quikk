<script lang="ts">
  import { app } from './lib/app.svelte'
  import ChatView from './lib/components/ChatView.svelte'
  import CreateChannel from './lib/components/CreateChannel.svelte'
  import CreateServer from './lib/components/CreateServer.svelte'
  import FriendsView from './lib/components/FriendsView.svelte'
  import HomeSidebar from './lib/components/HomeSidebar.svelte'
  import QuickSwitcher from './lib/components/QuickSwitcher.svelte'
  import ServerRail from './lib/components/ServerRail.svelte'
  import ServerSidebar from './lib/components/ServerSidebar.svelte'
  import SettingsDialog from './lib/components/SettingsDialog.svelte'
  import UserPanel from './lib/components/UserPanel.svelte'
  import VoiceView from './lib/components/VoiceView.svelte'

  $effect(() => app.save())
  $effect(() => {
    document.documentElement.dataset.theme = app.data.theme
  })

  const title = $derived(app.dmUser?.name ?? (app.channel ? `${app.channel.name}, ${app.server?.name}` : 'Friends'))

  function onkeydown(e: KeyboardEvent) {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault()
      app.dialog = app.dialog === 'switcher' ? null : 'switcher'
    } else if (e.key === 'Escape') app.navOpen = false
  }
</script>

<svelte:head><title>{title} | Quikk</title></svelte:head>
<svelte:window {onkeydown} />

<div class="shell">
  <div class={['nav', { open: app.navOpen }]}>
    <ServerRail />
    <div class="sidebar">
      {#if app.server}<ServerSidebar server={app.server} />{:else}<HomeSidebar />{/if}
      <UserPanel />
    </div>
  </div>
  {#if app.navOpen}<button class="backdrop" aria-label="Close navigation" onclick={() => (app.navOpen = false)}></button>{/if}

  <main>
    {#if app.channel?.kind === 'voice' && app.server}
      <VoiceView channel={app.channel} serverId={app.server.id} />
    {:else if app.conversationId}
      {#key app.conversationId}<ChatView conversationId={app.conversationId} />{/key}
    {:else}
      <FriendsView />
    {/if}
  </main>
</div>

{#if app.dialog === 'server'}<CreateServer />
{:else if app.dialog === 'settings'}<SettingsDialog />
{:else if app.dialog === 'switcher'}<QuickSwitcher />
{:else if app.dialog}<CreateChannel categoryId={app.dialog.categoryId} />{/if}

<style>
  .shell {
    display: flex;
    height: 100dvh;
  }

  .nav {
    display: flex;
    flex: none;
  }

  .sidebar {
    display: flex;
    flex-direction: column;
    width: 256px;
    background: var(--side);
  }

  main {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
    background: var(--main);
  }

  @media (max-width: 860px) {
    .nav {
      position: fixed;
      inset: 0 auto 0 0;
      z-index: 10;
      max-width: calc(100vw - 40px);
      translate: -100%;
      visibility: hidden;
      transition: translate 0.2s ease-out, visibility 0.2s;
    }

    .nav.open {
      translate: 0;
      visibility: visible;
      box-shadow: var(--shadow);
    }

    .sidebar {
      flex: 1;
      min-width: 0;
    }

    .backdrop {
      position: fixed;
      inset: 0;
      z-index: 9;
      background: var(--scrim);
    }
  }
</style>
