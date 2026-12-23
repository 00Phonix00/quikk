<script lang="ts">
  import { EMOJI } from '../emoji'
  import Popover from './Popover.svelte'

  interface Props {
    anchor: HTMLElement
    onpick: (emoji: string) => void
    onclose: () => void
  }
  let { anchor, onpick, onclose }: Props = $props()
  let query = $state('')
  const found = $derived(EMOJI.filter(([, words]) => words.includes(query.trim().toLowerCase())))
</script>

<Popover {anchor} {onclose} label="Pick an emoji">
  <div class="picker">
    <!-- svelte-ignore a11y_autofocus -->
    <input autofocus bind:value={query} placeholder="Search emoji" aria-label="Search emoji" />
    <div class="grid">
      {#each found as [emoji, words] (emoji)}
        <button aria-label={words.split(' ')[0]} title={words.split(' ')[0]} onclick={() => { onpick(emoji); onclose() }}>
          {emoji}
        </button>
      {:else}
        <p>No emoji match “{query}”.</p>
      {/each}
    </div>
  </div>
</Popover>

<style>
  .picker {
    width: 304px;
    padding: 12px;
  }

  input {
    width: 100%;
    padding: 8px 10px;
    border: 1px solid var(--line);
    border-radius: 8px;
    background: var(--side);
  }

  .grid {
    display: grid;
    grid-template-columns: repeat(7, 1fr);
    align-content: start;
    height: 200px;
    margin-top: 10px;
    overflow-y: auto;
  }

  button {
    aspect-ratio: 1;
    border-radius: 8px;
    font-size: 21px;
    line-height: 1;
  }

  button:hover {
    background: var(--active);
  }

  p {
    grid-column: 1 / -1;
    padding: 12px 4px;
    color: var(--muted);
    overflow-wrap: anywhere;
  }
</style>
