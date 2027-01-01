<script>
  import Icon from './Icon.svelte';
  import HistoryDropdown from './HistoryDropdown.svelte';
  import { MEDIA_TYPES } from '../constants.js';

  let {
    query = $bindable(''),
    selectedType = $bindable('tv'),
    history = [],
    onSearch,
    onSelectHistory,
    onRemoveHistory,
    onClearHistory
  } = $props();

  let showHistory = $state(false);
  let inputEl;

  // The modifier on Return chooses the media type.
  //   plain Return         -> tv (Shows)
  //   Shift + Return       -> movie (Movies)
  //   Alt/Option + Return  -> collection (Collections)
  function onKeydown(e) {
    if (e.key === 'Enter') {
      e.preventDefault();
      let type = 'tv';
      if (e.shiftKey) type = 'movie';
      else if (e.altKey) type = 'collection';
      selectedType = type;
      showHistory = false;
      onSearch?.();
      return;
    }
    if (e.key === 'ArrowDown' && history.length > 0) {
      e.preventDefault();
      showHistory = true;
    }
  }

  // Global shortcuts:
  //   Cmd/Ctrl+Shift+H  toggles history
  //   /                 scrolls to the top, empties the search box and puts
  //                     the cursor in it
  //   Escape            closes the history (App.svelte handles it otherwise)
  function onWindowKeydown(e) {
    if (e.key === 'Escape') { showHistory = false; return; }
    if ((e.metaKey || e.ctrlKey) && e.shiftKey && e.key.toLowerCase() === 'h') {
      e.preventDefault();
      if (history.length > 0) showHistory = !showHistory;
      return;
    }
    if (e.key === '/' && !e.metaKey && !e.ctrlKey && !e.altKey && !e.isComposing
        && !isTyping(e.target) && pageOnTop()) {
      e.preventDefault(); // keep the "/" out of the box
      query = '';
      showHistory = false;
      // Back to the top of the page, so the search box is fully in view
      // (not left just under the pinned top bar), then into the box.
      window.scrollTo({ top: 0, behavior: 'instant' });
      inputEl?.focus({ preventScroll: true });
    }
  }

  // A "/" typed into a text field (the search box included) is just text.
  function isTyping(el) {
    if (!(el instanceof HTMLElement)) return false;
    if (el.isContentEditable) return true;
    if (el instanceof HTMLTextAreaElement || el instanceof HTMLSelectElement) return true;
    if (el instanceof HTMLInputElement) {
      return !['button', 'checkbox', 'radio', 'range', 'submit', 'reset', 'file', 'color'].includes(el.type);
    }
    return false;
  }

  // Only when nothing covers the page: not while the Mediux / TMDB
  // galleries, the image viewer, Settings or a dialog are open. The top bar
  // is pinned to the top of the window, so whatever is drawn over its
  // middle tells us. (The search box itself may have scrolled out of view
  // with the results; the shortcut scrolls back to the top.)
  function pageOnTop() {
    const probe = document.querySelector('.topbar') ?? inputEl;
    if (!probe) return false;
    const r = probe.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) return false;
    const x = r.left + r.width / 2;
    const y = r.top + r.height / 2;
    if (x < 0 || y < 0 || x >= window.innerWidth || y >= window.innerHeight) return false;
    const top = document.elementFromPoint(x, y);
    return !!top && probe.contains(top);
  }

  function pickType(id) {
    selectedType = id;
    if (query.trim()) onSearch?.();
  }

  // Magnifying glass: run a search using whatever media type is currently
  // selected in the Shows/Movies/Collections picker.
  function triggerSearch(e) {
    e?.stopPropagation();
    if (!query.trim()) return;
    showHistory = false;
    onSearch?.();
  }

  // Clock: toggle the history dropdown. stopPropagation keeps this tap from
  // reaching the dropdown's outside-click handler (which would otherwise close
  // it again on touch devices).
  function toggleHistory(e) {
    e?.stopPropagation();
    if (history.length > 0) showHistory = !showHistory;
  }

  function clear() {
    query = '';
    showHistory = false;
    inputEl?.focus();
  }

  function selectHistory(item) {
    showHistory = false;
    onSelectHistory?.(item);
  }
