<script lang="ts">
  import type { Snippet } from 'svelte'
  import Menu from '@lucide/svelte/icons/menu'
  import { app } from '../app.svelte'

  let { icon, title, note, children }: { icon: Snippet; title: string; note?: string; children?: Snippet } = $props()
</script>

<header>
  <button class="icon-btn menu" aria-label="Open navigation" aria-expanded={app.navOpen} onclick={() => (app.navOpen = true)}><Menu size={20} /></button>
  <span class="icon">{@render icon()}</span>
  <h1 class="truncate">{title}</h1>
  <p class="truncate">{note}</p>
  {@render children?.()}
</header>

<style>
  header {
    display: flex;
    align-items: center;
    gap: 4px;
    height: 56px;
    flex: none;
    padding: 0 12px 0 18px;
    border-bottom: 1px solid var(--line);
  }

  .menu { display: none; }

  .icon {
    display: grid;
    margin-right: 6px;
    color: var(--muted);
  }

  h1 {
    font: 700 17px/1.2 var(--display);
  }

  p {
    flex: 1;
    min-width: 0;
    padding: 0 14px;
    color: var(--muted);
    font-size: 14px;
  }

  @media (max-width: 860px) {
    header { padding: 0 8px; }
    .menu { display: inline-grid; }
  }

  @media (max-width: 560px) {
    p { font-size: 0; }
    h1 { flex: 0 1 auto; }
  }
</style>
