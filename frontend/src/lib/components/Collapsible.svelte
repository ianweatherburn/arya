<script>
  // Disclosure section used by the Show Local panel. Content is only rendered
  // while open, so collapsed sections cost no DOM and load no thumbnails.
  import Icon from './Icon.svelte';

  let { title, count = null, open = $bindable(true), nested = false, children } = $props();
</script>

<section class="section" class:nested>
  <button
    type="button"
    class="head"
    aria-expanded={open}
    onclick={() => (open = !open)}
  >
    <span class="chev" class:open><Icon name="chevron" size={16} /></span>
    <span class="title">{title}</span>
    {#if count !== null}<span class="count tertiary">{count}</span>{/if}
  </button>
  {#if open}
    <div class="body">{@render children?.()}</div>
  {/if}
</section>

<style>
  .section { border-top: 1px solid var(--border-subtle); }
  .section.nested { border-top: none; }
  .head {
    display: flex; align-items: center; gap: 6px; width: 100%;
    background: transparent; border: none; color: var(--text);
    padding: 8px 2px; text-align: left; font-weight: 600; font-size: 13px;
  }
  .nested .head { font-weight: 500; padding: 6px 2px; }
  .head:hover .title { color: #fff; }
  .chev { display: inline-flex; color: var(--text-secondary); transform: rotate(-90deg); transition: transform 0.15s; }
  .chev.open { transform: rotate(0deg); }
  .count { font-weight: 400; font-size: 12px; }
  .body { padding: 2px 0 12px 22px; }
  .nested .body { padding: 2px 0 8px 22px; }
</style>
