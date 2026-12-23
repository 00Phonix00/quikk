<script lang="ts">
  import { app } from '../app.svelte'
  import Modal from './Modal.svelte'

  interface Target { key: string; label: string; where: string; go: () => void }

  let query = $state('')
  let choice = $state(0)

  const targets = $derived<Target[]>([
    ...app.data.servers.flatMap((s) =>
      s.categories.flatMap((c) => c.channels).map((c) => ({
        key: c.id,
        label: c.kind === 'text' ? `#${c.name}` : c.name,
        where: s.name,
        go: () => app.openChannel(s.id, c.id),
      })),
    ),
    ...app.data.friends.map((id) => ({ key: `dm:${id}`, label: app.user(id).name, where: 'Direct message', go: () => app.openDm(id) })),
  ])
  const found = $derived.by(() => {
    const words = query.toLowerCase().split(/\s+/).filter(Boolean)
    const hits = targets.filter((t) => words.every((w) => `${t.label} ${t.where}`.toLowerCase().includes(w)))
    return hits.sort((a, b) => Number(app.unread(b.key).any) - Number(app.unread(a.key).any)).slice(0, 8)
  })

  function go(target: Target | undefined) {
    if (!target) return
    target.go()
    app.dialog = null
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.isComposing) return
    const step = e.key === 'ArrowDown' ? 1 : e.key === 'ArrowUp' ? -1 : 0
    if (step && found.length) {
      e.preventDefault()
      choice = (choice + step + found.length) % found.length
    } else if (e.key === 'Enter') {
      e.preventDefault()
      go(found[choice])
    }
  }
</script>

<Modal title="Jump to" onclose={() => (app.dialog = null)}>
  <!-- svelte-ignore a11y_autofocus -->
  <input autofocus role="combobox" aria-expanded="true" aria-controls="jump-list" aria-activedescendant={found[choice] ? `jump-${choice}` : undefined} aria-label="Channel or person" placeholder="Channel or person" bind:value={query} oninput={() => (choice = 0)} {onkeydown} />
  <div id="jump-list" role="listbox" aria-label="Results">
    {#each found as target, i (target.key)}
      <button id="jump-{i}" role="option" aria-selected={i === choice} tabindex="-1" onclick={() => go(target)}>
        <strong class="truncate">{target.label}</strong><span class="truncate">{target.where}</span>
      </button>
    {:else}
      <p>Nothing matches “{query}”.</p>
    {/each}
  </div>
</Modal>

<style>
  input {
    width: 100%;
    padding: 11px 14px;
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--side);
  }

  #jump-list { min-height: 300px; }

  button {
    display: flex;
    justify-content: space-between;
    gap: 14px;
    width: 100%;
    padding: 8px 10px;
    border-radius: 8px;
    text-align: left;
  }

  button:hover,
  button[aria-selected='true'] {
    background: var(--active);
  }

  span,
  p {
    color: var(--muted);
  }

  p { padding: 8px 10px; }
</style>