</script>

<svelte:window onkeydown={onWindowKeydown} />

<div class="header">
  <div class="search-wrap">
    <div class="search-field">
      <button
        class="icon-btn lead"
        onclick={triggerSearch}
        disabled={!query.trim()}
        title="Search"
        aria-label="Search"
      >
        <Icon name="search" />
      </button>
      <input
        class="search-input"
        bind:this={inputEl}
        bind:value={query}
        onkeydown={onKeydown}
        placeholder="Search TMDB for shows, movies, or collections"
        title="Press / anywhere to jump here and start a new search"
        autocomplete="off"
        spellcheck="false"
      />
      {#if history.length > 0}
        <button
          class="icon-btn"
          onclick={toggleHistory}
          data-history-trigger
          title="Search history (⌘⇧H)"
        >
          <Icon name="clock" size={15} />
        </button>
      {/if}
      {#if query}
        <button class="icon-btn" onclick={clear} title="Clear search">
          <Icon name="close" size={15} />
        </button>
      {/if}

      {#if showHistory}
        <HistoryDropdown
          {history}
          onSelect={selectHistory}
          onRemove={onRemoveHistory}
          onClear={() => { onClearHistory?.(); showHistory = false; }}
          onClose={() => (showHistory = false)}
        />
      {/if}
    </div>

    <p class="hint tertiary">
      Return searches Shows · Shift+Return Movies · Alt+Return Collections · / new search
    </p>
  </div>

  <div class="type-picker" role="group" aria-label="Media type">
    {#each MEDIA_TYPES as t (t.id)}
      <button
        class="type-btn"
        class:active={selectedType === t.id}
        onclick={() => pickType(t.id)}
      >
        <Icon name={t.icon} size={15} />
        <span>{t.title}</span>
      </button>
    {/each}
  </div>
</div>

<style>
  .header {
    display: flex;
    gap: 16px;
    align-items: flex-start;
    flex-wrap: wrap;
  }
  .search-wrap { flex: 1; min-width: 280px; }
  .search-field {
    position: relative;
    display: flex;
    align-items: center;
    gap: 8px;
    background: var(--bg-input);
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    padding: 8px 10px;
    color: var(--text-secondary);
  }
  .search-field:focus-within { border-color: var(--accent); }
  .search-input {
    flex: 1;
    background: transparent;
    border: none;
    color: var(--text);
    outline: none;
    font-size: 14px;
  }
  .icon-btn {
    display: inline-flex;
    background: transparent;
    border: none;
    color: var(--text-secondary);
    padding: 2px;
    border-radius: 4px;
  }
  .icon-btn:hover { color: var(--text); background: var(--bg-elevated); }
  .icon-btn:disabled { opacity: 0.5; cursor: default; }
  .icon-btn:disabled:hover { color: var(--text-secondary); background: transparent; }
  .lead { cursor: pointer; }
  .hint { margin: 6px 2px 0; font-size: 12px; }

  .type-picker {
    display: flex;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    overflow: hidden;
    height: fit-content;
  }
  .type-btn {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    background: var(--bg-elevated);
    border: none;
    color: var(--text);
    padding: 9px 14px;
    border-right: 1px solid var(--border);
  }
  .type-btn:last-child { border-right: none; }
  .type-btn:hover { background: #333941; }
  .type-btn.active { background: var(--accent); color: #fff; }

  /* Keyboard shortcuts mean nothing on a touch screen. */
  @media (hover: none) and (pointer: coarse) {
    .hint { display: none; }
  }

  /* Phones: full-width search, then a full-width segmented type picker. */
  @media (max-width: 640px) {
    .header { gap: 10px; }
    .hint { display: none; }
    .search-wrap { flex-basis: 100%; min-width: 0; }
    /* 16px stops iOS Safari zooming the page when the field is focused. */
    .search-input { font-size: 16px; }
    .search-field { padding: 9px 10px; }
    .type-picker { width: 100%; }
    .type-btn { flex: 1; justify-content: center; padding: 9px 6px; }
  }
</style>
