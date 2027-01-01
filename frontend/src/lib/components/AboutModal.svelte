<script>
  // About, opened from the version number in the title bar.
  import AboutContent from './AboutContent.svelte';
  import Icon from './Icon.svelte';
  import { modalFocus } from '../modalFocus.js';
  let { onClose } = $props();
  function onKeydown(e) {
    if (e.key === 'Escape') { e.preventDefault(); onClose?.(); }
  }
</script>

<svelte:window onkeydown={onKeydown} />

<div class="backdrop" role="presentation" onclick={(e) => { if (e.target === e.currentTarget) onClose?.(); }}>
  <div class="modal" role="dialog" aria-modal="true" use:modalFocus aria-labelledby="about-title">
    <header>
      <div class="title" id="about-title">About</div>
      <button class="icon-btn" onclick={() => onClose?.()} title="Close" aria-label="Close"><Icon name="close" /></button>
    </header>
    <div class="body"><AboutContent /></div>
  </div>
</div>

<style>
  .backdrop {
    position: fixed; inset: 0; z-index: 200; background: rgba(0,0,0,0.55);
    display: flex; align-items: center; justify-content: center; padding: 20px;
  }
  .modal {
    background: var(--bg-elevated); border: 1px solid var(--border); border-radius: 12px;
    width: 600px; max-width: 100%; max-height: calc(100dvh - 40px);
    display: flex; flex-direction: column; overflow: hidden; box-shadow: 0 20px 60px rgba(0,0,0,.5);
  }
  header { display: flex; align-items: center; padding: 14px 18px; border-bottom: 1px solid var(--border-subtle); }
  .title { font-weight: 600; font-size: 16px; flex: 1; }
  .icon-btn { background: transparent; border: none; color: var(--text-secondary); display: inline-flex; padding: 4px; }
  .icon-btn:hover { color: var(--text); }
  .body { padding: 18px; overflow-y: auto; min-height: 0; }
  @media (max-width: 640px) {
    .backdrop { padding: max(10px, env(safe-area-inset-top)) 10px max(10px, env(safe-area-inset-bottom)); }
    .modal { max-height: 100%; }
  }
</style>
