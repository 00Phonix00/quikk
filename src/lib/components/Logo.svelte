<script lang="ts">
  let { size = 28 }: { size?: number } = $props()
</script>

<svg width={size} height={size} viewBox="0 0 32 32" aria-hidden="true">
  <path d="M9 3h21l-5 21H14l-7 6 1.4-6H2z" fill="currentColor" />
  <path class="marks" d="M13 9l4 4.5-6 4.5M20 9l4 4.5-6 4.5" />
</svg>

<style>
  .marks {
    fill: none;
    stroke: var(--logo-cut, var(--rail));
    stroke-width: 2.6;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
</style>
