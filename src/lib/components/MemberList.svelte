<script lang="ts">
  import { app } from '../app.svelte'
  import type { User } from '../types'
  import Avatar from './Avatar.svelte'
  import ProfileCard from './ProfileCard.svelte'

  let profile = $state.raw<{ user: User; anchor: HTMLElement } | null>(null)

  const groups = $derived.by(() => {
    const roles = app.server?.roles ?? [{ name: 'Members', members: app.members.map((u) => u.id) }]
    const here = roles.map((r) => ({ name: r.name, users: r.members.map((id) => app.user(id)).filter((u) => u.presence !== 'offline') }))
    const away = roles.flatMap((r) => r.members).map((id) => app.user(id)).filter((u) => u.presence === 'offline')
    return [...here, { name: 'Offline', users: away }].filter((g) => g.users.length)
  })
</script>

<aside aria-label="Members">
  {#each groups as group (group.name)}
    <h2>{group.name} ({group.users.length})</h2>
    {#each group.users as user (user.id)}
      <button class={{ away: user.presence === 'offline' }} onclick={(e) => (profile = { user, anchor: e.currentTarget })}>
        <Avatar {user} size={34} presence />
        <span class="text">
          <span class="name truncate">{user.name}</span>
          {#if user.activity}<span class="activity truncate">{user.activity}</span>{/if}
        </span>
      </button>
    {/each}
  {/each}
</aside>

{#if profile}
  {#key profile}<ProfileCard {...profile} onclose={() => (profile = null)} />{/key}
{/if}

<style>
  aside {
    width: 240px;
    flex: none;
    padding: 6px 8px 16px;
    border-left: 1px solid var(--line);
    background: var(--side);
    overflow-y: auto;
  }

  h2 {
    padding: 14px 8px 6px;
    color: var(--muted);
    font-size: 13px;
    font-weight: 650;
  }

  button {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    padding: 6px 8px;
    border-radius: 9px;
    text-align: left;
  }

  button:hover {
    background: var(--hover);
  }

  .away :global(.face),
  .away .name {
    opacity: 0.6;
  }

  .text {
    display: grid;
    min-width: 0;
    line-height: 1.25;
  }

  .name {
    font-weight: 600;
  }

  .activity {
    color: var(--muted);
    font-size: 13px;
  }

  @media (max-width: 860px) {
    aside {
      position: absolute;
      inset: 0 0 0 auto;
      z-index: 2;
      box-shadow: var(--shadow);
    }
  }
</style>
