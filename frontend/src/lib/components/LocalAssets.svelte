<script>
  // "Show Local": the artwork already on disk for one title. Tap an image to
  // view it near full screen; "Select" switches to a mode where taps pick
  // images for deletion instead.
  // The listing is fetched fresh every time the panel opens, when
  // Refresh is pressed, and whenever refreshKey changes (the parent bumps it
  // after the gallery or Update Plex dialog closes), so it tracks downloads.
  import { untrack } from 'svelte';
  import { api } from '../api.js';
  import Icon from './Icon.svelte';
  import Collapsible from './Collapsible.svelte';
  import ImageViewer from './ImageViewer.svelte';
  import FolderPath from './FolderPath.svelte';
  import { dialog } from '../stores/dialog.svelte.js';
  import { toasts } from '../stores/toast.svelte.js';

  let { item, mediaType, refreshKey = 0, mediuxEnabled = false, onOpenMediux } = $props();

  let data = $state(null);
  let loading = $state(false);
  let error = $state(null);
  let seq = 0;

  // Section open state survives refreshes.
  let openArtwork = $state(true);
  let openSeasons = $state(true);
  let openEpisodes = $state(true);
  let openSeason = $state({}); // season number -> bool (default collapsed)

  // Viewer: { seq, index } or null. `seq` names one of the sequences below;
  // the viewer swipes / arrows through that sequence only.
  let viewing = $state(null);

  // Swipe order per section: show/movie artwork (poster, backdrop, logo,
  // square art), season posters, and each season's title cards separately.
  const sequences = $derived.by(() => {
    const out = {};
    if (!data?.found) return out;
    out.artwork = slots.flatMap((s) => s.files.map((file) => ({ file, shape: s.shape, caption: s.label })));
    out.seasons = data.seasons.flatMap((s) =>
      s.posters.map((file) => ({ file, shape: 'poster', caption: seasonLabel(s.season) }))
    );
    for (const s of data.seasons) {
      out[`ep${s.season}`] = s.episodes.flatMap((e) =>
        e.files.map((file) => ({ file, shape: 'wide', caption: `S${pad(s.season)}E${pad(e.episode)}` }))
      );
    }
    return out;
  });
  const viewingItems = $derived(viewing ? (sequences[viewing.seq] ?? []) : []);

  // Selection for deletion. Keyed by relative path, so it survives refreshes.
  let selecting = $state(false);
  let picked = $state({}); // path -> true
  let deleting = $state(false);
  const pickedPaths = $derived(Object.keys(picked).filter((p) => picked[p]));

  function onTileClick(e, file, seq) {
    e.preventDefault();
    if (selecting) {
      picked = { ...picked, [file.path]: !picked[file.path] };
    } else {
      const index = (sequences[seq] ?? []).findIndex((it) => it.file.path === file.path);
      if (index >= 0) viewing = { seq, index };
    }
  }

  function startSelecting() {
    selecting = true;
    picked = {};
  }

  function stopSelecting() {
    selecting = false;
    picked = {};
  }

  async function deletePicked() {
    const paths = pickedPaths;
    if (paths.length === 0) return;
    const names = paths.map((p) => p.split('/').pop());
    const preview = names.slice(0, 6).join(', ') + (names.length > 6 ? `, and ${names.length - 6} more` : '');
    const choice = await dialog.choose({
      title: `Delete ${paths.length} ${paths.length === 1 ? 'image' : 'images'}?`,
      message: preview,
      detail: 'The files are removed from the local asset folder. This cannot be undone. Plex is not changed.',
      options: [{ id: 'delete', label: `Delete ${paths.length}`, danger: true }]
    });
    if (choice !== 'delete') return;

    deleting = true;
    try {
      const res = await api.localDelete(paths);
      if (res.failed.length === 0) {
        toasts.success(`Deleted ${res.deleted.length} ${res.deleted.length === 1 ? 'image' : 'images'}.`);
      } else {
        toasts.error(`Deleted ${res.deleted.length}; ${res.failed.length} failed: ${res.failed[0].error}`);
      }
      stopSelecting();
    } catch (e) {
      toasts.error(`Delete failed: ${e.message}`);
    } finally {
      deleting = false;
      load();
    }
  }

  $effect(() => {
    refreshKey; // re-run when the parent asks for a refresh
    untrack(load);
  });

  async function load() {
    const mine = ++seq;
    loading = true;
    error = null;
    try {
      const res = await api.localAssets({
        tmdbId: item.id,
        title: item.title,
        year: item.year,
        mediaType
      });
      if (mine === seq) data = res;
      if (mine === seq && mediuxEnabled && !mxLoaded) loadMediux();
    } catch (e) {
      if (mine === seq) error = e.message;
    } finally {
      if (mine === seq) loading = false;
    }
  }

  // ---- What Mediux has that is not on disk ---------------------------------
  // One availability call (counts only, no thumbnails; the server revalidates
  // with Mediux by ETag) is compared with the local listing: title artwork
  // kinds, season posters and individual episode title cards. Missing items
  // get "On Mediux" tiles that open the Mediux gallery on that kind (and
  // season).
  let mxAvail = $state(null);
  let mxLoaded = false;

  async function loadMediux() {
    mxLoaded = true;
    try {
      mxAvail = await api.mediuxAvailability(mediaType, item.id);
    } catch {
      mxAvail = null; // availability is a hint; stay quiet if Mediux is down
    }
  }

  const SLOT_KIND = { poster: 'poster', backdrop: 'backdrop', logo: 'logo', square: 'squareArt' };

  const mx = $derived.by(() => {
    if (!mxAvail || !data) return null;
    const kinds = new Set();
    if (mxAvail.posters > 0) kinds.add('poster');
    if (mxAvail.backdrops > 0) kinds.add('backdrop');
    if (mxAvail.logos > 0) kinds.add('logo');
    if (mxAvail.squareArts > 0) kinds.add('squareArt');
    const seasonPosters = new Set(mxAvail.seasons.filter((s) => s.posters > 0).map((s) => s.season));
    const cards = new Map(
      mxAvail.seasons.filter((s) => s.titlecardEpisodes.length > 0).map((s) => [s.season, new Set(s.titlecardEpisodes)])
    );
    const seasons = data.seasons ?? [];
    const localSeasonPosters = new Set(seasons.filter((s) => s.posters.length > 0).map((s) => s.season));
    const localEps = new Map(seasons.map((s) => [s.season, new Set(s.episodes.map((e) => e.episode))]));

    const art = new Set(
      Object.entries(SLOT_KIND)
        .filter(([slot, kind]) => kinds.has(kind) && (data[slotField(slot)] ?? []).length === 0)
        .map(([slot]) => slot)
    );
    const posters = [...seasonPosters].filter((n) => !localSeasonPosters.has(n)).sort((a, b) => a - b);
    const missingCards = new Map(); // season -> sorted missing episodes
    for (const [sn, eps] of cards) {
      const have = localEps.get(sn) ?? new Set();
      const miss = [...eps].filter((e) => !have.has(e)).sort((a, b) => a - b);
      if (miss.length) missingCards.set(sn, miss);
    }
    const cardCount = [...missingCards.values()].reduce((n, l) => n + l.length, 0);
    return { art, posters, cards: missingCards, cardCount, total: art.size + posters.length + cardCount };
  });

  function slotField(slot) {
    return { poster: 'posters', backdrop: 'backdrops', logo: 'logos', square: 'squareArt' }[slot];
  }

  // Season posters grid: local seasons plus seasons only Mediux has.
  const posterSeasons = $derived.by(() => {
    const local = data?.seasons ?? [];
    const extra = (mx?.posters ?? []).filter((n) => !local.some((s) => s.season === n));
    return [...local.map((s) => ({ season: s.season, posters: s.posters })), ...extra.map((n) => ({ season: n, posters: [] }))]
      .sort((a, b) => a.season - b.season);
  });

  // Title card seasons: local ones plus seasons with cards only on Mediux.
  const cardSeasons = $derived.by(() => {
    const local = (data?.seasons ?? []).filter((s) => s.episodes.length > 0);
    const out = local.map((s) => ({ season: s.season, episodes: s.episodes, missing: mx?.cards.get(s.season) ?? [] }));
    for (const [sn, miss] of mx?.cards ?? []) {
      if (!out.some((s) => s.season === sn)) out.push({ season: sn, episodes: [], missing: miss });
    }
    return out.sort((a, b) => a.season - b.season);
  });

  function openMx(kind, season = null) {
    onOpenMediux?.(kind, season);
  }

  const isTV = $derived(data?.kind === 'tv');
  const slots = $derived(
    data
      ? [
          { key: 'poster', label: 'Poster', files: data.posters, shape: 'poster' },
          { key: 'backdrop', label: 'Backdrop', files: data.backdrops, shape: 'wide' },
          { key: 'logo', label: 'Logo', files: data.logos, shape: 'logo' },
          { key: 'square', label: 'Square Art', files: data.squareArt, shape: 'square' }
        ]
      : []
  );
  const artworkCount = $derived(slots.reduce((n, s) => n + s.files.length, 0));
  const seasonPosterCount = $derived(
    data ? data.seasons.filter((s) => s.posters.length > 0).length : 0
  );
  const seasonsWithEpisodes = $derived(
    data ? data.seasons.filter((s) => s.episodes.length > 0) : []
  );
  const episodeCount = $derived(
    seasonsWithEpisodes.reduce((n, s) => n + s.episodes.length, 0)
  );
  const SLOT_LABEL = { poster: 'Poster', backdrop: 'Backdrop', logo: 'Logo', square: 'Square art' };

  function seasonLabel(n) {
    return n === 0 ? 'Specials' : `Season ${n}`;
  }
  function pad(n) {
    return String(n).padStart(2, '0');
  }
  function formatSize(bytes) {
    if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }
