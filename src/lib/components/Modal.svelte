<script lang="ts">
  import type { Snippet } from 'svelte'
  import X from '@lucide/svelte/icons/x'

  interface Props {
    title: string
    onclose: () => void
    children: Snippet
  }
  let { title, onclose, children }: Props = $props()
  let dialog: HTMLDialogElement

  $effect(() => dialog.showModal())
</script>

<dialog
  bind:this={dialog}
  aria-label={title}
  {onclose}
  onpointerdown={(e) => e.target === dialog && dialog.close()}
>
  <div class="body">
    <header>
      <h2>{title}</h2>
      <button class="icon-btn" aria-label="Close" onclick={() => dialog.close()}><X size={18} /></button>
    </header>
    {@render children()}
  </div>
</dialog>

<style>
  dialog {
    width: min(440px, calc(100vw - 24px));
    max-height: calc(100dvh - 24px);
    padding: 0;
    border: 1px solid var(--line);
    border-radius: 16px;
    background: var(--main);
    color: var(--text);
    box-shadow: var(--shadow);
  }

  dialog::backdrop {
    background: var(--scrim);
  }

  .body {
    display: grid;
    gap: 18px;
    padding: 20px;
  }

  header {
    display: flex;
    align-items: center;
    justify-content: space-between;
  }

  h2 {
    font: 700 22px/1.2 var(--display);
  }
</style>
