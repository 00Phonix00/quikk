<script lang="ts">
  import { app } from '../app.svelte'
  import { validName } from '../names'
  import type { Presence } from '../types'
  import Modal from './Modal.svelte'

  let name = $state(app.me.name)
  let bio = $state(app.me.bio ?? '')
  let odd = $state(false)
  let confirming = $state(false)
  const presences: [Presence, string][] = [['online', 'Online'], ['idle', 'Idle'], ['busy', 'Busy'], ['offline', 'Offline']]

  function submit(e: SubmitEvent) {
    e.preventDefault()
    odd = !validName(name.trim())
    if (odd) return
    app.setProfile(name.trim(), bio.trim())
    app.dialog = null
  }

  function reset() {
    app.reset()
    app.dialog = null
  }
</script>

<Modal title="Settings" onclose={() => (app.dialog = null)}>
  <form onsubmit={submit}>
    <label class="field">
      Username
      <span class="name"><input bind:value={name} oninput={() => (odd = false)} maxlength="20" placeholder="What should people call you?" autocomplete="off" spellcheck="false" /><span class="tag">#{app.me.tag}</span></span>
    </label>
    {#if odd}<p role="alert">Use 2 to 20 letters, numbers or underscores.</p>{/if}
    <label class="field">About you<input bind:value={bio} maxlength="120" /></label>
    <div class="actions"><button class="btn primary" disabled={!name.trim()}>Save profile</button></div>
  </form>

  <fieldset>
    <legend>Status</legend>
    {#each presences as [value, label] (value)}
      <label><input type="radio" name="presence" checked={app.me.presence === value} onchange={() => app.setPresence(value)} />{label}</label>
    {/each}
  </fieldset>

  <fieldset>
    <legend>Theme</legend>
    <label><input type="radio" name="theme" checked={app.data.theme === 'dark'} onchange={() => (app.data.theme = 'dark')} />Dark</label>
    <label><input type="radio" name="theme" checked={app.data.theme === 'light'} onchange={() => (app.data.theme = 'light')} />Light</label>
  </fieldset>

  <div class="reset">
    {#if confirming}
      <p>This deletes your messages, servers and settings in this browser.</p>
      <div class="actions">
        <button class="btn" onclick={() => (confirming = false)}>Keep them</button>
        <button class="btn danger" onclick={reset}>Reset demo</button>
      </div>
    {:else}
      <button class="btn" onclick={() => (confirming = true)}>Reset demo</button>
    {/if}
  </div>
</Modal>

<style>
  form { display: grid; gap: 14px; }
  .name { position: relative; }
  .name input { width: 100%; padding-right: 72px; }
  .name span { position: absolute; top: 50%; right: 13px; translate: 0 -50%; }
  form p { color: var(--danger); }
  fieldset { display: flex; flex-wrap: wrap; gap: 8px 18px; margin: 0; padding: 0; border: 0; }
  legend { margin-bottom: 6px; font-weight: 600; }
  fieldset label { display: flex; align-items: center; gap: 7px; }
  input[type='radio'] { accent-color: var(--accent); }
  .reset { padding-top: 16px; border-top: 1px solid var(--line); }
  .reset p { margin-bottom: 10px; color: var(--muted); }
  .danger { background: var(--alert); color: var(--alert-ink); }
</style>
