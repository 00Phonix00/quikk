<script lang="ts">
  import { app } from '../app.svelte'
  import { ME } from '../seed'
  import type { User } from '../types'
  import Avatar from './Avatar.svelte'
  import Popover from './Popover.svelte'

  let { user, anchor, onclose }: { user: User; anchor: HTMLElement; onclose: () => void } = $props()
  const role = $derived(app.server?.roles.find((r) => r.members.includes(user.id))?.name)

  function act() {
    if (user.id === ME) app.dialog = 'settings'
    else app.openDm(user.id)
    onclose()
  }
</script>

<Popover {anchor} {onclose} label="Profile of {user.name}">
  <div class="card">
    <div class="band"></div>
    <div class="info">
      <Avatar {user} size={64} presence />
      <h2>{user.name}<span class="tag">#{user.tag}</span></h2>
      {#if role}<p class="muted">{role}</p>{/if}
      {#if user.activity}<p>{user.activity}</p>{/if}
      {#if user.bio}<p class="muted">{user.bio}</p>{/if}
      <button class="btn primary" onclick={act}>{user.id === ME ? 'Edit profile' : 'Message'}</button>
    </div>
  </div>
</Popover>

<style>
  .card {
    --under: var(--raised);
    width: 272px;
  }

  .band {
    height: 60px;
    background: var(--accent);
  }

  .info {
    display: grid;
    gap: 5px;
    justify-items: start;
    margin-top: -32px;
    padding: 0 16px 16px;
  }

  .info :global(.face) {
    box-shadow: 0 0 0 4px var(--raised);
  }

  h2 {
    margin-top: 6px;
    font: 700 20px/1.2 var(--display);
  }

  .muted {
    color: var(--muted);
  }

  .btn {
    width: 100%;
    margin-top: 10px;
  }
</style>
