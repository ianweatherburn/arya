<script>
  // The Flip toggle in a gallery's header: arms a one-off mirror of the next
  // image that is clicked (Alt-click does the same without it). While it is
  // on, thumbnails show mirrored so the result is visible before saving; the
  // gallery turns it off once an image is clicked, and on again if that save
  // is cancelled or fails. It never applies to the buttons that save several
  // images at once.
  import Icon from './Icon.svelte';
  let { active = $bindable(false) } = $props();
</script>

<button
  class="flip-btn"
  class:active
  aria-pressed={active}
  title={active ? 'Cancel flip' : 'Flip the next image you save (or Alt-click)'}
  onclick={() => (active = !active)}
><Icon name="flip" size={14} /> Flip</button>

<style>
  .flip-btn {
    display: inline-flex; align-items: center; gap: 5px; flex-shrink: 0;
    background: var(--bg-elevated); color: var(--text-secondary);
    border: 1px solid var(--border); border-radius: var(--radius-sm);
    padding: 5px 10px; font-size: 12px;
  }
  .flip-btn:hover { color: var(--text); }
  .flip-btn.active { background: var(--accent-fill); border-color: var(--accent-fill); color: #fff; }
</style>
