<script>
  import { untrack } from 'svelte';
  import { api } from './lib/api.js';
  import { trail } from './lib/stores/trail.svelte.js';
  import { swipeBack } from './lib/backNavigation.js';
  import { toasts } from './lib/stores/toast.svelte.js';
  import SearchHeader from './lib/components/SearchHeader.svelte';
  import Results from './lib/components/Results.svelte';
  import PosterGrid from './lib/components/PosterGrid.svelte';
  import ImageGallery from './lib/components/ImageGallery.svelte';
  import MediuxGallery from './lib/components/MediuxGallery.svelte';
  import TpdbGallery from './lib/components/TpdbGallery.svelte';
  import PlexUpdateModal from './lib/components/PlexUpdateModal.svelte';
  import TagEditor from './lib/components/TagEditor.svelte';
  import Settings from './lib/components/Settings.svelte';
  import LibraryScan from './lib/components/LibraryScan.svelte';
  import AboutModal from './lib/components/AboutModal.svelte';
  import ToastHost from './lib/components/ToastHost.svelte';
  import DialogHost from './lib/components/DialogHost.svelte';
  import Icon from './lib/components/Icon.svelte';
  import { dialog } from './lib/stores/dialog.svelte.js';

  // Replaced at build time by Vite from the repo-root VERSION file.
  const appVersion = __APP_VERSION__;

  let query = $state('');
  let selectedType = $state('tv');
  let history = $state([]);

  // The page of results on screen, if any (see trail.svelte.js):
  // { query, type, results, searching, forceLocal }. An empty search box is
  // the start screen.
  const lastSearchType = $derived(trail.page?.type ?? selectedType);
  const showGrid = $derived(!query.trim());
  // The grid keeps its type while it is hidden, whatever is searched for.
  let gridType = $state('tv');
  $effect.pre(() => { if (showGrid) gridType = selectedType; });
  // Emptying the search box starts over.
  $effect(() => {
    if (showGrid && trail.depth) untrack(() => trail.reset());
  });

  // Overlay views
  let gallery = $state(null); // { item, imageType }
  let mediuxItem = $state(null);
  let mediuxEnabled = $state(false);
  let mediuxLanguages = $state(['xx', 'en']);
  // Artwork sources (Settings). TMDB off only hides its artwork buttons;
  // search still uses TMDB.
  let tmdbEnabled = $state(true);
  let tpdb = $state({ enabled: false, scrape: false, zip: false });
  let tpdbItem = $state(null); // { item, view }
  let plexItem = $state(null);
  let serversItem = $state(null);   // Update Servers: Plex and Silo together
  let combineUpdates = $state(false);
  let phoneSource = $state('tmdb'); // artwork source open first on a phone
  let siloItem = $state(null);
  let tagItem = $state(null);       // Edit genres, collections and labels
  // Update opened from a gallery, for the artwork just saved there.
  let newSavesUpdate = $state(null); // { item, target }
  const servers = $derived({ plexEnabled, siloEnabled, combineUpdates });
  let siloEnabled = $state(false);
  // At least one of Plex and Silo is always set up. Assumed to be Plex until
  // the server has answered.
  let plexEnabled = $state(true);
  // Bumped when a server is added or removed in Settings: reloads the grid.
  let gridKey = $state(0);
  let showSettings = $state(false);
  let showAbout = $state(false);
  // Full library scan. It runs on the server, so while the dialog is closed
  // the toolbar button shows that one is under way.
  let showScan = $state(false);
  let scanRunning = $state(false);
  let scanTitle = $state('Full library scan');
  // Bumped when the gallery or Update Plex dialog closes, so any open
  // Show Local panels re-read the disk and pick up new downloads.
  let localRefreshKey = $state(0);
  let defaultGrid = $state('medium');
  let showTmdbId = $state(false);
  let showFirstLocal = $state(true);
  // Poster grid (search box empty): default order per type, from Settings.
  let gridSorts = $state({ tv: 'episode-desc', movie: 'added-desc', collection: 'added-desc' });
  // Minutes after which the grid is read from the servers again (Settings).
  let gridRefreshMinutes = $state(120);
  // Plex Unavailable Manager's address (Settings); enables "Check files".
  let pumUrl = $state('');
  let session = $state(null); // { mode, clientAddress, trustedNetworks }

  loadHistory();
  loadDefaults();
  loadSession();
  loadServers();

  $effect(() => {
    if (showScan) return;
    let timer;
    let gone = false;
    async function check() {
      try {
        const active = (await api.scanOverview()).filter((s) => s.job?.active);
        if (gone) return;
        scanRunning = active.length > 0;
        scanTitle = scanRunning
          ? 'Library scan running: ' + active.map((s) => {
              const pct = s.job.total ? ` ${Math.floor((100 * s.job.counts.processed) / s.job.total)}%` : '';
              return (s.server === 'plex' ? 'Plex' : 'Silo') + pct;
            }).join(', ')
          : 'Full library scan';
      } catch { /* non-fatal */ }
      if (!gone && scanRunning) timer = setTimeout(check, 10000);
    }
    check();
    return () => { gone = true; clearTimeout(timer); };
  });

  async function loadHistory() {
    try { history = await api.getHistory(); } catch { /* non-fatal */ }
  }

  async function loadDefaults() {
    try {
      const s = await api.getSettings();
      defaultGrid = s.gridSize || 'medium';
      showTmdbId = !!s.showTMDBID;
      combineUpdates = !!s.combineServerUpdates;
      phoneSource = s.phoneSource || 'tmdb';
      showFirstLocal = s.showFirstResultLocalAssets !== false;
      // Mediux's public API needs no token: on unless turned off in Settings.
      mediuxEnabled = s.mediuxEnabled !== false;
      mediuxLanguages = s.mediuxLanguages ?? ['xx', 'en'];
      tmdbEnabled = s.tmdbEnabled !== false;
      const tpdbOn = s.tpdbEnabled !== false;
      tpdb = {
        enabled: tpdbOn,
        scrape: tpdbOn && s.tpdbScrapeEnabled !== false,
        zip: tpdbOn && s.tpdbZipEnabled !== false
      };
      pumUrl = s.pumURL || '';
      gridRefreshMinutes = s.gridRefreshMinutes ?? 120;
      gridSorts = {
        tv: s.gridSortTV || 'episode-desc',
        movie: s.gridSortMovie || 'added-desc',
        collection: s.gridSortCollection || 'added-desc'
      };
    } catch { /* non-fatal */ }
  }

  async function loadServers() {
    const before = `${plexEnabled} ${siloEnabled}`;
    const [plex, silo] = await Promise.allSettled([api.plexStatus(), api.siloStatus()]);
    if (plex.status === 'fulfilled') plexEnabled = plex.value.configured;
    siloEnabled = silo.status === 'fulfilled' && silo.value.configured;
    return `${plexEnabled} ${siloEnabled}` !== before;
  }

  async function closeSettings() {
    showSettings = false;
    loadDefaults();
    if (await loadServers()) gridKey++;
  }

  async function loadSession() {
    try { session = await api.session(); } catch { /* non-fatal */ }
  }

  async function doSearch() {
    const q = query.trim();
    if (!q) return;
    const type = selectedType;
    // The same words again (usually as another type) refine this page; other
    // words open a new one, with this one behind Back.
    let page = trail.page;
    if (page && page.query === q) Object.assign(page, { type, results: [], searching: true, forceLocal: false });
    else page = trail.push({ query: q, type, results: [], searching: true, forceLocal: false });
    const ask = page.ask = Symbol();
    try {
      const found = await api.search(q, type);
      if (page.ask !== ask) return; // searched again meanwhile
      page.results = found;
      loadHistory();
    } catch (e) {
      if (page.ask !== ask) return;
      toasts.error(`Search failed: ${e.message}`);
    }
    page.searching = false;
  }

  // Back and forward. The search box and type follow the page.
  function syncSearch() {
    query = trail.page?.query ?? '';
    selectedType = trail.page?.type ?? gridType;
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
  }
  function goBack() {
    trail.back();
    syncSearch();
  }
  // Escape goes back, as in the galleries. It belongs to whatever is on top,
  // though, so what is open is noted before (capture) any handler closes it;
  // otherwise one press would close a gallery and leave the title as well.
  let escIsBack = false;
  function onEscCapture(e) {
    if (e.key !== 'Escape') return;
    escIsBack = !e.repeat && !e.isComposing && !(e.target instanceof HTMLSelectElement)
      && !covered && !dialog.open && !document.querySelector('.history, .viewer');
  }
  function onEsc(e) {
    if (e.key !== 'Escape' || !escIsBack || e.defaultPrevented || !trail.depth || showGrid) return;
    e.preventDefault();
    goBack();
  }
  const dialogOpen = $derived(!!(plexItem || siloItem || serversItem || tagItem || showSettings || showScan || showAbout));
  const covered = $derived(dialogOpen || !!(gallery || mediuxItem || tpdbItem));
  function onPopState(e) {
    const blocked = dialogOpen;
    if (trail.onPop(e.state, blocked)) syncSearch();
    else if (blocked) {
      // Back closes the dialog, not the page under it. Settings stays: it may
      // hold unsaved changes.
      if (plexItem || serversItem) localRefreshKey++;
      plexItem = siloItem = serversItem = tagItem = null;
      showScan = showAbout = false;
    }
  }

  // A poster in the grid: as if its title had been searched and picked.
  // Movies and shows with a TMDB id show just that title. Collections (rarely
  // tied to TMDB) and unmatched titles search TMDB by name and
  // keep the exact name match if there is one.
  async function pickPoster(it, type, options) {
    const page = trail.push({ query: it.title.trim(), type, results: [], searching: true, forceLocal: true }, options);
    const ask = page.ask = Symbol();
    query = page.query;
    selectedType = type;
    try {
      let results;
      if (it.tmdbId && type !== 'collection') {
        results = [await api.tmdbTitle(type, it.tmdbId)];
      } else {
        const found = await api.search(it.title, type);
        const norm = (t) => (t || '').toLowerCase().replace(/\s+collection$/, '').trim();
        const exact = found.filter((r) => norm(r.title) === norm(it.title)
          && (type === 'collection' || !it.year || String(r.year) === String(it.year)));
        results = exact.length ? exact.slice(0, 1) : found;
        loadHistory();
      }
      if (page.ask !== ask) return;
      page.results = results;
    } catch (e) {
      if (page.ask !== ask) return;
      toasts.error(`Could not open '${it.title}': ${e.message}`);
    }
    page.searching = false;
  }

  // Opened from Plex Unavailable Manager's "Artwork" link: /?plex=<ratingKey>.
  // Show that title as if it had been picked from the poster grid, then take
  // the parameter off the address so a reload doesn't repeat it.
  async function openFromPlexLink() {
    const key = new URLSearchParams(location.search).get('plex');
    if (!key) return;
    window.history.replaceState(window.history.state, "", location.pathname + location.hash);
    try {
      const ref = await api.plexItem(key);
      await pickPoster({ title: ref.title, year: ref.year, tmdbId: ref.tmdbId }, ref.mediaType,
        { replaceEntry: true }); // the browser's back returns to Plex Unavailable Manager
    } catch (e) {
      toasts.error(`Could not open the Plex title: ${e.message}`);
    }
  }
  openFromPlexLink();

  // Tapping the brand (icon or "Arya") returns to the start screen:
  // empty search, Shows selected, no results, scrolled to the top. Overlays
  // (galleries, dialogs, Settings) cover the top bar, so none can be open.
  function goHome() {
    query = '';
    selectedType = 'tv';
    trail.reset();
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
    window.scrollTo({ top: 0, behavior: 'smooth' });
  }

  function selectHistory(item) {
    query = item.searchText;
    selectedType = item.mediaType;
    doSearch();
  }

  async function removeHistory(item) {
    try {
      await api.removeHistory(item.id);
      history = history.filter((h) => h.id !== item.id);
    } catch (e) {
      toasts.error(e.message);
    }
  }

  async function clearHistory() {
    try {
      await api.clearHistory();
      history = [];
    } catch (e) {
      toasts.error(e.message);
    }
  }

  function openGallery(item, imageType) {
    gallery = { item, imageType };
  }
