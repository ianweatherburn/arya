<script>
  // The magnifying glass in the corner of a gallery image: shows it large.
  // It sits beside the tile's own button, not in it: a tap on that saves.
  import Icon from './Icon.svelte';
  let { label, onclick } = $props();
</script>

<button type="button" class="zoom" {onclick} aria-label={`View ${label} large`} title="View large">
  <Icon name="zoomIn" size="62%" />
</button>

<style>
  .zoom {
    position: absolute; right: 7px; bottom: 7px; z-index: 1;
    width: clamp(22px, 17%, 32px); aspect-ratio: 1; padding: 0;
    display: flex; align-items: center; justify-content: center;
    border: 1px solid rgba(255, 255, 255, 0.28); border-radius: 50%;
    background: rgba(15, 18, 21, 0.78); color: #fff; cursor: zoom-in;
    touch-action: manipulation; -webkit-tap-highlight-color: transparent;
  }
  /* On a touch screen a near miss would save the image: a larger area. */
  @media (pointer: coarse) { .zoom::after { content: ''; position: absolute; inset: -9px -7px -7px -9px; } }
  @media (hover: hover) { .zoom:hover { background: var(--accent-fill); border-color: transparent; } }
</style>
