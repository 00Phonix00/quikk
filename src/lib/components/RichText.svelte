<script lang="ts">
  import { app } from '../app.svelte'
  import { parse, type Inline } from '../markdown'
  import { fullName } from '../names'

  let { text }: { text: string } = $props()
  const blocks = $derived(parse(text, app.names))
</script>

{#snippet inline(nodes: Inline[])}
  {#each nodes as node}
    {#if node.type === 'text'}{node.value}
    {:else if node.type === 'code'}<code>{node.value}</code>
    {:else if node.type === 'link'}<a href={node.href} target="_blank" rel="noreferrer noopener">{node.href}</a>
    {:else if node.type === 'mention'}<span class={['mention', { self: node.name === fullName(app.me) }]}>@{node.name.slice(0, -5)}</span>
    {:else if node.type === 'bold'}<strong>{@render inline(node.children)}</strong>
    {:else if node.type === 'italic'}<em>{@render inline(node.children)}</em>
    {:else}<s>{@render inline(node.children)}</s>
    {/if}
  {/each}
{/snippet}

{#each blocks as block}
  {#if block.type === 'code'}
    <pre><code>{block.value}</code></pre>
  {:else if block.type === 'quote'}
    <blockquote>{@render inline(block.children)}</blockquote>
  {:else}
    <p>{@render inline(block.children)}</p>
  {/if}
{/each}

<style>
  p,
  blockquote {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }

  blockquote {
    margin: 2px 0;
    padding-left: 12px;
    border-left: 3px solid var(--line);
    color: var(--muted);
  }

  code {
    padding: 1px 5px;
    border-radius: 5px;
    background: var(--side);
    font: 13px/1.5 ui-monospace, 'SF Mono', Menlo, Consolas, monospace;
  }

  pre {
    max-width: 640px;
    margin: 6px 0;
    padding: 10px 14px;
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--side);
    overflow-x: auto;
  }

  pre code {
    padding: 0;
    background: none;
  }

  a {
    color: var(--accent-text);
  }

  .mention {
    padding: 0 4px;
    border-radius: 5px;
    background: var(--active);
    font-weight: 600;
  }

  .mention.self {
    background: var(--accent);
    color: var(--accent-ink);
  }
</style>