</script>

<svelte:window onpopstate={onPopState} onkeydowncapture={onEscCapture} onkeydown={onEsc} />

<div class="app">
  <div class="topbar">
    <div class="brand">
      {#if trail.depth && !showGrid}
        <!-- First in the pinned bar: always in reach, and where the
             galleries have theirs. -->
        <button type="button" class="btn btn-ghost top-back" onclick={goBack}
          title={trail.depth > 1 ? 'Back to the previous results (Esc)' : 'Back to your library (Esc)'}
          aria-label={trail.depth > 1 ? 'Back to the previous results' : 'Back to your library'}>
          <Icon name="back" size={16} /> <span class="top-back-label">Back</span>
        </button>
      {/if}
      <button type="button" class="brand-home" onclick={goHome} title="Back to the start screen"
        aria-label="Arya: back to the start screen">
        <img class="brand-icon" src="/favicon.svg" alt="" width="24" height="24" />
        <span class="brand-mark">Arya</span>
      </button>
      <button type="button" class="brand-version tertiary" onclick={() => (showAbout = true)}
        title="About this version" aria-label="Version {appVersion}: about and what's new">v{appVersion}</button>
    </div>
    <div class="top-actions">
      <button class="btn btn-ghost scan-btn" class:running={scanRunning} onclick={() => (showScan = true)}
        title={scanTitle} aria-label={scanTitle}>
        <Icon name="libraryScan" size={18} />
      </button>
      <button class="btn btn-ghost" onclick={() => (showSettings = true)} title="Settings" aria-label="Settings">
        <Icon name="settings" size={18} />
      </button>
    </div>
  </div>

  <div class="content">
    <SearchHeader
      bind:query
      bind:selectedType
      {history}
      onSearch={doSearch}
      onSelectHistory={selectHistory}
      onRemoveHistory={removeHistory}
      onClearHistory={clearHistory}
    />

    <div class="results-area">
      <div hidden={!showGrid}>
        {#key gridKey}
          <PosterGrid type={gridType} defaultSorts={gridSorts} refreshMinutes={gridRefreshMinutes}
            active={showGrid} onPick={pickPoster} />
        {/key}
      </div>
      {#each trail.pages as page, i (page.id)}
      {@const current = !showGrid && trail.depth === i + 1}
      <div class="page" hidden={!current} use:swipeBack={{ onBack: goBack, enabled: current && !covered && !dialog.open }}>
      {#if page.searching}
        <div class="center"><div class="spinner"></div></div>
      {:else}
        <Results
          results={page.results}
          mediaType={page.type}
          query={page.query}
          {showTmdbId}
          showFirstLocal={showFirstLocal || page.forceLocal}
          pumUrl={plexEnabled ? pumUrl : ''}
          {mediuxEnabled}
          {tmdbEnabled}
          {phoneSource}
          {tpdb}
          {plexEnabled}
          {siloEnabled}
          {combineUpdates}
          {localRefreshKey}
          onOpenGallery={openGallery}
          onOpenMediux={(item, kind, season = null) => (mediuxItem = { item, kind, season })}
          onOpenTpdb={(item, view) => (tpdbItem = { item, view })}
          onPlexUpdate={(item) => (plexItem = item)}
          onSiloUpdate={(item) => (siloItem = item)}
          onServersUpdate={(item) => (serversItem = item)}
          onEditTags={(item) => (tagItem = item)}
        />
      {/if}
      </div>
      {/each}
      {#if !showGrid && !trail.depth}
        <div class="welcome tertiary">
          <p>Search TMDB to find artwork for your library.</p>
          <p class="small">Return searches Shows, Shift+Return Movies, Alt+Return Collections.</p>
        </div>
      {/if}
    </div>
  </div>

  <footer class="footer tertiary">
    {#if session}
      <span class="footer-row">
      {#if session.mode === 'trustedNetwork'}
        <span class="mode-dot lan"></span>
        LAN access without password ({session.trustedNetworks.join(', ')}) · this device {session.clientAddress}
      {:else}
        <span class="mode-dot"></span>
        Signed in with password · <a href="/logout">Sign out</a>
      {/if}
      </span>
    {/if}
    <span class="footer-row">
      <a class="tmdb-link" href="https://www.themoviedb.org" target="_blank" rel="noopener noreferrer">
        <img src="/tmdb-logo.svg" alt="TMDB" width="108" height="9" />
      </a>
      This product uses the TMDB API but is not endorsed or certified by TMDB.
    </span>
  </footer>

  {#if gallery}
    <ImageGallery
      item={gallery.item}
      mediaType={lastSearchType}
      imageType={gallery.imageType}
      gridSize={defaultGrid}
      onClose={() => { gallery = null; newSavesUpdate = null; localRefreshKey++; }}
      {servers}
      covered={!!newSavesUpdate}
      onUpdate={(target) => (newSavesUpdate = { item: gallery.item, target })}
      onGridSizeChange={(g) => (defaultGrid = g)}
    />
  {/if}

  {#if mediuxItem}
    <MediuxGallery
      item={mediuxItem.item}
      initialKind={mediuxItem.kind}
      initialSeason={mediuxItem.season ?? null}
      preferredLanguages={mediuxLanguages}
      mediaType={lastSearchType}
      gridSize={defaultGrid}
      onClose={() => { mediuxItem = null; newSavesUpdate = null; localRefreshKey++; }}
      {servers}
      covered={!!newSavesUpdate}
      onUpdate={(target) => (newSavesUpdate = { item: mediuxItem.item, target })}
      onGridSizeChange={(g) => (defaultGrid = g)}
    />
  {/if}

  {#if tpdbItem}
    <TpdbGallery
      item={tpdbItem.item}
      initialView={tpdbItem.view}
      {tpdb}
      mediaType={lastSearchType}
      gridSize={defaultGrid}
      onClose={() => { tpdbItem = null; newSavesUpdate = null; localRefreshKey++; }}
      {servers}
      covered={!!newSavesUpdate}
      onUpdate={(target) => (newSavesUpdate = { item: tpdbItem.item, target })}
      onGridSizeChange={(g) => (defaultGrid = g)}
    />
  {/if}

  {#if plexItem}
    <PlexUpdateModal
      item={plexItem}
      mediaType={lastSearchType}
      onClose={() => { plexItem = null; localRefreshKey++; }}
    />
  {/if}

  {#if serversItem}
    <PlexUpdateModal
      item={serversItem}
      mediaType={lastSearchType}
      target="both"
      onClose={() => { serversItem = null; localRefreshKey++; }}
    />
  {/if}

  {#if tagItem}
    <TagEditor item={tagItem} mediaType={lastSearchType} onClose={() => (tagItem = null)} />
  {/if}

  {#if siloItem}
    <PlexUpdateModal
      item={siloItem}
      mediaType={lastSearchType}
      target="silo"
      onClose={() => { siloItem = null; }}
    />
  {/if}

  {#if newSavesUpdate}
    <PlexUpdateModal
      item={newSavesUpdate.item}
      mediaType={lastSearchType}
      target={newSavesUpdate.target}
      onClose={() => (newSavesUpdate = null)}
    />
  {/if}

  {#if showSettings}
    <Settings onClose={closeSettings} {session} />
  {/if}

  {#if showScan}
    <LibraryScan onClose={() => (showScan = false)} />
  {/if}

  {#if showAbout}
    <AboutModal onClose={() => (showAbout = false)} />
  {/if}

  <ToastHost />
  <DialogHost />
</div>

<style>
  .app { min-height: 100vh; display: flex; flex-direction: column; overflow-x: clip; }
  /* Sticky, and padded for the iOS status bar: the home-screen app uses a
     translucent status bar, so without this the page scrolls under the
     clock and battery. */
  .topbar {
    position: sticky; top: 0; z-index: 100;
    display: flex; align-items: center; justify-content: space-between;
    padding: 12px max(20px, env(safe-area-inset-right)) 12px max(20px, env(safe-area-inset-left));
    padding-top: max(12px, env(safe-area-inset-top));
    border-bottom: 1px solid var(--border);
    background: var(--bg-elevated);
  }
  .brand { display: flex; align-items: center; gap: 8px; font-size: 16px; font-weight: 700; letter-spacing: 0.02em; }
  .brand-home {
    display: flex; align-items: center; gap: 8px;
    background: none; border: none; padding: 0; margin: 0;
    font: inherit; letter-spacing: inherit; cursor: pointer; border-radius: 6px;
  }
  .brand-home:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
  .top-back { gap: 4px; margin-left: -10px; padding: 7px 10px; font-size: 14px; font-weight: 500; letter-spacing: 0; }
  /* The swiped page stays tall enough to swipe on below a short result. */
  .page { min-height: 60vh; }
  .brand-icon { display: block; border-radius: 5px; }
  .brand-mark { color: var(--accent); }
  .brand-version {
    margin-left: 2px; padding: 6px; font-size: 12px; font-weight: 500; letter-spacing: 0;
    background: none; border: none; border-radius: 6px; cursor: pointer;
  }
  .brand-version:focus-visible { outline: 2px solid var(--accent); }
  @media (hover: hover) { .brand-version:hover { color: var(--text); text-decoration: underline; text-underline-offset: 3px; } }
  .top-actions { display: flex; align-items: center; gap: 2px; }
  .scan-btn { position: relative; }
  .scan-btn.running { color: var(--accent-text); }
  .scan-btn.running::after {
    content: ''; position: absolute; top: 5px; right: 8px;
    width: 7px; height: 7px; border-radius: 50%; background: var(--success);
    animation: scan-pulse 1.6s ease-in-out infinite;
  }
  @keyframes scan-pulse { 50% { opacity: 0.35; } }
  .content { flex: 1; max-width: 1100px; width: 100%; margin: 0 auto; padding: 20px; }
  .results-area { margin-top: 22px; }
  .center { display: flex; justify-content: center; padding: 60px; }
  .welcome { text-align: center; padding: 60px 20px; }
  .welcome .small { font-size: 12px; margin-top: 8px; }
  .footer {
    display: flex; flex-direction: column; align-items: center; gap: 4px;
    padding: 10px 20px max(10px, env(safe-area-inset-bottom));
    font-size: 11px; border-top: 1px solid var(--border-subtle);
    text-align: center;
  }
  .footer-row { display: flex; align-items: center; justify-content: center; gap: 6px; flex-wrap: wrap; }
  @media (max-width: 640px) {
    .content { padding: 12px max(12px, env(safe-area-inset-left)); }
    .results-area { margin-top: 14px; }
    .top-back { min-width: 40px; min-height: 40px; margin: -4px 0 -4px -12px; justify-content: center; }
    .top-back-label { display: none; }
  }
  .footer a { color: var(--text-secondary); }
  .tmdb-link { display: inline-flex; margin-right: 4px; }
  .mode-dot { width: 6px; height: 6px; border-radius: 50%; background: var(--success); }
  .mode-dot.lan { background: var(--warning); }
</style>
