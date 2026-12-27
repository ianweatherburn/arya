<script>
  // Edit the genres, collections and labels of a movie or show in every copy
  // of it: the Plex library, the 4K one, and Silo. The three lists show the
  // tags of all ticked copies together; a tag that only some of them have
  // says which. Nothing is written until Save.
  import { api } from '../api.js';
  import { toasts } from '../stores/toast.svelte.js';
  import { isDefaultEnter } from '../dialogKeys.js';
  import Icon from './Icon.svelte';
  import { onMount } from 'svelte';

  let { item, mediaType, onClose } = $props();

  const KINDS = [
    { id: 'genres', label: 'Genres', one: 'genre' },
    { id: 'collections', label: 'Collections', one: 'collection' },
    { id: 'labels', label: 'Labels', one: 'label' }
  ];
  const empty = () => ({ genres: [], collections: [], labels: [] });

  let phase = $state('loading'); // loading | edit | saving
  let error = $state('');
  let targets = $state([]);
  let notes = $state([]);
  let failures = $state([]);     // results of a save that did not fully work
  let ticked = $state({});       // target id -> bool
  let add = $state(empty());
  let remove = $state(empty());
  let text = $state({ genres: '', collections: '', labels: '' });
  let suggestions = $state(empty());
  let openList = $state(null);   // kind whose suggestions are showing
  let active = $state(-1);

  // The same rule as the server: case, spacing and curly quotes don't count.
  const clean = (t) => t.trim().replace(/\s+/g, ' ');
  const key = (t) => clean(t).replace(/[\u2018\u2019]/g, "'").toLowerCase();
  const has = (list, t) => list.some((x) => key(x) === key(t));

  // "Look for it as": for a server that lists the title under another name.
  let showSearch = $state(false);
  let searchTitle = $state('');
  let searchYear = $state('');
  const canSearch = $derived(notes.some((n) => n.notFound));
  const yearInvalid = $derived(searchYear.trim() !== '' && !/^\d{4}$/.test(searchYear.trim()));

  onMount(() => {
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
    load();
    api.tagSuggestions(mediaType).then((s) => (suggestions = s)).catch(() => {});
  });

  // keepTicks: a reload after a save keeps the user's choice of servers.
  async function load(keepTicks = false) {
    phase = 'loading';
    error = '';
    try {
      const [found, settings] = await Promise.all([
        api.tags(mediaType, item.id, {
          title: item.title, year: item.year,
          searchTitle: showSearch ? searchTitle.trim() : '', searchYear: showSearch ? searchYear.trim() : ''
        }),
        api.getSettings().catch(() => ({}))
      ]);
      targets = found.targets;
      notes = found.notes;
      // 4K follows "Always update 4K library", unless it is the only Plex copy.
      const hasHD = targets.some((t) => t.id === 'plex');
      ticked = Object.fromEntries(targets.map((t) => [t.id,
        keepTicks && t.id in ticked ? ticked[t.id]
          : !t.caution && (t.id !== 'plex4k' || !hasHD || !!settings.alwaysUpdate4K)]));
    } catch (e) {
      error = e.message;
    }
    phase = 'edit';
  }

  const chosen = $derived(targets.filter((t) => ticked[t.id]));

  // One chip per tag. `on`: the ticked copies that have it.
  function chips(kind) {
    const byKey = new Map();
    for (const t of chosen) {
      for (const name of t.tags[kind]) {
        const k = key(name);
        if (!byKey.has(k)) byKey.set(k, { name, on: [], fixed: false });
        const c = byKey.get(k);
        c.on.push(t);
        if (kind === 'collections' && has(t.fixedCollections, name)) c.fixed = true;
      }
    }
    const list = [...byKey.values()].map((c) => ({
      ...c,
      partial: c.on.length < chosen.length,
      // Added while some copies already have it: goes to the others.
      adding: has(add[kind], c.name),
      removing: has(remove[kind], c.name)
    }));
    for (const name of add[kind]) {
      if (!byKey.has(key(name))) list.push({ name, on: [], fixed: false, partial: false, adding: true, removing: false });
    }
    return list;
  }

  // Only what changes something on a ticked copy counts.
  const changes = $derived.by(() => {
    const out = { add: empty(), remove: empty(), count: 0 };
    for (const { id } of KINDS) {
      out.add[id] = add[id].filter((n) => chosen.some((t) => !has(t.tags[id], n)));
      out.remove[id] = remove[id].filter((n) => chosen.some((t) => has(t.tags[id], n)));
      out.count += out.add[id].length + out.remove[id].length;
    }
    return out;
  });
  const typed = $derived(KINDS.some((k) => clean(text[k.id])));
  const canSave = $derived(phase === 'edit' && chosen.length > 0 && (changes.count > 0 || typed));

  function addTag(kind, name) {
    name = clean(name);
    if (!name) return;
    // Use the spelling the servers already have.
    name = suggestions[kind].find((s) => key(s) === key(name)) ?? name;
    remove[kind] = remove[kind].filter((x) => key(x) !== key(name));
    const everywhere = chosen.length > 0 && chosen.every((t) => has(t.tags[kind], name));
    if (!everywhere && !has(add[kind], name)) add[kind] = [...add[kind], name];
  }
  function commit(kind, name = text[kind]) {
    addTag(kind, name);
    text[kind] = '';
    active = -1;
  }
  function cross(kind, chip) {
    if (chip.adding) add[kind] = add[kind].filter((x) => key(x) !== key(chip.name));
    else remove[kind] = [...remove[kind], chip.name];
  }
  function undoRemove(kind, chip) {
    remove[kind] = remove[kind].filter((x) => key(x) !== key(chip.name));
  }

  // ---- Suggestions -------------------------------------------------------
  const MAX = 8;
  function matches(kind) {
    const q = key(text[kind]);
    if (!q) return [];
    const usable = suggestions[kind].filter((s) => key(s).includes(q)
      && !has(add[kind], s) && !chosen.every((t) => has(t.tags[kind], s)));
    const starts = (s) => (key(s).startsWith(q) ? 0 : 1);
    return usable.sort((a, b) => starts(a) - starts(b)).slice(0, MAX);
  }
  const options = $derived(openList ? matches(openList) : []);

  // The list hangs below its field, which may be at the end of the dialog.
  const reveal = (node) => node.scrollIntoView({ block: 'nearest' });

  function onInputKey(e, kind) {
    if (e.isComposing) return;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      if (!options.length) return;
      e.preventDefault();
      const n = options.length + 1; // -1: the typed text itself
      active = ((active + 1 + (e.key === 'ArrowDown' ? 1 : n - 1)) % n) - 1;
    } else if (e.key === 'Enter') {
      // With an empty field Enter is the dialog's, and saves.
      if (!clean(text[kind])) return;
      e.preventDefault();
      e.stopPropagation();
      commit(kind, active >= 0 ? options[active] : text[kind]);
    } else if (e.key === 'Escape' && text[kind]) {
      e.preventDefault();
      e.stopPropagation();
      text[kind] = '';
      active = -1;
    }
  }

  // ---- Recently added, remembered on this device --------------------------
  const RECENT_KEY = 'arya.recentTags';
  let recent = $state(readRecent());
  function readRecent() {
    try { return { ...empty(), ...JSON.parse(localStorage.getItem(RECENT_KEY)) }; } catch { return empty(); }
  }
  function remember(added) {
    for (const { id } of KINDS) {
      recent[id] = [...added[id], ...recent[id].filter((r) => !has(added[id], r))].slice(0, 6);
    }
    try { localStorage.setItem(RECENT_KEY, JSON.stringify(recent)); } catch { /* private mode etc. */ }
  }
  const recentFor = (kind) => recent[kind].filter((r) =>
    !has(add[kind], r) && !(chosen.length && chosen.every((t) => has(t.tags[kind], r))));

  // ---- Save --------------------------------------------------------------
  async function save() {
    if (!canSave) return;
    for (const { id } of KINDS) if (clean(text[id])) commit(id);
    if (!changes.count) return;
    const sent = $state.snapshot(changes);
    phase = 'saving';
    error = '';
    failures = [];
    try {
      const { results } = await api.tagsApply({
        mediaType, targets: chosen.map((t) => ({ id: t.id, itemId: t.itemId })), add: sent.add, remove: sent.remove
      });
      const bad = results.filter((r) => r.errors.length);
      if (bad.length < results.length) remember(sent.add);
      if (!bad.length) {
        toasts.success(`Tags of '${item.title}' updated in ${results.map((r) => r.name).join(' and ')}.`);
        onClose?.();
        return;
      }
      // Show what the servers have now. What did not get there stays pending.
      await load(true);
      failures = bad;
    } catch (e) {
      error = e.message;
      phase = 'edit';
    }
  }

  function onWindowKeydown(e) {
    if (e.key === 'Escape') {
      e.preventDefault();
      onClose?.();
    } else if (isDefaultEnter(e) && canSave) {
      e.preventDefault();
      save();
    }
  }
