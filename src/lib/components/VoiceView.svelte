<script lang="ts">
  import MicOff from '@lucide/svelte/icons/mic-off'
  import Volume2 from '@lucide/svelte/icons/volume-2'
  import { app } from '../app.svelte'
  import { ME } from '../seed'
  import type { Channel } from '../types'
  import Avatar from './Avatar.svelte'
  import TopBar from './TopBar.svelte'

  let { channel, serverId }: { channel: Channel; serverId: string } = $props()
  const people = $derived(app.data.voiceMembers[channel.id] ?? [])
  const joined = $derived(app.voice?.channelId === channel.id)
</script>

<TopBar title={channel.name} note="Voice preview, no audio is sent">
  {#snippet icon()}<Volume2 size={20} />{/snippet}
</TopBar>

<div class="stage">
  <div class="people">
    {#each people as id (id)}
      {const user = $derived(app.user(id))}
      <div class="person">
        <Avatar {user} size={84} />
        <span class="name">{#if id === ME && app.muted}<MicOff size={15} />{/if}{user.name}</span>
      </div>
    {:else}
      <p>Nobody is here yet.</p>
    {/each}
  </div>
  <div class="controls">
    {#if joined}
      <button class="btn" onclick={() => app.toggleMute()}>{app.muted ? 'Unmute' : 'Mute'}</button>
      <button class="btn" onclick={() => app.toggleDeafen()}>{app.deafened ? 'Undeafen' : 'Deafen'}</button>
      <button class="btn leave" onclick={() => app.leaveVoice()}>Leave voice</button>
    {:else}
      <button class="btn primary" onclick={() => app.joinVoice(serverId, channel.id)}>Join voice</button>
    {/if}
  </div>
</div>

<style>
  .stage {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-height: 0;
    padding: 16px;
  }

  .people {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(240px, 100%), 1fr));
    gap: 12px;
    flex: 1;
    overflow-y: auto;
  }

  .people p {
    place-self: center;
    color: var(--muted);
  }

  .person {
    position: relative;
    display: grid;
    place-items: center;
    min-height: 170px;
    border-radius: 16px;
    background: var(--raised);
  }

  .name {
    position: absolute;
    left: 12px;
    bottom: 12px;
    display: flex;
    align-items: center;
    gap: 6px;
    font-weight: 650;
  }

  .controls {
    display: flex;
    justify-content: center;
    gap: 10px;
    padding-top: 16px;
  }

  .leave {
    background: var(--alert);
    color: var(--alert-ink);
  }

  .leave:hover { background: color-mix(in oklab, var(--alert) 85%, white); }
</style>
