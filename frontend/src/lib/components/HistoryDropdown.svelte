<script>
  import Icon from './Icon.svelte';
  import { MEDIA_TYPES } from '../constants.js';

  let { history = [], onSelect, onRemove, onClear, onClose } = $props();

  function iconFor(mediaType) {
    return MEDIA_TYPES.find((t) => t.id === mediaType)?.icon ?? 'film';
  }

  // Close on any click that lands outside the dropdown. The listener is
  // attached on the next tick so the very click that opened the dropdown does
  // not immediately close it. It also ignores taps on the trigger buttons
  // (marked data-history-trigger) so toggling stays reliable on touch.
  $effect(() => {
    let handler;
    const id = setTimeout(() => {
      handler = (e) => {
        if (e.target.closest('.history')) return;
        if (e.target.closest('[data-history-trigger]')) return;
        onClose?.();
      };
      document.addEventListener('click', handler);
    }, 0);

    return () => {
      clearTimeout(id);
      if (handler) document.removeEventListener('click', handler);
    };
  });
</script>

<div class="history" role="listbox" aria-label="Search history">
  <div class="history-head">
    <div>
      <div class="history-title">Search history</div>
      <div class="tertiary history-count">{history.length} {history.length === 1 ? 'item' : 'items'}</div>
    </div>
    <button class="btn-ghost btn" onclick={() => onClear?.()}>Clear</button>
  </div>

  <div class="history-list">
    {#each history as item (item.id)}
      <div class="history-row">
        <button class="history-pick" onclick={() => onSelect?.(item)}>
          <Icon name={iconFor(item.mediaType)} size={14} />
          <span class="history-text">{item.searchText}</span>
        </button>
        <button class="history-remove" title="Remove" onclick={() => onRemove?.(item)}>
          <Icon name="close" size={13} />
        </button>
      </div>
    {/each}
  </div>
</div>

<style>
  .history {
    position: absolute;
    top: calc(100% + 6px);
    right: 0;
    width: 320px;
    max-width: 90vw;
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    border-radius: var(--radius);
    box-shadow: 0 12px 40px rgba(0,0,0,.5);
    z-index: 50;
    overflow: hidden;
  }
  .history-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 10px 12px;
    border-bottom: 1px solid var(--border-subtle);
  }
  .history-title { font-weight: 600; }
  .history-count { font-size: 12px; }
  .history-list { max-height: 300px; overflow-y: auto; padding: 4px; }
  .history-row {
    display: flex;
    align-items: center;
  }
  .history-row:hover { background: var(--bg-input); border-radius: 5px; }
  .history-pick {
    flex: 1;
    display: flex;
    align-items: center;
    gap: 8px;
    background: transparent;
    border: none;
    color: var(--text);
    padding: 8px 8px;
    text-align: left;
    min-width: 0;
  }
  .history-text { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .history-remove {
    background: transparent;
    border: none;
    color: var(--text-tertiary);
    padding: 6px 8px;
  }
  .history-remove:hover { color: var(--danger-text); }
</style>
