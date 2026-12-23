<script lang="ts">
  import type { Snippet } from 'svelte'

  interface Props {
    anchor: HTMLElement
    label: string
    onclose: () => void
    children: Snippet
  }
  let { anchor, label, onclose, children }: Props = $props()

  /** Opens in the top layer, next to the anchor, kept inside the window. */
  function place(node: HTMLElement) {
    node.showPopover()
    const a = anchor.getBoundingClientRect()
    const { width, height } = node.getBoundingClientRect()
    const below = a.bottom + 8 + height <= window.innerHeight
    const top = below ? a.bottom + 8 : a.top - height - 8
    node.style.left = `${Math.max(8, Math.min(a.right - width, window.innerWidth - width - 8))}px`
    node.style.top = `${Math.max(8, Math.min(top, window.innerHeight - height - 8))}px`
  }
</script>

<div
  class="popover"
  popover="auto"
  role="dialog"
  aria-label={label}
  {@attach place}
  ontoggle={(e) => e.newState === 'closed' && onclose()}
>
  {@render children()}
</div>

<style>
  .popover {
    position: fixed;
    inset: auto;
    margin: 0;
    padding: 0;
    border: 1px solid var(--line);
    border-radius: 14px;
    background: var(--raised);
    color: var(--text);
    box-shadow: var(--shadow);
    overflow: hidden;
  }
</style>