</script>

{#snippet tile(file, shape, caption, showInUse, seq)}
  <button
    type="button"
    class="tile {shape}"
    class:picked={selecting && picked[file.path]}
    aria-pressed={selecting ? !!picked[file.path] : undefined}
    onclick={(e) => onTileClick(e, file, seq)}
    title={`${file.name} · ${formatSize(file.size)}${file.selected ? ' · used by Update Plex' : ''}`}
  >
    <div class="frame">
      {#if selecting}
        <span class="check" class:on={picked[file.path]}>
          {#if picked[file.path]}<Icon name="check" size={14} />{/if}
        </span>
      {/if}
      <img
        src={api.localThumbUrl(file, shape === 'poster' ? 240 : shape === 'square' ? 240 : 400)}
        alt={file.name}
        loading="lazy"
      />
      {#if showInUse && file.selected}
        <span class="badge">In use</span>
      {/if}
    </div>
    <div class="cap">
      <span class="cap-main">{caption}</span>
      <span class="cap-sub tertiary">{file.name}</span>
    </div>
  </button>
{/snippet}

{#snippet missing(shape, caption)}
  <div class="tile {shape} empty">
    <div class="frame"><span class="tertiary">None</span></div>
    <div class="cap"><span class="cap-main tertiary">{caption}</span></div>
  </div>
{/snippet}

<!-- Not on disk, but Mediux has it: opens the Mediux gallery there. -->
{#snippet onMediux(shape, caption, kind, season = null)}
  <button type="button" class="tile {shape} empty avail" onclick={() => openMx(kind, season)}
    title={`Not downloaded. Open Mediux ${caption}`}>
    <div class="frame">
      <span class="avail-pill">On Mediux</span>
    </div>
    <div class="cap"><span class="cap-main">{caption}</span><span class="cap-sub tertiary">Not downloaded</span></div>
  </button>
{/snippet}

<div class="local">
  {#if error}
    <div class="err">{error}</div>
  {:else if !data}
    <div class="center"><div class="spinner"></div></div>
  {:else if !data.found}
    <div class="note tertiary">
      Nothing has been downloaded for this title. Artwork you download will appear here.
    </div>
  {:else}
    <Collapsible title={isTV ? 'Show Artwork' : data.kind === 'collection' ? 'Collection Artwork' : 'Movie Artwork'} count={artworkCount} bind:open={openArtwork}>
      <div class="slots">
        {#each slots as slot (slot.key)}
          {#if slot.files.length === 0 && mx?.art.has(slot.key)}
            {@render onMediux(slot.shape, slot.label, SLOT_KIND[slot.key])}
          {:else if slot.files.length === 0}
            {@render missing(slot.shape, slot.label)}
          {:else}
            {#each slot.files as f (f.path)}
              {@render tile(f, slot.shape, slot.label, slot.files.length > 1, 'artwork')}
            {/each}
          {/if}
        {/each}
      </div>
    </Collapsible>

    {#if isTV}
      <Collapsible title="Season Posters" count={seasonPosterCount} bind:open={openSeasons}>
        {#if posterSeasons.length === 0}
          <div class="note tertiary">No season posters or episode title cards.</div>
        {:else}
          <div class="grid posters">
            {#each posterSeasons as s (s.season)}
              {#if s.posters.length === 0 && mx?.posters.includes(s.season)}
                {@render onMediux('poster', seasonLabel(s.season), 'seasonPoster', s.season)}
              {:else if s.posters.length === 0}
                {@render missing('poster', seasonLabel(s.season))}
              {:else}
                {#each s.posters as f (f.path)}
                  {@render tile(f, 'poster', seasonLabel(s.season), s.posters.length > 1, 'seasons')}
                {/each}
              {/if}
            {/each}
          </div>
        {/if}
      </Collapsible>

      {#if cardSeasons.length > 0}
        <Collapsible
          title="Episode Title Cards"
          count={mx?.cardCount ? `${episodeCount} · ${mx.cardCount} more on Mediux` : episodeCount}
          bind:open={openEpisodes}
        >
          {#each cardSeasons as s (s.season)}
            <Collapsible
              nested
              title={seasonLabel(s.season)}
              count={`${s.episodes.length} ${s.episodes.length === 1 ? 'card' : 'cards'}${s.missing.length ? ` · ${s.missing.length} more on Mediux` : ''}`}
              bind:open={() => !!openSeason[s.season], (v) => (openSeason[s.season] = v)}
            >
              {#if s.missing.length}
                <div class="mx-season-bar">
                  <span class="tertiary">
                    Not downloaded: {s.missing.map((e) => `E${pad(e)}`).join(', ')}
                  </span>
                  <button type="button" class="btn small-btn" onclick={() => openMx('titlecard', s.season)}>
                    Open in Mediux
                  </button>
                </div>
              {/if}
              <div class="grid cards">
                {#each s.episodes as e (e.episode)}
                  {#each e.files as f (f.path)}
                    {@render tile(f, 'wide', `S${pad(s.season)}E${pad(e.episode)}`, e.files.length > 1, `ep${s.season}`)}
                  {/each}
                {/each}
                {#each s.missing as ep (ep)}
                  {@render onMediux('wide', `S${pad(s.season)}E${pad(ep)}`, 'titlecard', s.season)}
                {/each}
              </div>
            </Collapsible>
          {/each}
        </Collapsible>
      {/if}
    {/if}
  {/if}

  <!-- After the artwork on disk: what Mediux has besides. -->
  {#if mx && mx.total > 0}
    <div class="mx-banner">
      <span class="source-badge mediux">Mediux</span>
      <span class="mx-text">
        Available but not downloaded:
        {#each [...mx.art] as slot, i (slot)}
          {i > 0 ? ', ' : ''}<button type="button" class="mx-link" onclick={() => openMx(SLOT_KIND[slot])}>{SLOT_LABEL[slot].toLowerCase()}</button>
        {/each}
        {#if mx.posters.length}
          {mx.art.size ? ' · ' : ''}<button type="button" class="mx-link" onclick={() => openMx('seasonPoster', mx.posters.length === 1 ? mx.posters[0] : null)}>
            {mx.posters.length} season {mx.posters.length === 1 ? 'poster' : 'posters'}
          </button>
        {/if}
        {#if mx.cardCount}
          {mx.art.size || mx.posters.length ? ' · ' : ''}{mx.cardCount} title {mx.cardCount === 1 ? 'card' : 'cards'}
          <!-- Each season kept together with its bracket or comma. -->
          {#each [...mx.cards.entries()] as [sn, eps], i (sn)}
            <span class="mx-season">{i === 0 ? '(' : ''}<button type="button" class="mx-link" onclick={() => openMx('titlecard', sn)}>{sn === 0 ? 'Specials' : `S${sn}`}: {eps.length}</button>{i === mx.cards.size - 1 ? ')' : ','}</span>{' '}
          {/each}
        {/if}
      </span>
    </div>
  {/if}

  <!-- Last: the folder, and what can be done with it. Pinned to the bottom
       of the screen while the panel runs past it, so it is always in reach. -->
  <div class="foot" class:selecting>
    {#if selecting}
      <div class="sel-hint tertiary">Tap images to select them, then Delete.</div>
    {/if}
    <div class="bar">
      <span class="folder tertiary" title={data?.folder ?? ''}>
        {#if data}
          {data.found ? '' : 'No local folder yet · '}<FolderPath path={data.folder} {mediaType} />
        {:else}
          Local artwork
        {/if}
      </span>
      <div class="bar-actions">
        {#if selecting}
          <span class="sel-count">{pickedPaths.length} selected</span>
          <button class="btn btn-ghost small-btn" onclick={stopSelecting} disabled={deleting}>Cancel</button>
          <button
            class="btn small-btn danger-btn"
            onclick={deletePicked}
            disabled={pickedPaths.length === 0 || deleting}
          >
            {#if deleting}<span class="spinner small"></span>{:else}<Icon name="trash" size={14} />{/if}
            Delete
          </button>
        {:else}
          {#if data?.found}
            <button class="btn btn-ghost small-btn" onclick={startSelecting} title="Select images to delete">
              <Icon name="check" size={14} /> Select
            </button>
          {/if}
          <button class="btn btn-ghost small-btn" onclick={load} disabled={loading} title="Re-read the local folder">
            {#if loading}<span class="spinner small"></span>{:else}<Icon name="refresh" size={15} />{/if}
            Refresh
          </button>
        {/if}
      </div>
    </div>
  </div>
</div>

{#if viewing && viewingItems.length > 0}
  <ImageViewer
    items={viewingItems}
    index={Math.min(viewing.index, viewingItems.length - 1)}
    onIndexChange={(i) => (viewing = { ...viewing, index: i })}
    onClose={() => (viewing = null)}
  />
{/if}

<style>
  .local {
    margin-top: 12px;
    border: 1px solid var(--border-subtle);
    border-radius: var(--radius);
    background: var(--bg);
    padding: 6px 12px 4px;
  }
  /* The first section starts the panel: no line above it. */
  .local > :global(.section:first-child) { border-top: none; }
  /* Something Tab reaches scrolls clear of the pinned row. */
  .local :global(button) { scroll-margin-bottom: 64px; }
  .foot {
    position: sticky; bottom: 0; z-index: 5; margin: 8px -12px -4px; padding: 8px 12px max(4px, env(safe-area-inset-bottom));
    background: var(--bg); border-top: 1px solid var(--border); border-radius: 0 0 var(--radius) var(--radius);
  }
  .bar { display: flex; align-items: center; justify-content: space-between; gap: 10px; padding-bottom: 4px; }
  .folder { font-family: var(--mono); font-size: 11px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
  .bar-actions { display: flex; align-items: center; gap: 6px; flex-shrink: 0; }
  .small-btn { padding: 4px 9px; font-size: 12px; }
  .danger-btn { background: var(--danger-fill); border-color: var(--danger-fill); color: #fff; }
  .danger-btn:hover:not(:disabled) { background: #b53333; border-color: #b53333; }
  .sel-count { font-size: 12px; color: var(--text-secondary); margin-right: 2px; }
  .sel-hint { font-size: 12px; margin: 0 0 4px; }
  .spinner.small { width: 13px; height: 13px; border-width: 2px; }
  .center { display: flex; justify-content: center; padding: 24px; }
  .note { font-size: 13px; padding: 10px 0 12px; }
  .err {
    background: rgba(224,82,82,0.12); border: 1px solid var(--danger); color: #f3b4b4;
    padding: 8px 12px; border-radius: 6px; margin: 4px 0 10px; font-size: 13px;
  }

  .slots { display: flex; flex-wrap: wrap; gap: 14px; align-items: flex-start; }
  .grid { display: grid; gap: 12px; }
  .grid.posters { grid-template-columns: repeat(auto-fill, minmax(110px, 1fr)); }
  .grid.cards { grid-template-columns: repeat(auto-fill, minmax(170px, 1fr)); }

  .tile {
    display: flex; flex-direction: column; gap: 4px; min-width: 0;
    /* Tiles are buttons: reset the button look. */
    background: none; border: none; padding: 0; margin: 0;
    color: var(--text); font: inherit; text-align: left; cursor: zoom-in;
  }
  .slots .tile.poster { width: 120px; }
  .slots .tile.wide, .slots .tile.logo { width: 240px; }
  .slots .tile.square { width: 140px; }

  .frame {
    position: relative; width: 100%; overflow: hidden;
    border-radius: 6px; background: var(--bg-input);
    border: 1px solid var(--border-subtle);
    display: flex; align-items: center; justify-content: center;
  }
  .poster .frame { aspect-ratio: 2 / 3; }
  .wide .frame { aspect-ratio: 16 / 9; }
  .logo .frame {
    aspect-ratio: 16 / 9;
    /* Subtle checkerboard so transparent logos read clearly. */
    background-color: #20252a;
    background-image:
      linear-gradient(45deg, #2a3036 25%, transparent 25%),
      linear-gradient(-45deg, #2a3036 25%, transparent 25%),
      linear-gradient(45deg, transparent 75%, #2a3036 75%),
      linear-gradient(-45deg, transparent 75%, #2a3036 75%);
    background-size: 16px 16px;
    background-position: 0 0, 0 8px, 8px -8px, -8px 0;
  }
  .square .frame { aspect-ratio: 1 / 1; }
  .frame img { width: 100%; height: 100%; object-fit: cover; display: block; }
  .logo .frame img { object-fit: contain; padding: 10px; }
  /* Hover only where a real pointer exists: on touch screens :hover sticks
     after a tap and would mask the selected (red) state. */
  @media (hover: hover) {
    button.tile:hover .frame { border-color: var(--accent); }
  }
  button.tile:focus-visible { outline: none; }
  button.tile:focus-visible .frame { border-color: var(--accent); }
  .local:has(.sel-hint) button.tile { cursor: pointer; }
  .tile.picked .frame, button.tile.picked:focus-visible .frame { border: 2px solid var(--danger); }
  .tile.picked img { opacity: 0.55; }
  .check {
    position: absolute; top: 6px; right: 6px; z-index: 1;
    width: 22px; height: 22px; border-radius: 50%;
    display: inline-flex; align-items: center; justify-content: center;
    background: rgba(0,0,0,0.55); border: 2px solid rgba(255,255,255,0.85); color: #fff;
  }
  .check.on { background: var(--danger); border-color: var(--danger); }
  .empty .frame { border-style: dashed; font-size: 12px; }

  .badge {
    position: absolute; top: 6px; left: 6px;
    background: var(--accent-fill); color: #fff;
    font-size: 10px; font-weight: 600; padding: 1px 6px; border-radius: 4px;
  }
  .cap { display: flex; flex-direction: column; line-height: 1.3; min-width: 0; }
  .cap-main { font-size: 12px; font-weight: 500; }
  .cap-sub { font-size: 11px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

  /* Phones: fluid tiles instead of fixed desktop widths. Poster and square
     share a row; wide images (backdrop, logo) take the full width. */
  @media (max-width: 640px) {
    .local { padding: 6px 10px 4px; }
    .foot { margin: 8px -10px -4px; padding-left: 10px; padding-right: 10px; }
    /* The folder name needs the width: its own line, kept close. */
    .foot:not(.selecting) { padding-top: 6px; }
    .bar { flex-wrap: wrap; gap: 0 6px; }
    .folder { flex-basis: 100%; }
    .foot.selecting .folder { display: none; }
    .bar-actions { margin-left: auto; }
    .slots { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); grid-auto-flow: dense; gap: 10px; }
    .slots .tile.poster, .slots .tile.square { width: auto; }
    .slots .tile.wide, .slots .tile.logo { width: auto; grid-column: 1 / -1; }
    .grid.posters { grid-template-columns: repeat(3, 1fr); gap: 10px; }
    .grid.cards { grid-template-columns: 1fr 1fr; gap: 10px; }
    :global(.local .body) { padding-left: 4px; }
  }

  /* Mediux availability */
  .mx-banner {
    display: flex; align-items: flex-start; gap: 8px; flex-wrap: wrap;
    margin: 10px 0 2px; padding: 8px 10px; font-size: 13px;
    border: 1px solid color-mix(in srgb, var(--accent) 35%, transparent);
    background: color-mix(in srgb, var(--accent) 8%, transparent);
    border-radius: 8px;
  }
  .mx-season { white-space: nowrap; }
  .mx-text { flex: 1; min-width: 0; line-height: 1.6; }
  .mx-link {
    background: none; border: none; padding: 0; font: inherit; cursor: pointer;
    color: var(--accent-text); text-decoration: underline; text-underline-offset: 2px;
  }
  .tile.avail { cursor: pointer; background: transparent; border: none; padding: 0; text-align: left; color: inherit; font: inherit; }
  .tile.avail .frame {
    border: 1px dashed color-mix(in srgb, var(--accent) 60%, transparent);
    background: color-mix(in srgb, var(--accent) 6%, transparent);
  }
  .tile.avail:hover .frame { background: color-mix(in srgb, var(--accent) 14%, transparent); }
  .avail-pill {
    font-size: 11px; font-weight: 600; color: var(--accent-text);
    border: 1px solid currentColor; border-radius: 999px; padding: 2px 8px;
  }
  .mx-season-bar {
    display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap;
    margin: 0 0 10px; font-size: 12px;
  }
</style>
