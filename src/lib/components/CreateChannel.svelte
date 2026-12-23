<script lang="ts">
  import { app } from '../app.svelte'
  import type { Channel } from '../types'
  import Modal from './Modal.svelte'

  let { categoryId }: { categoryId: string } = $props()
  let name = $state('')
  let kind = $state<Channel['kind']>('text')
  const finalName = $derived(kind === 'text' ? name.trim().toLowerCase().replace(/\s+/g, '-') : name.trim())

  function submit(e: SubmitEvent) {
    e.preventDefault()
    if (!finalName) return
    app.createChannel(categoryId, finalName, kind)
    app.dialog = null
  }
</script>

<Modal title="Create a channel" onclose={() => (app.dialog = null)}>
  <form onsubmit={submit}>
    <fieldset>
      <legend>Type</legend>
      <label><input type="radio" bind:group={kind} value="text" />Text</label>
      <label><input type="radio" bind:group={kind} value="voice" />Voice</label>
    </fieldset>
    <!-- svelte-ignore a11y_autofocus -->
    <label class="field">Channel name<input autofocus bind:value={name} maxlength="40" /></label>
    {#if finalName && finalName !== name.trim()}<p>It will be called #{finalName}.</p>{/if}
    <div class="actions"><button class="btn primary" disabled={!finalName}>Create channel</button></div>
  </form>
</Modal>

<style>
  form { display: grid; gap: 16px; }
  fieldset { display: flex; gap: 20px; margin: 0; padding: 0; border: 0; }
  legend { margin-bottom: 6px; font-weight: 600; }
  fieldset label { display: flex; align-items: center; gap: 7px; }
  input[type='radio'] { accent-color: var(--accent); }
  p { color: var(--muted); overflow-wrap: anywhere; }
</style>
