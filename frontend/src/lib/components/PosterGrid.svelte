<script>
  // Poster grid shown while the search box is empty, modelled on Plex
  // Unavailable Manager's Search grid:
  //   - the titles of the mapped Plex libraries and of Silo, whichever are set
  //     up, for the selected type (Shows, Movies or Collections). A title on
  //     both, or in HD and 4K, is one poster with badges;
  //   - the list comes from the server's cache (read again after the
  //     "library cache hours" setting, or with the refresh button);
  //   - posters are added 90 at a time as the page scrolls near the end;
  //   - order starts at the Settings default for the type, and the picker
  //     changes it for this visit.
  // Tapping a poster calls onPick(item, type).
  import { api } from '../api.js';
  import Icon from './Icon.svelte';

  let { type = 'tv', defaultSorts = {}, onPick } = $props();

  const PAGE = 90;
  const SORTS = {
    'title-asc': 'Title A–Z', 'title-desc': 'Title Z–A',
    'released-desc': 'Newest released', 'released-asc': 'Oldest released',
    'added-desc': 'Newest added', 'added-asc': 'Oldest added',
    // Shows only: Plex's "Last Episode Date Added".
    'episode-desc': 'Newest episode added', 'episode-asc': 'Oldest episode added'
  };
  const FALLBACK = { tv: 'episode-desc', movie: 'added-desc', collection: 'added-desc' };
  const NOUNS = { tv: ['show', 'shows'], movie: ['movie', 'movies'], collection: ['collection', 'collections'] };

  // Lists already loaded this visit, per type; the server keeps its own cache.
  const lists = $state({});
  const loading = $state({});
  const errors = $state({});
  // Order picked for this visit, per type (until then: the Settings default).
  const picked = $state({});
  let rendered = $state(PAGE);
  let sentinel = $state(null);
  let now = $state(Date.now());

  const list = $derived(lists[type]);
  const sortOptions = $derived(
    Object.entries(SORTS).filter(([k]) => type === 'tv' || !k.startsWith('episode-'))
      .filter(([k]) => type !== 'collection' || !k.startsWith('released-'))
  );
  const sort = $derived.by(() => {
    const s = picked[type] ?? defaultSorts[type] ?? FALLBACK[type];
    return sortOptions.some(([k]) => k === s) ? s : FALLBACK[type];
  });

  async function load(t, refresh = false) {
    if (loading[t]) return;
    loading[t] = true;
    errors[t] = null;
    try {
      lists[t] = await api.libraryList(t, refresh);
    } catch (e) {
      errors[t] = e.message;
    } finally {
      loading[t] = false;
    }
  }

  // Each type's list is read once per visit (from the server's cache).
  $effect(() => {
    const t = type;
    if (!lists[t] && !loading[t] && !errors[t]) load(t);
  });

  // A new type or order starts again at the top with one page.
  $effect(() => {
    type; sort;
    rendered = PAGE;
  });

  const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });
  function value(it, field) {
    if (field === 'added') return it.addedAt ?? null;
    if (field === 'episode') return it.lastEpisodeAt ?? null;
    if (field === 'released') return it.released || (it.year ? `${it.year}-00-00` : null);
    return it.sortTitle || it.title.toLowerCase();
  }
  // Titles without the date being sorted on always go last; ties fall back
  // to title A–Z (shows on the same last-episode date keep Plex's order).
  const sorted = $derived.by(() => {
    const items = list?.items ?? [];
    const [field, dir] = sort.split('-');
    const sign = dir === 'desc' ? -1 : 1;
    const byTitle = (a, b) => collator.compare(value(a, 'title'), value(b, 'title'));
    return items.slice().sort((a, b) => {
      if (field === 'title') return sign * byTitle(a, b);
      const va = value(a, field), vb = value(b, field);
      if (va == null || vb == null) return va == null && vb == null ? byTitle(a, b) : (va == null ? 1 : -1);
      const c = typeof va === 'number' ? va - vb : (va < vb ? -1 : va > vb ? 1 : 0);
      if (c) return sign * c;
      if (field === 'episode' && a.episodeRank != null && b.episodeRank != null && a.episodeRank !== b.episodeRank) {
        return dir === 'desc' ? a.episodeRank - b.episodeRank : b.episodeRank - a.episodeRank;
      }
      return byTitle(a, b);
    });
  });
  const visible = $derived(sorted.slice(0, rendered));
  const multi = $derived((list?.items ?? []).some((it) => it.libs.includes('4K')));
  // With both servers read, a title that only one of them has says which.
  const SERVER_NAMES = { plex: 'Plex', silo: 'Silo' };
  const readFrom = $derived((list?.servers ?? []).map((s) => SERVER_NAMES[s]).join(' and ') || 'your servers');
  const onlyOn = (it) => ((list?.servers ?? []).length > 1 && it.servers.length === 1 ? it.servers[0] : null);
  function label(it) {
    const only = onlyOn(it);
    return [it.title, it.libs.length > 1 ? `(in ${it.libs.join(' and ')})` : '', only ? `(only on ${SERVER_NAMES[only]})` : '']
      .filter(Boolean).join(' ');
  }

  // Load more when the end of the grid comes within 600px.
  $effect(() => {
    if (!sentinel) return;
    const io = new IntersectionObserver((entries) => {
      if (entries.some((e) => e.isIntersecting) && rendered < sorted.length) rendered += PAGE;
    }, { rootMargin: '600px' });
    io.observe(sentinel);
    return () => io.disconnect();
  });

  $effect(() => {
    const t = setInterval(() => (now = Date.now()), 60000);
    return () => clearInterval(t);
  });

  function plural(n, one, many) { return `${n.toLocaleString()} ${n === 1 ? one : many}`; }
  function updatedAgo(at) {
    if (!at) return '';
    const mins = Math.max(0, Math.round((now / 1000 - at) / 60));
    if (mins < 1) return 'updated just now';
    if (mins < 60) return `updated ${mins} min ago`;
    const hrs = Math.round(mins / 60);
    if (hrs < 48) return `updated ${hrs} h ago`;
    return `updated ${Math.round(hrs / 24)} days ago`;
  }
  const countText = $derived.by(() => {
    if (!list) return '';
    const [one, many] = NOUNS[type];
    const when = loading[type] ? 'updating…' : updatedAgo(list.cachedAt);
    return [plural(list.items.length, one, many), when].filter(Boolean).join(' · ');
  });

  function meta(it) {
    const parts = [];
    if (it.year) parts.push(it.year);
    if (type === 'tv' && it.childCount) parts.push(plural(it.childCount, 'season', 'seasons'));
    if (type === 'collection' && it.childCount) parts.push(plural(it.childCount, 'title', 'titles'));
    return parts.join(' · ');
  }
  const posterUrl = (thumb) => `/api/library-poster?src=${encodeURIComponent(thumb)}&w=240&h=360`;

  function setSort(e) {
    picked[type] = e.currentTarget.value;
    window.scrollTo({ top: 0, behavior: 'instant' });
  }

  // Taps count on the first try on iPhone: act when the finger lifts if it
  // was a tap (not a scroll); the click that may follow is ignored. Mouse and
  // keyboard use click.
  let touch = null;
  let lastScroll = 0;
  $effect(() => {
    const onScroll = () => { lastScroll = Date.now(); };
    window.addEventListener('scroll', onScroll, { passive: true });
    return () => window.removeEventListener('scroll', onScroll);
  });
  function down(e) {
    touch = e.pointerType === 'mouse' ? null
      : { x: e.clientX, y: e.clientY, y0: window.scrollY, scrolling: Date.now() - lastScroll < 120 };
  }
  function up(e, it) {
    const t = touch;
    touch = null;
    if (!t || e.pointerType === 'mouse' || t.scrolling) return;
    if (Math.hypot(e.clientX - t.x, e.clientY - t.y) > 10 || Math.abs(window.scrollY - t.y0) > 10) return;
    e.preventDefault();
    tapped = it.id;
    onPick?.(it, type);
  }
  let tapped = null;
  function click(it) {
    if (tapped === it.id) { tapped = null; return; } // already handled on pointerup
    onPick?.(it, type);
  }
