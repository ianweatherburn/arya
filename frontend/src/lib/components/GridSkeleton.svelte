<script>
  // Stands in for a gallery's images, or its list of sets, while it loads.
  let { columns = 5, ratio = 2 / 3, rows = 2, sets = false, tall = false, label = 'Loading' } = $props();
</script>

<div role="status" aria-label={label}>
  {#if sets}
    {#each Array(4) as _, i (i)}<div class="shimmer set" class:tall></div>{/each}
  {:else}
    <div class="grid" style:grid-template-columns={`repeat(${columns}, 1fr)`}>
      {#each Array(columns * rows) as _, i (i)}<div class="shimmer tile" style:aspect-ratio={ratio}></div>{/each}
    </div>
  {/if}
</div>

<style>
  .grid { display: grid; gap: 16px; }
  .tile { border-radius: 8px; margin: 2px; }
  .set { height: 62px; border-radius: var(--radius); margin-bottom: 14px; }
  .set.tall { height: 152px; }
  @media (max-width: 640px) { .grid { gap: 8px; } }
</style>
