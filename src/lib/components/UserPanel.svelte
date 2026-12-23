<script lang="ts">
  import Headphones from '@lucide/svelte/icons/headphones'
  import HeadphoneOff from '@lucide/svelte/icons/headphone-off'
  import Mic from '@lucide/svelte/icons/mic'
  import MicOff from '@lucide/svelte/icons/mic-off'
  import PhoneOff from '@lucide/svelte/icons/phone-off'
  import Settings from '@lucide/svelte/icons/settings'
  import { app } from '../app.svelte'
  import Avatar from './Avatar.svelte'
</script>

<footer>
  {#if app.voice && app.voiceChannel}
    {const { serverId, channelId } = $derived(app.voice)}
    <div class="row call">
      <button class="grow" onclick={() => app.openChannel(serverId, channelId)}>
        <strong>In voice</strong>
        <span class="truncate">{app.voiceChannel.name}</span>
      </button>
      <button class="icon-btn off" title="Leave voice" aria-label="Leave voice" onclick={() => app.leaveVoice()}><PhoneOff size={18} /></button>
    </div>
  {/if}
  <div class="row">
    <Avatar user={app.me} size={34} presence />
    <div class="grow">
      <strong class="truncate">{app.me.name}</strong>
      <span class="truncate">#{app.me.tag}</span>
    </div>
    <button class={['icon-btn', { off: app.muted }]} title={app.muted ? 'Unmute' : 'Mute'} aria-label={app.muted ? 'Unmute' : 'Mute'} onclick={() => app.toggleMute()}>
      {#if app.muted}<MicOff size={18} />{:else}<Mic size={18} />{/if}
    </button>
    <button class={['icon-btn', { off: app.deafened }]} title={app.deafened ? 'Undeafen' : 'Deafen'} aria-label={app.deafened ? 'Undeafen' : 'Deafen'} onclick={() => app.toggleDeafen()}>
      {#if app.deafened}<HeadphoneOff size={18} />{:else}<Headphones size={18} />{/if}
    </button>
    <button class="icon-btn" title="Settings" aria-label="Settings" onclick={() => (app.dialog = 'settings')}><Settings size={18} /></button>
  </div>
</footer>

<style>
  footer {
    --under: var(--rail);
    margin: 8px;
    border-radius: 12px;
    background: var(--rail);
  }

  .row {
    display: flex;
    align-items: center;
    padding: 8px;
  }

  .call {
    border-bottom: 1px solid var(--line);
  }

  .call strong {
    color: var(--online);
  }

  .grow {
    display: grid;
    flex: 1;
    min-width: 0;
    padding-left: 10px;
    text-align: left;
    line-height: 1.25;
    font-size: 14px;
  }

  .call .grow {
    padding-left: 4px;
  }

  .grow span {
    color: var(--muted);
    font-size: 13px;
  }

  .icon-btn {
    width: 30px;
  }
</style>