</script>

<section class="lib">
  <div class="grid-tools">
    <span class="count tertiary" aria-live="polite"
      title={list?.cachedAt ? `List read from ${readFrom} ${new Date(list.cachedAt * 1000).toLocaleString()}. Use ↻ to read it again.` : ''}>
      {countText}
    </span>
    <span class="spacer"></span>
    <label class="sort-pick" title="Sort">
      <span class="sort-label">{SORTS[sort]}</span>
      <Icon name="chevron" size={14} />
      <select value={sort} onchange={setSort} aria-label="Sort">
        {#each sortOptions as [k, label] (k)}
          <option value={k}>{label}</option>
        {/each}
      </select>
    </label>
    <button type="button" class="icon-btn reload" class:busy={loading[type]} disabled={loading[type]}
      onclick={() => load(type, true)}
      title="Read the library list again" aria-label="Read the library list again">
      <Icon name="refresh" size={16} />
    </button>
  </div>

  {#each list?.warnings ?? [] as w}
    <p class="grid-warn" role="status">{w} Its titles are not shown.</p>
  {/each}

  {#if errors[type] && !list}
    <div class="empty">{errors[type]}</div>
  {:else if !list}
    <div class="grid-loading" role="status">
      <div class="spinner"></div>
      <span class="tertiary">Loading {NOUNS[type][1]}…</span>
    </div>
  {:else if list.items.length === 0}
    <div class="empty">No {NOUNS[type][1]} in your libraries.</div>
  {:else}
    <div class="poster-grid">
      {#each visible as it (it.id)}
        <button type="button" class="poster-card"
          aria-label={label(it)}
          onpointerdown={down} onpointerup={(e) => up(e, it)} onpointercancel={() => (touch = null)}
          onclick={() => click(it)}>
          <div class="poster">
            <span class="poster__fallback">{it.title}</span>
            {#if it.thumb}
              <img src={posterUrl(it.thumb)} alt="" loading="lazy" onerror={(e) => e.currentTarget.remove()} />
            {/if}
            {#if multi}
              <span class="badges">{#each it.libs as l (l)}<span class="badge">{l}</span>{/each}</span>
            {/if}
            {#if onlyOn(it)}
              <span class="badge only {onlyOn(it)}" title={`Only on ${SERVER_NAMES[onlyOn(it)]}`}>{SERVER_NAMES[onlyOn(it)]}</span>
            {/if}
          </div>
          <span class="poster-card__title">{it.title}</span>
          <span class="poster-card__meta tertiary">{meta(it)}</span>
        </button>
      {/each}
    </div>
    {#if errors[type]}<div class="empty small">{errors[type]}</div>{/if}
  {/if}
  <div class="grid-sentinel" bind:this={sentinel}></div>
</section>

<style>
  .lib { margin-top: 4px; }
  .grid-tools { display: flex; align-items: center; gap: 10px; margin: 6px 0 14px; min-height: 32px; }
  .count { font-size: 13px; }
  .spacer { flex: 1; }
  .sort-pick {
    position: relative; display: inline-flex; align-items: center; gap: 6px;
    border: 1px solid var(--border); border-radius: var(--radius-sm); padding: 5px 10px;
    font-size: 13px; color: var(--text-secondary); background: var(--bg-input); cursor: pointer;
  }
  .sort-pick:focus-within { border-color: var(--accent); }
  .sort-pick select {
    position: absolute; inset: 0; width: 100%; height: 100%; opacity: 0; cursor: pointer;
    font-size: 16px; /* 16px stops iOS zooming in */
  }
  .icon-btn.reload {
    display: inline-flex; align-items: center; justify-content: center;
    width: 32px; height: 32px; border-radius: var(--radius-sm);
    background: transparent; border: 1px solid var(--border); color: var(--text-secondary);
  }
  .icon-btn.reload:hover:not(:disabled) { color: var(--text); }
  .icon-btn.reload.busy :global(svg) { animation: spin 1s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }

  /* Posters: same sizes as Plex Unavailable Manager. */
  .poster-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(104px, 1fr)); gap: 16px 12px; }
  @media (min-width: 900px) {
    .poster-grid { grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 22px 18px; }
  }
  .poster-card {
    display: flex; flex-direction: column; gap: 6px; color: var(--text); background: none;
    border: 0; padding: 0; text-align: left; cursor: pointer; min-width: 0;
    -webkit-tap-highlight-color: transparent; touch-action: manipulation;
  }
  .poster {
    position: relative; aspect-ratio: 2 / 3; border-radius: 8px; overflow: hidden;
    background: var(--bg-elevated); display: flex; align-items: flex-end;
  }
  .poster img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
  .poster__fallback { padding: 8px; font-size: 12px; font-weight: 700; line-height: 1.15; color: rgba(255,255,255,.9); }
  .badges { position: absolute; top: 6px; left: 6px; display: flex; gap: 4px; z-index: 1; }
  .badge {
    font-size: 10px; font-weight: 800; letter-spacing: .04em; padding: 2px 5px; border-radius: 4px;
    background: rgba(0,0,0,.72); color: #fff;
  }
  .badge.only { position: absolute; right: 6px; bottom: 6px; z-index: 1; }
  .badge.only.plex { color: #e5a00d; }
  .badge.only.silo { color: #8fa8ff; }
  .grid-warn { font-size: 13px; color: var(--warning); margin: 0 0 14px; }
  /* Hover outline only where there is a real pointer: on iPhone a :hover
     change can eat the first tap. */
  @media (hover: hover) { .poster-card:hover .poster { outline: 2px solid var(--accent); outline-offset: 2px; } }
  .poster-card:focus-visible .poster { outline: 2px solid var(--accent); outline-offset: 2px; }
  .poster-card__title { font-size: 13px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .poster-card__meta { font-size: 12px; margin-top: -4px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-height: 1em; }
  .grid-sentinel { height: 1px; }
  .empty { padding: 40px 0; text-align: center; color: var(--text-tertiary); }
  .empty.small { padding: 12px 0; font-size: 13px; }
  .grid-loading { display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 48px 0; }
</style>
