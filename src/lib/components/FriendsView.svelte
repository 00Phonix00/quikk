<script lang="ts">
  import MessageCircle from '@lucide/svelte/icons/message-circle'
  import Users from '@lucide/svelte/icons/users'
  import { app } from '../app.svelte'
  import { fullName } from '../names'
  import Avatar from './Avatar.svelte'
  import TopBar from './TopBar.svelte'

  let all = $state(false)
  let query = $state('')
  const friends = $derived(
    app.data.friends
      .map((id) => app.user(id))
      .filter((u) => (all || u.presence !== 'offline') && fullName(u).toLowerCase().includes(query.trim().toLowerCase())),
  )
</script>

<TopBar title="Friends">
  {#snippet icon()}<Users size={20} />{/snippet}
  <div class="tabs">
    <button aria-pressed={!all} onclick={() => (all = false)}>Online</button>
    <button aria-pressed={all} onclick={() => (all = true)}>All</button>
  </div>
</TopBar>

<div class="page">
  <input bind:value={query} placeholder="Search friends" aria-label="Search friends" />
  <h2>{all ? 'All friends' : 'Online'} ({friends.length})</h2>
  {#each friends as user (user.id)}
    <button class="friend" onclick={() => app.openDm(user.id)}>
      <Avatar {user} size={42} presence />
      <span class="text">
        <strong>{user.name}<span class="tag">#{user.tag}</span></strong>
        <span class="truncate">{user.activity ?? user.bio}</span>
      </span>
      <MessageCircle size={20} />
    </button>
  {:else}
    <p>{query.trim() ? `No friends match “${query}”.` : app.data.friends.length ? 'No friends are online right now.' : 'No friends yet.'}</p>
  {/each}
</div>

<style>
  .page {
    --under: var(--main);
    flex: 1;
    padding: 18px 20px;
    overflow-y: auto;
  }

  .tabs {
    display: flex;
    gap: 4px;
  }

  .tabs button {
    padding: 5px 13px;
    border-radius: 8px;
    color: var(--muted);
    font-weight: 600;
  }

  .tabs button[aria-pressed='true'] {
    background: var(--active);
    color: var(--text);
  }

  input {
    width: 100%;
    padding: 10px 14px;
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--side);
  }

  h2 {
    padding: 20px 10px 8px;
    color: var(--muted);
    font-size: 14px;
    font-weight: 650;
  }

  .friend {
    display: flex;
    align-items: center;
    gap: 14px;
    width: 100%;
    padding: 10px;
    border-radius: 11px;
    text-align: left;
  }

  .friend:hover { background: var(--hover); }
  .friend > :global(svg) { flex: none; color: var(--muted); }

  .text {
    display: grid;
    flex: 1;
    min-width: 0;
    line-height: 1.35;
  }

  .text span,
  p {
    color: var(--muted);
  }

  p { padding: 10px; }
</style>
