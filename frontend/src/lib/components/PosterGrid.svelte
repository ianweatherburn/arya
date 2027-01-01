<script>
  // Poster grid shown while the search box is empty, modelled on Plex
  // Unavailable Manager's Search grid:
  //   - the titles of the mapped Plex libraries and of Silo, whichever are set
  //     up, for the selected type (Shows, Movies or Collections). A title on
  //     both, or in HD and 4K, is one poster with badges;
  //   - the list comes from the server's cache at once, and is read again when
  //     it is older than the "refresh interval" setting (checked every minute
  //     while the grid is on screen) or with the refresh button. A new list
  //     keeps the posters on screen where they are;
  //   - posters are added 90 at a time as the page scrolls near the end;
  //   - order starts at the Settings default for the type, and the picker
  //     changes it for this visit.
  // Tapping a poster calls onPick(item, type).
  import { tick, untrack } from 'svelte';
  import { api } from '../api.js';
  import { fadeIn } from '../fadeIn.js';
  import Icon from './Icon.svelte';

  // The grid stays mounted, hidden, while a title is open, so that going back
  // finds it as it was; active says whether it is on screen.
  let { type = 'tv', defaultSorts = {}, refreshMinutes = 120, active = true, onPick } = $props();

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

  const lastTry = {}; // per type: when the servers were last asked for the list
  const waiting = {}; // per type: a list that arrived while the grid was hidden
  let gridEl = $state(null);

  async function load(t, mode = '') {
    if (loading[t]) return;
    loading[t] = true;
    errors[t] = null;
    try {
      const res = await api.libraryList(t, mode);
      if (mode !== 'cached' || res.warnings?.length) lastTry[t] = Date.now();
      // When it was read, by this device's clock.
      res.readAt = Date.now() - res.ageSeconds * 1000;
      if (active || !lists[t]) await show(t, res);
      else waiting[t] = res;
    } catch (e) {
      errors[t] = e.message;
      lastTry[t] = Date.now();
    } finally {
      loading[t] = false;
    }
    now = Date.now();
  }

  // Puts a list on screen. New titles can move everything below them, so the
  // poster last opened is held in place, or the first in view.
  async function show(t, res) {
    const held = t === type && active && window.scrollY > 0 ? posterInView() : null;
    lists[t] = res;
    if (!held) return;
    const i = sorted.findIndex((it) => it.id === held.id);
    if (i < 0) return;
    rendered = Math.max(rendered, i + PAGE);
    await tick();
    const card = [...gridEl?.children ?? []].find((el) => el.dataset.id === held.id);
    if (card) window.scrollBy({ top: card.getBoundingClientRect().top - held.top, behavior: 'instant' });
  }

  let lastPicked = null;
  function posterInView() {
    const seen = [];
    for (const el of gridEl?.children ?? []) {
      const { top } = el.getBoundingClientRect();
      if (top >= window.innerHeight) break;
      if (top >= 60) seen.push({ id: el.dataset.id, top });
    }
    return seen.find((c) => c.id === lastPicked) ?? seen[0] ?? null;
  }

  // The first look at each type: the cached list straight away, whatever its
  // age; refreshIfDue then reads the servers again if it is too old.
  $effect(() => {
    const t = type;
    if (!lists[t] && !loading[t] && !errors[t]) load(t, 'cached');
  });

  // After a failed read, or one that could not reach every server, the next
  // try does not wait for the whole interval, but does not come every minute.
  const RETRY_MS = 5 * 60000;
  function refreshIfDue() {
    const l = lists[type];
    if (!active || document.hidden || !l || loading[type] || !(refreshMinutes > 0)) return;
    const due = Date.now() - l.readAt > refreshMinutes * 60000 + 1000;
    const incomplete = l.warnings?.length > 0;
    const gap = due ? Math.min(RETRY_MS, refreshMinutes * 60000) : RETRY_MS;
    if ((due || incomplete) && Date.now() - (lastTry[type] ?? 0) > gap) load(type);
  }
  $effect(() => {
    now; lists[type]; refreshMinutes;
    if (active) untrack(refreshIfDue);
  });

  // Back on screen: the page is scrolled to where it was first, then a list
  // that arrived meanwhile is shown.
  $effect(() => {
    if (!active) return;
    const timer = setTimeout(async () => {
      for (const t of Object.keys(waiting)) {
        const res = waiting[t];
        delete waiting[t];
        await show(t, res);
      }
      now = Date.now();
    }, 150);
    return () => clearTimeout(timer);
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
    const look = () => (now = Date.now());
    const t = setInterval(look, 60000);
    document.addEventListener('visibilitychange', look); // a phone waking up
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', look); };
  });

  function plural(n, one, many) { return `${n.toLocaleString()} ${n === 1 ? one : many}`; }
  function updatedAgo(at) {
    if (!at) return '';
    const mins = Math.max(0, Math.round((now - at) / 60000));
    if (mins < 1) return 'updated just now';
    if (mins < 60) return `updated ${mins} min ago`;
    const hrs = Math.round(mins / 60);
    if (hrs < 48) return `updated ${hrs} h ago`;
    return `updated ${Math.round(hrs / 24)} days ago`;
  }
  const countText = $derived.by(() => {
    if (!list) return [];
    const [one, many] = NOUNS[type];
    const when = loading[type] ? 'updating…' : updatedAgo(list.readAt);
    return [plural(list.items.length, one, many), when].filter(Boolean);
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
    tapped = { id: it.id, at: Date.now() };
    lastPicked = it.id;
    onPick?.(it, type);
  }
  let tapped = null;
  function click(it) {
    const t = tapped;
    tapped = null;
    if (t?.id === it.id && Date.now() - t.at < 700) return; // already handled on pointerup
    lastPicked = it.id;
    onPick?.(it, type);
  }
</script>

<section class="lib">
  <div class="grid-tools">
    <span class="count tertiary" aria-live="polite"
      title={list?.readAt ? `List read from ${readFrom} ${new Date(list.readAt).toLocaleString()}. Use ↻ to read it again.` : ''}>
      {#each countText as part, i (i)}{i ? ' · ' : ''}<span class="part">{part}</span>{/each}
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
      onclick={() => load(type, 'refresh')}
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
    <div class="poster-grid" role="status" aria-label={`Loading ${NOUNS[type][1]}`}>
      {#each Array(18) as _, i (i)}
        <div class="poster-card waiting">
          <div class="poster shimmer"></div>
          <span class="shimmer line"></span><span class="shimmer line short"></span>
        </div>
      {/each}
    </div>
  {:else if list.items.length === 0}
    <div class="empty">No {NOUNS[type][1]} in your libraries.</div>
  {:else}
    <div class="poster-grid" bind:this={gridEl}>
      {#each visible as it (it.id)}
        <button type="button" class="poster-card" data-id={it.id}
          aria-label={label(it)}
          onpointerdown={down} onpointerup={(e) => up(e, it)} onpointercancel={() => (touch = null)}
          onclick={() => click(it)}>
          <div class="poster">
            <span class="poster__fallback">{it.title}</span>
            {#if it.thumb}
              <img src={posterUrl(it.thumb)} alt="" loading="lazy" use:fadeIn
                onload={(e) => (e.currentTarget.style.visibility = '')}
                onerror={(e) => (e.currentTarget.style.visibility = 'hidden')} />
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
  .part { white-space: nowrap; } /* on a phone, breaks between the two parts */
  .spacer { flex: 1; }
  .sort-pick {
    position: relative; display: inline-flex; align-items: center; gap: 6px; flex-shrink: 0; white-space: nowrap;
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
    width: 32px; height: 32px; flex-shrink: 0; border-radius: var(--radius-sm);
    background: transparent; border: 1px solid var(--border); color: var(--text-secondary);
  }
  .icon-btn.reload:hover:not(:disabled) { color: var(--text); }
  .icon-btn.reload.busy :global(svg) { animation: spin 1s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }

  /* Posters: same sizes as Plex Unavailable Manager. */
  .poster-grid {
    display: grid; grid-template-columns: repeat(auto-fill, minmax(104px, 1fr)); gap: 16px 12px;
    overflow-anchor: none; /* show() holds the scroll position itself */
  }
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
  .waiting { cursor: default; }
  .line { height: 10px; width: 75%; margin: 3px 0; border-radius: 5px; }
  .line.short { width: 45%; }
</style>