</script>

<svelte:window onkeydown={onWindowKeydown} />

<div class="backdrop" role="presentation" onclick={(e) => { if (e.target.classList.contains('backdrop')) onClose?.(); }}>
  <div class="modal" role="dialog" aria-modal="true" aria-labelledby="tag-editor-title">
    <header class="m-head">
      <div>
        <div class="m-title" id="tag-editor-title">Edit tags</div>
        <div class="muted m-sub">{item.title}{item.year ? ` (${item.year})` : ''}</div>
      </div>
      <button class="icon-btn" onclick={() => onClose?.()} title="Close" aria-label="Close"><Icon name="close" /></button>
    </header>

    <div class="m-body">
      {#if error}<div class="err" role="alert">{error}</div>{/if}
      {#each failures as f (f.id)}
        {#each f.errors as message}<div class="err" role="alert"><strong>{f.name}:</strong> {message}</div>{/each}
      {/each}

      {#if phase === 'loading'}
        <div class="center"><div class="spinner"></div><span class="muted">Reading tags…</span></div>
      {:else if phase === 'saving'}
        <div class="center"><div class="spinner"></div><span class="muted">Saving…</span></div>
      {:else}
        {#each notes as n (n.id)}<div class="warn"><strong>{n.name}:</strong> {n.message}</div>{/each}

        {#if canSearch}
          {#if showSearch}
            <form class="search" onkeydown={(e) => { if (e.key === 'Enter') e.stopPropagation(); }} onsubmit={(e) => { e.preventDefault(); e.stopPropagation(); if (!yearInvalid && searchTitle.trim()) load(true); }}>
              <label class="s-title"><span>Look for it as</span><input class="input" bind:value={searchTitle} /></label>
              <label class="s-year"><span>Year</span>
                <input class="input" class:invalid={yearInvalid} bind:value={searchYear} inputmode="numeric" maxlength="4" placeholder="Any" /></label>
              <button class="btn" disabled={yearInvalid || !searchTitle.trim()}>Search</button>
            </form>
          {:else}
            <button type="button" class="link" onclick={() => { searchTitle = item.title; searchYear = String(item.year ?? ''); showSearch = true; }}>
              Search with a different title or year…</button>
          {/if}
        {/if}

        {#if targets.length}
          <fieldset class="targets">
            <legend>Update</legend>
            {#each targets as t (t.id)}
              <label class="target">
                <input type="checkbox" bind:checked={ticked[t.id]} />
                <span class="t-name">{t.name}</span>
                <span class="tertiary t-item">{t.itemTitle}</span>
              </label>
              {#if t.caution}<div class="warn small">{t.caution}</div>{/if}
            {/each}
          </fieldset>

          {#each KINDS as k (k.id)}
            {@const list = chips(k.id)}
            {@const again = recentFor(k.id)}
            <section class="kind">
              <h3>{k.label}</h3>
              {#if list.length}
                <ul class="chips">
                  {#each list as c (key(c.name))}
                    <li class="chip" class:adding={c.adding} class:removing={c.removing}>
                      <span class="c-name">{c.name}</span>
                      {#if c.partial && !c.adding && !c.removing}
                        <button type="button" class="c-where" onclick={() => addTag(k.id, c.name)}
                          title={`Only on ${c.on.map((t) => t.name).join(' and ')}. Click to add it to the others too.`}
                          aria-label={`${c.name} is only on ${c.on.map((t) => t.name).join(' and ')}: add it to the others`}
                        >{c.on.map((t) => t.name).join(' + ')} only</button>
                      {/if}
                      {#if c.removing}
                        <button type="button" class="c-btn text" onclick={() => undoRemove(k.id, c)} aria-label={`Keep ${c.name}`}>Undo</button>
                      {:else if c.fixed && c.on.length === 1 && !c.adding}
                        <span class="c-auto tertiary" title="Silo fills this collection by itself, so the title can't be taken out here.">auto</span>
                      {:else}
                        <button type="button" class="c-btn" onclick={() => cross(k.id, c)}
                          title={c.adding ? 'Do not add' : `Remove this ${k.one}`}
                          aria-label={c.adding ? `Do not add ${c.name}` : `Remove ${c.name}`}><Icon name="close" size={12} /></button>
                      {/if}
                    </li>
                  {/each}
                </ul>
              {:else}
                <p class="none tertiary">None yet.</p>
              {/if}

              <div class="entry">
                <div class="field">
                  <input class="input" type="text" maxlength="100" autocomplete="off" autocapitalize="words" enterkeyhint="done"
                    placeholder={`Add a ${k.one}`} aria-label={`Add a ${k.one}`}
                    role="combobox" aria-expanded={openList === k.id && options.length > 0} aria-controls={`tags-${k.id}`}
                    aria-activedescendant={openList === k.id && active >= 0 ? `tags-${k.id}-${active}` : undefined}
                    bind:value={text[k.id]}
                    onfocus={() => { openList = k.id; active = -1; }}
                    oninput={() => (active = -1)}
                    onblur={() => { if (openList === k.id) openList = null; }}
                    onkeydown={(e) => onInputKey(e, k.id)} />
                  {#if openList === k.id && options.length}
                    <ul class="options" id={`tags-${k.id}`} role="listbox" use:reveal>
                      {#each options as o, i (o)}
                        <!-- mousedown: before the field loses focus and the list closes. -->
                        <li role="option" id={`tags-${k.id}-${i}`} aria-selected={active === i} class:active={active === i}
                          onmousedown={(e) => { e.preventDefault(); commit(k.id, o); }}>{o}</li>
                      {/each}
                    </ul>
                  {/if}
                </div>
                <button type="button" class="btn" disabled={!clean(text[k.id])} onclick={() => commit(k.id)}>Add</button>
              </div>

              {#if again.length}
                <div class="recent">
                  <span class="tertiary">Recent</span>
                  {#each again as r (r)}
                    <button type="button" class="r-chip" onclick={() => addTag(k.id, r)}>+ {r}</button>
                  {/each}
                </div>
              {/if}
              {#if k.id === 'labels' && ticked.silo}
                <p class="hint tertiary">
                  {targets.find((t) => t.id === 'silo')?.labelsSupported
                    ? 'Silo keeps labels as custom tags, in lower case.'
                    : 'This version of Silo has no custom tags: labels go to Plex only.'}
                </p>
              {/if}
            </section>
          {/each}
        {/if}
      {/if}
    </div>

    <footer class="m-actions">
      {#if phase === 'edit' && targets.length}
        <span class="tertiary count" role="status">
          {!chosen.length ? 'Tick at least one server' : changes.count ? `${changes.count} change${changes.count === 1 ? '' : 's'}` : 'No changes'}
        </span>
      {/if}
      <button class="btn" onclick={() => onClose?.()}>Cancel <kbd>Esc</kbd></button>
      <button class="btn btn-primary" disabled={!canSave} onclick={save}>Save <kbd>↵</kbd></button>
    </footer>
  </div>
</div>

<style>
  .backdrop {
    position: fixed; inset: 0; z-index: 200; padding: 20px;
    background: rgba(0,0,0,0.55);
    display: flex; align-items: center; justify-content: center;
  }
  .modal {
    background: var(--bg-elevated); border: 1px solid var(--border); border-radius: 12px;
    width: 560px; max-width: 100%; max-height: 88vh; max-height: 88dvh;
    display: flex; flex-direction: column; overflow: hidden;
    box-shadow: 0 20px 60px rgba(0,0,0,.5);
  }
  .m-head {
    display: flex; justify-content: space-between; align-items: flex-start;
    padding: 16px 18px; border-bottom: 1px solid var(--border-subtle);
  }
  .m-title { font-weight: 600; font-size: 16px; }
  .m-sub { font-size: 13px; }
  .icon-btn { background: transparent; border: none; color: var(--text-secondary); }
  .icon-btn:hover { color: var(--text); }
  .m-body { padding: 16px 18px; overflow-y: auto; flex: 1; min-height: 0; }
  .m-actions {
    display: flex; align-items: center; justify-content: flex-end; gap: 8px;
    padding: 12px 18px; border-top: 1px solid var(--border-subtle);
  }
  .count { margin-right: auto; font-size: 12px; }
  .center { display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 40px; }
  .err {
    background: rgba(224,82,82,0.12); border: 1px solid var(--danger); color: #f3b4b4;
    padding: 8px 12px; border-radius: 6px; margin-bottom: 10px; font-size: 13px;
  }
  .warn {
    background: rgba(243,156,18,0.12); border: 1px solid var(--warning); color: #f5cf8f;
    padding: 6px 10px; border-radius: 6px; margin-bottom: 10px; font-size: 12px;
  }
  .warn.small { margin: 4px 0 6px 24px; }
  .link { background: none; border: none; padding: 0; margin: 0 0 12px; color: var(--accent); font-size: 12px; }
  .link:hover { text-decoration: underline; }
  .search { display: flex; align-items: flex-end; gap: 8px; margin-bottom: 14px; }
  .search label { display: flex; flex-direction: column; gap: 4px; font-size: 12px; }
  .s-title { flex: 1; min-width: 0; }
  .s-year { width: 76px; }
  .input.invalid { border-color: var(--danger); }

  .targets { border: 1px solid var(--border); border-radius: 8px; padding: 4px 12px 8px; margin: 0 0 16px; min-width: 0; }
  .targets legend { font-size: 12px; color: var(--text-secondary); padding: 0 4px; }
  .target { display: flex; align-items: baseline; gap: 8px; padding: 4px 0; }
  .target input { align-self: center; margin: 0; flex: none; }
  .t-name { font-weight: 500; flex: none; }
  .t-item { font-size: 12px; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

  .kind + .kind { margin-top: 18px; }
  h3 { font-size: 13px; font-weight: 600; margin: 0 0 6px; }
  .none { margin: 0 0 8px; font-size: 13px; }
  .chips { list-style: none; margin: 0 0 8px; padding: 0; display: flex; flex-wrap: wrap; gap: 6px; }
  .chip {
    display: inline-flex; align-items: center; gap: 6px; max-width: 100%;
    background: var(--bg-input); border: 1px solid var(--border); border-radius: 6px;
    padding: 3px 4px 3px 10px; font-size: 13px;
  }
  .c-name { overflow-wrap: anywhere; }
  .chip.adding { border-color: var(--success); background: color-mix(in srgb, var(--success) 12%, var(--bg-input)); }
  .chip.removing { border-style: dashed; border-color: var(--danger); }
  .chip.removing .c-name { text-decoration: line-through; color: var(--text-secondary); }
  .c-btn {
    display: inline-flex; align-items: center; justify-content: center; min-width: 24px; height: 24px; padding: 0;
    background: none; border: none; border-radius: 4px; color: var(--text-secondary);
  }
  .c-btn.text { padding: 0 6px; font-size: 12px; color: var(--accent); }
  .c-btn:hover { background: var(--border); color: var(--text); }
  .c-where {
    background: none; border: 1px solid var(--border); border-radius: 4px; padding: 1px 6px;
    font-size: 11px; color: var(--text-secondary); white-space: nowrap;
  }
  .c-where:hover { border-color: var(--success); color: var(--text); }
  .c-auto { font-size: 11px; padding-right: 6px; }

  .entry { display: flex; gap: 8px; }
  .field { position: relative; flex: 1; min-width: 0; }
  .options {
    position: absolute; z-index: 5; left: 0; right: 0; top: calc(100% + 4px);
    margin: 0; padding: 4px; list-style: none; max-height: 220px; overflow-y: auto;
    background: var(--bg-elevated); border: 1px solid var(--border); border-radius: 6px;
    box-shadow: 0 10px 30px rgba(0,0,0,.5);
  }
  .options li { padding: 6px 8px; border-radius: 4px; font-size: 13px; cursor: pointer; }
  .options li.active { background: var(--accent); color: #fff; }
  @media (hover: hover) { .options li:not(.active):hover { background: #333941; } }
  .recent { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; margin-top: 8px; font-size: 12px; }
  .r-chip {
    background: none; border: 1px dashed var(--border); border-radius: 6px; padding: 3px 8px;
    font-size: 12px; color: var(--text-secondary); max-width: 100%; overflow-wrap: anywhere;
  }
  .r-chip:hover { color: var(--text); border-color: var(--text-secondary); }
  .hint { font-size: 12px; margin: 8px 0 0; }
  kbd {
    font: inherit; font-size: 10px; opacity: 0.65; margin-left: 4px;
    border: 1px solid currentColor; border-radius: 4px; padding: 0 4px;
  }
  @media (hover: none) and (pointer: coarse) { kbd { display: none; } }
  @media (max-width: 640px) {
    .backdrop { padding: 10px; }
    .m-body, .m-head, .m-actions { padding-left: 14px; padding-right: 14px; }
    /* 16px: iOS zooms the page into smaller fields. */
    .input { font-size: 16px; }
    .c-btn { min-width: 32px; height: 32px; }
  }
</style>
