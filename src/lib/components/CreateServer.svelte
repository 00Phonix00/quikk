<script lang="ts">
  import { app } from '../app.svelte'
  import Modal from './Modal.svelte'

  let name = $state('')

  function submit(e: SubmitEvent) {
    e.preventDefault()
    if (!name.trim()) return
    app.createServer(name.trim())
    app.dialog = null
  }
</script>

<Modal title="Create a server" onclose={() => (app.dialog = null)}>
  <form onsubmit={submit}>
    <!-- svelte-ignore a11y_autofocus -->
    <label class="field">Server name<input autofocus bind:value={name} maxlength="40" placeholder="Sunday Sketch Club" /></label>
    <p>It starts with one text channel and one voice channel.</p>
    <div class="actions"><button class="btn primary" disabled={!name.trim()}>Create server</button></div>
  </form>
</Modal>

<style>
  form { display: grid; gap: 14px; }
  p { color: var(--muted); }
</style>
