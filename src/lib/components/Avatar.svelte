<script lang="ts">
  import { faceFor } from '../face'
  import { ME } from '../seed'
  import type { User } from '../types'

  let { user, size = 36, presence = false }: { user: User; size?: number; presence?: boolean } = $props()

  const face = $derived(faceFor(user.id))
  const tone = $derived(user.id === ME ? 'self' : face.tone)
  const eyes = $derived(user.presence === 'offline' ? 'asleep' : face.eyes)
  const mouth = $derived(face.mouth)
</script>

<span class="avatar" style:--size="{size}px">
  <svg class={['face', tone]} viewBox="0 0 40 40" aria-hidden="true">
    <g class="eyes">
      {#if eyes === 'dots'}
        <circle cx="13.5" cy="17" r="2.6" /><circle cx="26.5" cy="17" r="2.6" />
      {:else if eyes === 'tall'}
        <ellipse cx="14" cy="16.5" rx="2.3" ry="4" /><ellipse cx="26" cy="16.5" rx="2.3" ry="4" />
      {:else if eyes === 'happy'}
        <path class="line" d="M10 18.5q3.5-5 7 0M23 18.5q3.5-5 7 0" />
      {:else if eyes === 'wink'}
        <circle cx="13.5" cy="17" r="2.6" /><path class="line" d="M23 17.5h7" />
      {:else}
        <path class="line" d="M10 17q3.5 3.5 7 0M23 17q3.5 3.5 7 0" />
      {/if}
    </g>
    {#if mouth === 'smile'}
      <path class="line" d="M13 25.5q7 6.5 14 0" />
    {:else if mouth === 'grin'}
      <path d="M12.5 24h15a7.5 7.5 0 0 1-15 0z" />
    {:else if mouth === 'smirk'}
      <path class="line" d="M15 27q6 2.5 11-2.5" />
    {:else}
      <ellipse cx="20" cy="27" rx="3" ry="3.4" />
    {/if}
  </svg>
  {#if presence}
    <span class="dot {user.presence}"></span>
    <span class="sr-only">{user.presence}</span>
  {/if}
</span>

<style>
  .avatar {
    position: relative;
    display: inline-block;
    flex: none;
    width: var(--size);
    height: var(--size);
  }

  .face {
    display: block;
    width: 100%;
    height: 100%;
    border-radius: 32%;
    background: var(--tile);
    fill: var(--ink);
  }

  .line {
    fill: none;
    stroke: var(--ink);
    stroke-width: 2.6;
    stroke-linecap: round;
  }

  .self { --tile: var(--accent); --ink: var(--accent-ink); }
  .light { --tile: #e6e6ea; --ink: #141417; }
  .mid { --tile: #8b8b96; --ink: #101013; }
  .dark { --tile: #3a3a43; --ink: #f4f4f6; }

  .eyes {
    transform-origin: 20px 17px;
  }

  :global(button:hover) .eyes {
    animation: blink 0.28s ease-in-out;
  }

  @keyframes blink {
    50% { transform: scaleY(0.1); }
  }

  .dot {
    position: absolute;
    right: -3px;
    bottom: -3px;
    width: max(11px, calc(var(--size) * 0.32));
    aspect-ratio: 1;
    border: 2.5px solid var(--under, var(--side));
    border-radius: 50%;
    background: var(--offline);
  }

  .online { background: var(--online); }
  .idle { background: var(--idle); }
  .busy { background: var(--busy); border-radius: 35%; }
</style>
