<script>
  // Settings, in five tabs:
  //   General         display, saving / Plex-update behaviour, storage and access (read-only)
  //   Connections     Plex, Silo and TMDB credentials (.env, overridable here), Mediux and ThePosterDB options,
  //                   Plex Unavailable Manager's address
  //   Plex Libraries  section mappings
  //   Advanced        cache sizes, log level
  //   About           version, what's new, credits
  // One Save applies every tab. Closing with unsaved changes asks first.
  import { api } from '../api.js';
  import { toasts } from '../stores/toast.svelte.js';
  import { dialog } from '../stores/dialog.svelte.js';
  import { isDefaultEnter } from '../dialogKeys.js';
  import Icon from './Icon.svelte';
  import { modalFocus } from '../modalFocus.js';
  import AboutContent from './AboutContent.svelte';
  import { mediuxLanguageName, GRID_SIZES } from '../constants.js';
  import Segment from './Segment.svelte';

  // Orders for the library poster grid (same keys as PosterGrid.svelte).
  const GRID_SORTS = [
    ['episode-desc', 'Newest episode added'], ['episode-asc', 'Oldest episode added'],
    ['added-desc', 'Newest added'], ['added-asc', 'Oldest added'],
    ['released-desc', 'Newest released'], ['released-asc', 'Oldest released'],
    ['title-asc', 'Title A–Z'], ['title-desc', 'Title Z–A']
  ];

  // Full library scan pauses offered, in seconds. The saved value is added
  // when it is not one of these.
  const TITLE_PAUSES = [0.5, 1, 2, 5, 10, 30];
  const IMAGE_PAUSES = [0.1, 0.3, 0.5, 1, 2, 5];
  const pauses = (list, current) => [...new Set([...list, current])].sort((a, b) => a - b);
  const seconds = (v) => `${v} second${v === 1 ? '' : 's'}`;

  // session: how this browser got in (GET /api/session); null if unknown.
  let { onClose, session = null } = $props();

  const TABS = [
    { id: 'general', label: 'General' },
    { id: 'connections', label: 'Connections' },
    { id: 'libraries', label: 'Plex Libraries', short: 'Libraries' },
    { id: 'advanced', label: 'Advanced' },
    { id: 'about', label: 'About' }
  ];
  let tab = $state('general');

  let loading = $state(true);
  let saving = $state(false);
  let settings = $state(null);
  let libraries = $state(null);
  let conn = $state(null);          // GET /api/settings/connection
  let plexLibs = $state([]);
  let plexError = $state(null);
  let mediux = $state(null);

  // Snapshots of what was loaded, to detect unsaved changes.
  let savedSettings = '';
  let savedLibraries = '';

  // Connection edits. Secrets start empty: typing replaces the saved value.
  let edit = $state({
    tmdbApiKey: '', plexServer: '', plexToken: '', siloServer: '', siloApiKey: '', logLevel: ''
  });
  let resets = $state({}); // field -> true when "Use .env value" was chosen

  // Per-card test results: { state: 'idle'|'running'|'ok'|'fail', text }
  let tests = $state({ tmdb: null, plex: null, mediux: null, tpdb: null, silo: null });

  const SLOTS = [
    { key: 'shows', label: 'Shows' },
    { key: 'shows4K', label: 'Shows 4K' },
    { key: 'movies', label: 'Movies' },
    { key: 'movies4K', label: 'Movies 4K' }
  ];

  const SECRET_FIELDS = ['tmdbApiKey', 'plexToken', 'siloApiKey'];
  // Optional secrets: "Remove" turns the feature off when .env has none.
  const OPTIONAL_SECRETS = { plexToken: 'Plex', siloApiKey: 'Silo' };
  // Saved values, not what is being typed.
  const plexReady = $derived(!!conn && !!conn.plexServer.value && conn.plexToken.source !== 'unset');

  $effect(() => { loadAll(); });

  async function loadAll() {
    loading = true;
    try {
      const [s, l, c] = await Promise.all([api.getSettings(), api.getLibraries(), api.getConnection()]);
      settings = s;
      libraries = l;
      savedSettings = JSON.stringify(s);
      savedLibraries = JSON.stringify(l);
      setConnection(c);
    } catch (e) {
      toasts.error(`Could not load settings: ${e.message}`);
    } finally {
      loading = false;
    }
    loadPlexLibs();
    loadMediuxStatus();
  }

  function setConnection(c) {
    conn = c;
    edit = {
      tmdbApiKey: '', plexToken: '', siloApiKey: '',
      plexServer: c.plexServer.value ?? '',
      siloServer: c.siloServer.value ?? '',
      logLevel: c.logLevel.value ?? 'info'
    };
    resets = {};
  }

  async function loadPlexLibs() {
    plexError = null;
    if (!plexReady) { plexLibs = []; return; }
    try { plexLibs = await api.plexLibraries(); } catch (e) { plexLibs = []; plexError = e.message; }
  }

  // Mediux needs no token; Settings only switches it on and off and holds
  // the preferred artwork languages. The language list comes from Mediux.
  let mediuxLangs = $state([]);
  let addLang = $state('');

  async function loadMediuxStatus() {
    try { mediux = await api.mediuxStatus(); } catch { mediux = null; }
    try { mediuxLangs = await api.mediuxLanguages(); } catch { mediuxLangs = []; }
  }

  const mediuxLangName = (code) => mediuxLanguageName(code, Object.fromEntries(mediuxLangs.map((l) => [l.code, l.name])));

  function moveLang(i, delta) {
    const list = [...(settings.mediuxLanguages ?? [])];
    const j = i + delta;
    if (j < 0 || j >= list.length) return;
    [list[i], list[j]] = [list[j], list[i]];
    settings.mediuxLanguages = list;
  }

  function removeLang(i) {
    settings.mediuxLanguages = (settings.mediuxLanguages ?? []).filter((_, k) => k !== i);
  }

  function addPreferredLang() {
    const code = addLang;
    addLang = '';
    if (!code || (settings.mediuxLanguages ?? []).includes(code)) return;
    settings.mediuxLanguages = [...(settings.mediuxLanguages ?? []), code];
  }

  // --- Change tracking -------------------------------------------------------

  function connectionChanges() {
    if (!conn) return {};
    const out = {};
    for (const f of SECRET_FIELDS) {
      if (resets[f]) out[f] = { reset: true };
      else if (edit[f].trim()) out[f] = { set: edit[f].trim() };
    }
    if (resets.plexServer) out.plexServer = { reset: true };
    else if (edit.plexServer.trim() !== (conn.plexServer.value ?? '')) out.plexServer = { set: edit.plexServer.trim() };
    if (resets.siloServer) out.siloServer = { reset: true };
    else if (edit.siloServer.trim() !== (conn.siloServer.value ?? '')) out.siloServer = { set: edit.siloServer.trim() };
    if (resets.logLevel) out.logLevel = { reset: true };
    else if (edit.logLevel !== conn.logLevel.value) out.logLevel = { set: edit.logLevel };
    return out;
  }

  const connChanges = $derived(connectionChanges());
  const dirty = $derived(
    !!settings && (
      JSON.stringify(settings) !== savedSettings ||
      JSON.stringify(libraries) !== savedLibraries ||
      Object.keys(connChanges).length > 0
    )
  );
  const dirtyTabs = $derived({
    general: !!settings && ['gridSize', 'showTMDBID', 'plexShowAssetPreview', 'overwriteExistingDownloads', 'alwaysUpdate4K', 'showFirstResultLocalAssets', 'gridSortTV', 'gridSortMovie', 'gridSortCollection', 'gridRefreshMinutes', 'scanTitlePause', 'scanImagePause', 'combineServerUpdates', 'phoneSource']
      .some((k) => settings[k] !== JSON.parse(savedSettings || '{}')[k]),
    connections: ['tmdbApiKey', 'plexServer', 'plexToken', 'siloServer', 'siloApiKey'].some((k) => k in connChanges) ||
      (!!settings && ['tmdbEnabled', 'mediuxEnabled', 'mediuxLanguages', 'tpdbEnabled', 'tpdbScrapeEnabled', 'tpdbZipEnabled', 'pumURL'].some((k) => JSON.stringify(settings[k]) !== JSON.stringify(JSON.parse(savedSettings || '{}')[k]))),
    libraries: !!libraries && JSON.stringify(libraries) !== savedLibraries,
    advanced: (!!settings && ['maxHistoryItems', 'maxCachedItems', 'cacheMultiplier']
      .some((k) => settings[k] !== JSON.parse(savedSettings || '{}')[k])) || 'logLevel' in connChanges
  });

  function cardDirty(fields) {
    return fields.some((f) => f in connChanges);
  }

  // --- Actions ------------------------------------------------------------------

  function applyLib(slotKey, sectionId) {
    const lib = plexLibs.find((l) => l.key === sectionId);
    libraries[slotKey].sectionId = sectionId;
    if (lib) libraries[slotKey].name = lib.title;
  }

  function useEnv(field) {
    resets = { ...resets, [field]: true };
    if (SECRET_FIELDS.includes(field)) edit[field] = '';
    if (field === 'plexServer') edit.plexServer = conn.plexServer.envValue ?? '';
    if (field === 'siloServer') edit.siloServer = conn.siloServer.envValue ?? '';
    if (field === 'logLevel') edit.logLevel = conn.logLevel.envValue ?? 'info';
  }

  function onEdit(field) {
    if (resets[field]) { const r = { ...resets }; delete r[field]; resets = r; }
  }

  async function save() {
    // An emptied number box is null.
    if (!Number.isFinite(settings.gridRefreshMinutes)) settings.gridRefreshMinutes = 120;
    settings.gridRefreshMinutes = Math.round(settings.gridRefreshMinutes);
    saving = true;
    const changes = connChanges;
    const plexChanged = 'plexServer' in changes || 'plexToken' in changes;
    const siloChanged = 'siloServer' in changes || 'siloApiKey' in changes;
    try {
      if (Object.keys(changes).length > 0) setConnection(await api.putConnection(changes));
      if (JSON.stringify(settings) !== savedSettings) {
        settings = await api.putSettings(settings);
        savedSettings = JSON.stringify(settings);
      }
      if (JSON.stringify(libraries) !== savedLibraries) {
        libraries = await api.putLibraries(libraries);
        savedLibraries = JSON.stringify(libraries);
      }
      toasts.success('Settings saved.');
      if (plexChanged) { tests.plex = null; loadPlexLibs(); }
      tests.mediux = null;
      tests.tpdb = null;
      if ('tmdbApiKey' in changes) tests.tmdb = null;
      if (siloChanged) tests.silo = null;
    } catch (e) {
      toasts.error(`Save failed: ${e.message}`);
    } finally {
      saving = false;
    }
  }

  // True when there is nothing to lose, or the user says to discard it.
  async function okToLeave() {
    if (!dirty) return true;
    const choice = await dialog.choose({
      title: 'Discard unsaved changes?',
      message: 'You have changes in Settings that have not been saved.',
      options: [{ id: 'discard', label: 'Discard', danger: true }]
    });
    return choice === 'discard';
  }

  async function requestClose() {
    if (await okToLeave()) onClose?.();
  }

  async function signOut(e) {
    e.preventDefault();
    if (await okToLeave()) window.location.href = '/logout';
  }

  // --- Connection tests (run against the saved values) -----------------------

  async function testTmdb() {
    tests.tmdb = { state: 'running' };
    try {
      const r = await api.testTmdb();
      tests.tmdb = r.ok ? { state: 'ok', text: 'Key accepted by TMDB' } : { state: 'fail', text: r.error };
    } catch (e) { tests.tmdb = { state: 'fail', text: e.message }; }
  }

  async function testPlex() {
    tests.plex = { state: 'running' };
    try {
      plexLibs = await api.plexLibraries();
      plexError = null;
      tests.plex = { state: 'ok', text: `Connected · ${plexLibs.length} ${plexLibs.length === 1 ? 'library' : 'libraries'}` };
    } catch (e) { tests.plex = { state: 'fail', text: e.message }; }
  }

  async function testMediux() {
    tests.mediux = { state: 'running' };
    try {
      mediux = await api.mediuxStatus();
      if (!mediux.enabled) tests.mediux = { state: 'fail', text: 'Mediux is turned off (save with Enable Mediux ticked first)' };
      else if (mediux.reachable) tests.mediux = { state: 'ok', text: 'Reachable (public API, no token needed)' };
      else tests.mediux = { state: 'fail', text: mediux.error || 'Not reachable' };
    } catch (e) { tests.mediux = { state: 'fail', text: e.message }; }
  }

  async function testTpdb() {
    tests.tpdb = { state: 'running' };
    try {
      const s = await api.tpdbStatus(true);
      if (!s.enabled) tests.tpdb = { state: 'fail', text: 'ThePosterDB is turned off (save with Enable ThePosterDB ticked first)' };
      else if (!s.scrape) tests.tpdb = { state: 'ok', text: 'ZIP import only (website reading is off)' };
      else if (s.reachable) tests.tpdb = { state: 'ok', text: 'theposterdb.com answered' };
      else tests.tpdb = { state: 'fail', text: s.error || 'Not reachable' };
    } catch (e) { tests.tpdb = { state: 'fail', text: e.message }; }
  }

  // At least one artwork source must stay on; ThePosterDB counts when one
  // of its two ways in is on. The last one on can't be unticked.
  const tpdbOn = $derived(!!settings?.tpdbEnabled && (settings?.tpdbScrapeEnabled !== false || settings?.tpdbZipEnabled !== false));
  const sourcesOn = $derived(!settings ? 3 :
    (settings.tmdbEnabled !== false ? 1 : 0) + (settings.mediuxEnabled !== false ? 1 : 0) + (tpdbOn ? 1 : 0));
  const lastSourceHint = 'At least one artwork source (TMDB, Mediux or ThePosterDB) must stay on.';

  async function testSilo() {
    tests.silo = { state: 'running' };
    try {
      const r = await api.testSilo();
      tests.silo = r.ok ? { state: 'ok', text: `Connected as admin · ${r.error ?? ''}`.replace(/ · $/, '') }
                        : { state: 'fail', text: r.error };
    } catch (e) { tests.silo = { state: 'fail', text: e.message }; }
  }

  // Escape presses Close (asking first if there are unsaved changes);
  // Enter presses Save when there is something to save.
  function onKeydown(e) {
    if (dialog.open) return;
    if (e.key === 'Escape') { e.preventDefault(); requestClose(); return; }
    if (isDefaultEnter(e) && dirty && !saving) { e.preventDefault(); save(); }
  }

  const SOURCE_LABEL = { override: 'Set here', env: 'From .env', unset: 'Not set', default: 'Default' };
</script>

<svelte:window onkeydown={onKeydown} />

{#snippet sourceBadge(field, info)}
  {#if resets[field]}
    <span class="badge env">Will use .env after Save</span>
  {:else}
    <span class="badge {info.source}">{SOURCE_LABEL[info.source]}</span>
  {/if}
{/snippet}

{#snippet secretField(field, label, info, placeholderWhenUnset, help)}
  <div class="field">
    <div class="field-head">
      <label for={`f-${field}`}>{label}</label>
      {@render sourceBadge(field, info)}
      {#if info.source === 'override' && !resets[field]}
        {#if info.envSet}
          <button type="button" class="link" onclick={() => useEnv(field)}
            title={`Go back to the .env value (${info.envHint ?? 'set'})`}>Use .env value</button>
        {:else if OPTIONAL_SECRETS[field]}
          <button type="button" class="link" onclick={() => useEnv(field)}
            title={`Remove the saved value (${OPTIONAL_SECRETS[field]} turns off; .env has none)`}>Remove</button>
        {/if}
      {/if}
    </div>
    <input
      id={`f-${field}`}
      class="input mono"
      type="password"
      autocomplete="off"
      spellcheck="false"
      bind:value={edit[field]}
      oninput={() => onEdit(field)}
      placeholder={resets[field]
        ? (info.envSet ? `Will use .env value ${info.envHint ?? ''}` : 'Will be removed')
        : info.hint ? `Saved: ${info.hint}` : placeholderWhenUnset}
    />
    {#if help}<p class="help">{help}</p>{/if}
  </div>
{/snippet}

{#snippet testRow(key, onTest, disabled)}
  <div class="test-row">
    <button class="btn small" onclick={onTest} disabled={disabled || tests[key]?.state === 'running'}
      title={disabled ? 'Save your changes first, then test' : 'Check the saved values'}>
      {#if tests[key]?.state === 'running'}<span class="spinner tiny"></span>{/if}
      Test connection
    </button>
    {#if disabled}
      <span class="test-note">Save to test the new value</span>
    {:else if tests[key]?.state === 'ok'}
      <span class="test-ok"><Icon name="check" size={14} /> {tests[key].text}</span>
    {:else if tests[key]?.state === 'fail'}
      <span class="test-fail">{tests[key].text}</span>
    {/if}
  </div>
{/snippet}

<div class="backdrop" role="presentation" onclick={(e) => { if (e.target === e.currentTarget) requestClose(); }}>
  <div class="modal" role="dialog" aria-modal="true" use:modalFocus aria-labelledby="settings-title">
    <header class="m-head">
      <div class="m-title" id="settings-title">Settings</div>
      <button class="icon-btn" onclick={requestClose} title="Close" aria-label="Close"><Icon name="close" /></button>
    </header>

    <nav class="tabs" role="tablist" aria-label="Settings sections">
      {#each TABS as t (t.id)}
        <button
          role="tab"
          class="tab"
          class:active={tab === t.id}
          aria-selected={tab === t.id}
          onclick={() => (tab = t.id)}
        >
          <span class="t-full">{t.label}</span><span class="t-short">{t.short ?? t.label}</span>
          {#if dirtyTabs[t.id]}<span class="dot" title="Unsaved changes"></span>{/if}
        </button>
      {/each}
    </nav>

    <div class="m-body">
      {#if tab === 'about'}
        <AboutContent />

      {:else if loading || !settings || !libraries || !conn}
        <div class="center"><div class="spinner"></div></div>

      {:else if tab === 'general'}
        <section>
          <h3>Display</h3>
          <div class="field">
            <span class="label">Default grid size</span>
            <Segment small label="Default grid size" value={settings.gridSize}
              items={GRID_SIZES.map((g) => ({ id: g.id, title: g.name }))}
              onChange={(g) => (settings.gridSize = g)} />
          </div>
          <label class="check">
            <input type="checkbox" bind:checked={settings.showTMDBID} />
            <span>Show TMDB ID under posters in results</span>
          </label>
          <label class="check">
            <input type="checkbox" bind:checked={settings.plexShowAssetPreview} />
            <span>Show artwork previews before updating media servers</span>
          </label>
          <p class="help indent">A thumbnail beside each image in Update Plex, Update Silo and Update Servers. Tap one to view it full screen.</p>
          <label class="check">
            <input type="checkbox" bind:checked={settings.showFirstResultLocalAssets} />
            <span>Show local assets for the first search result</span>
          </label>
          <p class="help indent">Opens the local artwork panel on the top result after each search.</p>
          <div class="field phone-source">
            <span class="label">Preferred artwork source on phones</span>
            <Segment small label="Preferred artwork source on phones" value={settings.phoneSource ?? 'tmdb'}
              items={[{ id: 'tmdb', title: 'TMDB' }, { id: 'mediux', title: 'Mediux' }, { id: 'tpdb', title: 'ThePosterDB' }]}
              onChange={(id) => (settings.phoneSource = id)} />
            <p class="help">A phone shows one source at a time for each title, starting with this one. If it is turned off,
              the first one that is on is used.</p>
          </div>
        </section>

        <section>
          <h3>Saving &amp; updates</h3>
          <label class="check">
            <input type="checkbox" bind:checked={settings.overwriteExistingDownloads} />
            <span>Always overwrite existing images when saving</span>
          </label>
          <p class="help indent">TMDB, Mediux and ThePosterDB. When off, you are asked to overwrite, keep both or cancel.</p>
          <label class="check">
            <input type="checkbox" bind:checked={settings.alwaysUpdate4K} />
            <span>Always update 4K library</span>
          </label>
          <p class="help indent">Pre-ticks “Also update the 4K library” in Update Plex; you can still untick it.</p>
          <label class="check">
            <input type="checkbox" bind:checked={settings.combineServerUpdates} />
            <span>Combine Update Plex and Update Silo</span>
          </label>
          <p class="help indent">Replaces the two buttons with one <strong>Update Servers</strong> button that updates
            Plex and Silo together. Only when both are set up.</p>
        </section>

        <section>
          <h3>Library posters</h3>
          <p class="help">Shown while the search box is empty. Each grid opens in this order; its sort menu changes it for that visit.</p>
          <div class="grid3">
            <label class="field">
              <span class="label">Shows</span>
              <select class="input" bind:value={settings.gridSortTV}>
                {#each GRID_SORTS as [k, label] (k)}<option value={k}>{label}</option>{/each}
              </select>
            </label>
            <label class="field">
              <span class="label">Movies</span>
              <select class="input" bind:value={settings.gridSortMovie}>
                {#each GRID_SORTS.filter(([k]) => !k.startsWith('episode-')) as [k, label] (k)}<option value={k}>{label}</option>{/each}
              </select>
            </label>
            <label class="field">
              <span class="label">Collections</span>
              <select class="input" bind:value={settings.gridSortCollection}>
                {#each GRID_SORTS.filter(([k]) => !k.startsWith('episode-') && !k.startsWith('released-')) as [k, label] (k)}<option value={k}>{label}</option>{/each}
              </select>
            </label>
            <label class="field">
              <span class="label">Refresh interval (minutes)</span>
              <input class="input" type="number" min="0" max="43200" step="1" inputmode="numeric" required
                bind:value={settings.gridRefreshMinutes} />
            </label>
          </div>
          <p class="help">Posters older than the refresh interval are read from your servers again by themselves.
            0 turns this off; the ↻ button always works.</p>
        </section>

        <section>
          <h3>Full library scan</h3>
          <p class="help">Images are sent one at a time, with these pauses. Longer pauses are easier on Plex and Silo.
            A scan already running keeps its pauses.</p>
          <div class="grid3">
            <label class="field">
              <span class="label">Pause between titles</span>
              <select class="input" bind:value={settings.scanTitlePause}>
                {#each pauses(TITLE_PAUSES, settings.scanTitlePause) as v (v)}<option value={v}>{seconds(v)}</option>{/each}
              </select>
            </label>
            <label class="field">
              <span class="label">Pause between images</span>
              <select class="input" bind:value={settings.scanImagePause}>
                {#each pauses(IMAGE_PAUSES, settings.scanImagePause) as v (v)}<option value={v}>{seconds(v)}</option>{/each}
              </select>
            </label>
          </div>
        </section>

        <section>
          <h3>Storage</h3>
          <div class="readonly">
            <div class="ro-row">
              <span class="ro-label">Asset folder</span>
              <span class="mono ro-value">{conn.assetPathHost ?? '(not reported)'}</span>
            </div>
            <div class="ro-row">
              <span class="ro-label">Mounted at</span>
              <span class="mono ro-value">{conn.assetPath}</span>
            </div>
            <div class="ro-row">
              <span class="ro-label">Config file</span>
              <span class="mono ro-value">{conn.configPath}</span>
            </div>
          </div>
          <p class="help">
            The asset folder is a Docker volume, fixed before the app starts, so it can't be changed here.
            To move it, set <code>ASSET_PATH_HOST</code> in <code>.env</code> on the server and run
            <code>docker compose up -d</code>.
          </p>
        </section>

        {#if session}
          <section>
            <h3>Access</h3>
            <div class="readonly">
              {#if session.mode === 'trustedNetwork'}
                <div class="ro-row">
                  <span class="ro-label">Signed in by</span>
                  <span class="ro-value"><span class="mode-dot lan"></span>LAN access without password</span>
                </div>
                <div class="ro-row">
                  <span class="ro-label">Trusted network</span>
                  <span class="mono ro-value">{session.trustedNetworks.join(', ')}</span>
                </div>
              {:else}
                <div class="ro-row">
                  <span class="ro-label">Signed in by</span>
                  <span class="ro-value"><span class="mode-dot"></span>Password · <a href="/logout" onclick={signOut}>Sign out</a></span>
                </div>
              {/if}
              {#if session.clientAddress}
                <div class="ro-row">
                  <span class="ro-label">This device</span>
                  <span class="mono ro-value">{session.clientAddress}</span>
                </div>
              {/if}
            </div>
            {#if session.mode === 'trustedNetwork'}
              <p class="help">Any device on a trusted network can use Arya without the password. To change this, set
                <code>TRUSTED_NETWORKS</code> in <code>.env</code> on the server and run
                <code>docker compose up -d</code>.</p>
            {/if}
          </section>
        {/if}

      {:else if tab === 'connections'}
        <p class="intro">
          Values come from <code>.env</code>. Anything you save here overrides <code>.env</code> immediately,
          without a restart, and is stored in <code>config.json</code>. Keys and tokens are never shown in full:
          type a new one to replace it.
        </p>
        <p class="intro">Set up <strong>Plex, Silo or both</strong>. At least one needs an address and a key.</p>

        <section class="card">
          <div class="card-head"><span class="source-badge plex">Plex</span></div>
          <div class="field">
            <div class="field-head">
              <label for="f-plexServer">Server URL</label>
              {@render sourceBadge('plexServer', conn.plexServer)}
              {#if conn.plexServer.source === 'override' && !resets.plexServer}
                <button type="button" class="link" onclick={() => useEnv('plexServer')}
                  title={conn.plexServer.envValue ? `Go back to ${conn.plexServer.envValue}` : 'Clear the saved address'}>
                  {conn.plexServer.envValue ? 'Use .env value' : 'Clear'}
                </button>
              {/if}
            </div>
            <input id="f-plexServer" class="input mono" spellcheck="false" autocomplete="off"
              bind:value={edit.plexServer} oninput={() => onEdit('plexServer')}
              placeholder="http://192.168.1.10:32400" />
          </div>
          {@render secretField('plexToken', 'Token (X-Plex-Token)', conn.plexToken, 'Not set: Plex is off', null)}
          {@render testRow('plex', testPlex, cardDirty(['plexServer', 'plexToken']))}
        </section>

        <section class="card">
          <div class="card-head"><span class="source-badge silo">Silo</span></div>
          <div class="field">
            <div class="field-head">
              <label for="f-siloServer">Server URL</label>
              {@render sourceBadge('siloServer', conn.siloServer)}
              {#if conn.siloServer.source === 'override' && !resets.siloServer}
                <button type="button" class="link" onclick={() => useEnv('siloServer')}
                  title={conn.siloServer.envValue ? `Go back to ${conn.siloServer.envValue}` : 'Clear the saved address'}>
                  {conn.siloServer.envValue ? 'Use .env value' : 'Clear'}
                </button>
              {/if}
            </div>
            <input id="f-siloServer" class="input mono" spellcheck="false" autocomplete="off"
              bind:value={edit.siloServer} oninput={() => onEdit('siloServer')}
              placeholder="http://192.168.1.20:8090" />
          </div>
          {@render secretField('siloApiKey', 'API key', conn.siloApiKey, 'Not set: Silo is off',
            'The key must belong to a Silo admin account: artwork changes are admin-only in Silo.')}
          {@render testRow('silo', testSilo, cardDirty(['siloServer', 'siloApiKey']))}
        </section>

        <section class="card">
          <div class="card-head"><span class="source-badge tmdb">TMDB</span></div>
          <label class="check" title={settings.tmdbEnabled !== false && sourcesOn === 1 ? lastSourceHint : ''}>
            <input type="checkbox" bind:checked={settings.tmdbEnabled}
              disabled={settings.tmdbEnabled !== false && sourcesOn === 1} />
            <span>Enable TMDB artwork</span>
          </label>
          <p class="help indent">TMDB's Posters, Backdrops and Logos buttons. Off only hides TMDB as an artwork
            source: search, titles and folder names still come from TMDB, so the API key stays required.</p>
          {@render secretField('tmdbApiKey', 'API key (v3)', conn.tmdbApiKey, 'Required', null)}
          {@render testRow('tmdb', testTmdb, cardDirty(['tmdbApiKey']))}
        </section>

        <section class="card">
          <div class="card-head"><span class="source-badge mediux">Mediux</span><span class="optional">no token needed</span></div>
          <label class="check" title={settings.mediuxEnabled !== false && sourcesOn === 1 ? lastSourceHint : ''}>
            <input type="checkbox" bind:checked={settings.mediuxEnabled}
              disabled={settings.mediuxEnabled !== false && sourcesOn === 1} />
            <span>Enable Mediux</span>
          </label>
          <p class="help indent">Mediux artwork buttons and Show Local's "On Mediux" hints.</p>
          <div class="pref-langs">
            <span class="ro-label">Preferred languages</span>
            <p class="help">Sets in these languages are listed first, in this order.</p>
            <ol class="lang-list">
              {#each settings.mediuxLanguages ?? [] as code, i (code)}
                <li>
                  <span>{mediuxLangName(code)} <span class="tertiary">({code})</span></span>
                  <span class="lang-actions">
                    <button type="button" class="btn compact" disabled={i === 0} title="Move up" onclick={() => moveLang(i, -1)}>↑</button>
                    <button type="button" class="btn compact" disabled={i === (settings.mediuxLanguages.length - 1)} title="Move down" onclick={() => moveLang(i, 1)}>↓</button>
                    <button type="button" class="btn compact" title="Remove" onclick={() => removeLang(i)}>✕</button>
                  </span>
                </li>
              {/each}
            </ol>
            <div class="lang-add">
              <select bind:value={addLang} aria-label="Add a language">
                <option value="">Add a language…</option>
                <option value="xx">Textless (xx)</option>
                {#each mediuxLangs.filter((l) => l.code !== 'xx') as l (l.code)}
                  <option value={l.code}>{l.name} ({l.code})</option>
                {/each}
              </select>
              <button type="button" class="btn compact" disabled={!addLang} onclick={addPreferredLang}>Add</button>
            </div>
          </div>
          {@render testRow('mediux', testMediux, false)}
        </section>

        <section class="card">
          <div class="card-head"><span class="source-badge tpdb">ThePosterDB</span><span class="optional">no account needed</span></div>
          <label class="check" title={tpdbOn && sourcesOn === 1 ? lastSourceHint : ''}>
            <input type="checkbox" bind:checked={settings.tpdbEnabled}
              disabled={tpdbOn && sourcesOn === 1} />
            <span>Enable ThePosterDB</span>
          </label>
          <p class="help indent">ThePosterDB's Posters and Sets buttons (posters, show covers, season posters and
            collection posters; ThePosterDB has no backdrops, logos or title cards).</p>
          <label class="check sub">
            <input type="checkbox" bind:checked={settings.tpdbScrapeEnabled}
              disabled={!settings.tpdbEnabled || (settings.tpdbZipEnabled === false) } />
            <span>Read ThePosterDB's website</span>
          </label>
          <p class="help indent2">ThePosterDB has no API, so titles, sets and posters are read from its web pages,
            one request at a time and cached. Off by default: this goes against ThePosterDB's terms of
            service. ZIP import is the way they prefer.</p>
          <label class="check sub">
            <input type="checkbox" bind:checked={settings.tpdbZipEnabled}
              disabled={!settings.tpdbEnabled || (settings.tpdbScrapeEnabled === false)} />
            <span>Import ThePosterDB ZIP files</span>
          </label>
          <p class="help indent2">Upload a set's ZIP (downloaded from ThePosterDB while signed in) and save its
            posters to the title. No website reading involved.</p>
          {@render testRow('tpdb', testTpdb, false)}
        </section>

        <section class="card">
          <div class="card-head"><span class="source-badge pum">Plex Unavailable Manager</span><span class="optional">optional</span></div>
          <div class="field">
            <div class="field-head"><label for="f-pumURL">Address</label></div>
            <input id="f-pumURL" class="input" type="url" inputmode="url" autocomplete="off" spellcheck="false"
              placeholder="http://192.168.1.10:33400" bind:value={settings.pumURL} />
          </div>
          <p class="help">
            Adds a <strong>Check files</strong> button to movie and show results that opens the title in
            Plex Unavailable Manager. Leave empty to hide it. In Plex Unavailable Manager, set
            <code>ARYA_URL</code> to this app's address for its <strong>Artwork</strong> button.
          </p>
        </section>

      {:else if tab === 'libraries'}
        {#if !plexReady}
          <p class="intro">Plex is not set up, so there is nothing to choose here. Silo needs no library settings:
            Arya uses all of its libraries. To add Plex, enter its address and token under Connections.</p>
        {:else}
        <p class="intro">Which Plex library each kind of title is updated in. The 4K slots are optional.</p>
        {#if plexError}
          <p class="warn-text">Couldn't load Plex libraries for the picker ({plexError}). You can still type section IDs.</p>
        {/if}
        <div class="lib-grid">
          <span class="lib-h">Slot</span><span class="lib-h">Plex library</span><span class="lib-h">Asset folder</span>
          {#each SLOTS as slot (slot.key)}
            <span class="lib-label">{slot.label}</span>
            {#if plexLibs.length > 0}
              <select class="input" aria-label={`Plex library for ${slot.label}`} value={libraries[slot.key].sectionId}
                onchange={(e) => applyLib(slot.key, e.currentTarget.value)}>
                <option value="">None</option>
                {#each plexLibs as lib (lib.key)}
                  <option value={lib.key}>{lib.title} (#{lib.key}, {lib.type})</option>
                {/each}
              </select>
            {:else}
              <input class="input" placeholder="Section ID" bind:value={libraries[slot.key].sectionId} />
            {/if}
            <input class="input mono" placeholder="shows / movies" bind:value={libraries[slot.key].assetFolder} />
          {/each}
        </div>
        <p class="help">Asset folder is the sub-folder of the asset folder for that library, typically “shows” or “movies”.</p>
        {/if}

      {:else if tab === 'advanced'}
        <section>
          <h3>Cache</h3>
          <div class="grid3">
            <label class="field">
              <span class="label">Search history</span>
              <input class="input" type="number" min="1" bind:value={settings.maxHistoryItems} />
              <span class="help">Searches remembered</span>
            </label>
            <label class="field">
              <span class="label">Cached items</span>
              <input class="input" type="number" min="1" bind:value={settings.maxCachedItems} />
              <span class="help">TMDB / Mediux results kept</span>
            </label>
            <label class="field">
              <span class="label">Thumbnail multiplier</span>
              <input class="input" type="number" min="1" bind:value={settings.cacheMultiplier} />
              <span class="help">Thumbnails per cached item</span>
            </label>
          </div>
        </section>

        <section>
          <h3>Logging</h3>
          <div class="field">
            <div class="field-head">
              <label for="f-logLevel">Log level</label>
              {@render sourceBadge('logLevel', { ...conn.logLevel, envSet: !!conn.logLevel.envValue })}
              {#if conn.logLevel.source === 'override' && !resets.logLevel}
                <button type="button" class="link" onclick={() => useEnv('logLevel')}>
                  Use .env value{conn.logLevel.envValue ? ` (${conn.logLevel.envValue})` : ''}
                </button>
              {/if}
            </div>
            <select id="f-logLevel" class="input narrow" bind:value={edit.logLevel} onchange={() => onEdit('logLevel')}>
              {#each conn.logLevels as l}<option value={l}>{l}</option>{/each}
            </select>
            <p class="help">Applies immediately. “debug” or “trace” help when troubleshooting; “info” is normal.</p>
          </div>
        </section>
      {/if}
    </div>

    {#if !loading && settings}
      <footer class="m-foot">
        <span class="unsaved" class:show={dirty}>Unsaved changes</span>
        <button class="btn" onclick={requestClose}>Close <kbd>Esc</kbd></button>
        <button class="btn btn-primary" disabled={saving || !dirty} onclick={save}>
          {saving ? 'Saving…' : 'Save'} <kbd>↵</kbd>
        </button>
      </footer>
    {/if}
  </div>
</div>

<style>
  .backdrop {
    position: fixed; inset: 0;
    background: rgba(0,0,0,0.55);
    display: flex; align-items: center; justify-content: center;
    z-index: 200; padding: 20px;
  }
  .modal {
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    border-radius: 12px;
    width: 680px; max-width: 100%;
    /* Fixed height so switching tabs does not make the dialog jump. */
    height: min(680px, 88vh);
    display: flex; flex-direction: column;
    box-shadow: 0 20px 60px rgba(0,0,0,.5);
  }
  .m-head {
    display: flex; justify-content: space-between; align-items: center;
    padding: 14px 18px 10px;
  }
  .m-title { font-weight: 600; font-size: 16px; }
  .icon-btn { background: transparent; border: none; color: var(--text-secondary); }
  .icon-btn:hover { color: var(--text); }

  .tabs {
    display: flex; gap: 2px; padding: 0 12px;
    border-bottom: 1px solid var(--border-subtle);
    overflow-x: auto; scrollbar-width: none;
  }
  .tabs::-webkit-scrollbar { display: none; }
  .tab {
    position: relative; flex-shrink: 0;
    background: none; border: none; color: var(--text-secondary);
    padding: 9px 12px 10px; font-size: 13px; font-weight: 500;
    border-bottom: 2px solid transparent; margin-bottom: -1px;
    display: inline-flex; align-items: center; gap: 6px;
  }
  .tab:hover { color: var(--text); }
  .tab.active { color: var(--text); border-bottom-color: var(--accent); }
  .t-short { display: none; }
  .dot { width: 6px; height: 6px; border-radius: 50%; background: var(--warning); }

  .m-body { padding: 16px 18px; overflow-y: auto; flex: 1; }
  .m-foot {
    display: flex; justify-content: flex-end; align-items: center; gap: 8px;
    padding: 12px 18px; border-top: 1px solid var(--border-subtle);
  }
  .unsaved { margin-right: auto; font-size: 12px; color: var(--warning); opacity: 0; transition: opacity .15s; }
  .unsaved.show { opacity: 1; }

  section { margin-bottom: 22px; }
  section:last-child { margin-bottom: 4px; }
  h3 { font-size: 12px; text-transform: uppercase; letter-spacing: 0.05em; color: var(--text-secondary); margin: 0 0 10px; font-weight: 600; }
  .intro { font-size: 12px; color: var(--text-secondary); margin: 0 0 14px; line-height: 1.5; }
  .help { font-size: 12px; color: var(--text-tertiary); margin: 4px 0 0; line-height: 1.45; }
  .help.indent { margin: -4px 0 10px 26px; }
  .check.sub { margin-left: 26px; }
  .help.indent2 { margin: -4px 0 10px 52px; }
  .check:has(input:disabled) { opacity: 0.75; }
  .warn-text { font-size: 12px; color: var(--warning); margin: 0 0 10px; }
  code { font-family: var(--mono); font-size: 11.5px; background: var(--bg-input); padding: 1px 4px; border-radius: 3px; }
  .mono { font-family: var(--mono); }

  .check { display: flex; align-items: center; gap: 8px; margin: 10px 0; }
  .field { display: block; margin: 0 0 14px; }
  .field:last-child { margin-bottom: 0; }
  .label, .field-head label { font-size: 13px; }
  .label { display: block; margin-bottom: 6px; }
  .field-head { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; flex-wrap: wrap; }
  .narrow { max-width: 200px; }

  .badge { font-size: 11px; padding: 1px 7px; border-radius: 10px; border: 1px solid var(--border); color: var(--text-secondary); }
  .badge.override { border-color: var(--accent); color: #9cc2ff; }
  .badge.unset { border-color: var(--warning); color: #f5cf8f; }
  .link { background: none; border: none; color: var(--accent-text); font-size: 12px; padding: 0; margin-left: auto; }
  .link:hover:not(:disabled) { text-decoration: underline; }
  .link:disabled { color: var(--text-tertiary); cursor: not-allowed; }

  .card {
    border: 1px solid var(--border-subtle); border-radius: var(--radius);
    background: var(--bg); padding: 12px 14px 14px; margin-bottom: 12px;
  }
  .card-head { display: flex; align-items: center; gap: 8px; margin-bottom: 12px; }
  .optional { font-size: 11px; color: var(--text-tertiary); }
  :global(.source-badge.plex) { color: #e5a00d; border-color: #e5a00d; }
  .test-row { display: flex; align-items: center; gap: 10px; margin-top: 12px; flex-wrap: wrap; }
  .btn.small { padding: 4px 10px; font-size: 12px; }
  .spinner.tiny { width: 12px; height: 12px; border-width: 2px; }
  .test-ok { font-size: 12px; color: var(--success); display: inline-flex; align-items: center; gap: 4px; }
  .test-fail { font-size: 12px; color: var(--danger-text); }
  .test-note { font-size: 12px; color: var(--text-tertiary); }

  .readonly { border: 1px solid var(--border-subtle); border-radius: var(--radius-sm); background: var(--bg-input); }
  .ro-row { display: flex; gap: 12px; padding: 8px 12px; border-bottom: 1px solid var(--border-subtle); }
  .ro-row:last-child { border-bottom: none; }
  .ro-label { flex: 0 0 100px; font-size: 12px; color: var(--text-secondary); }
  .ro-value { font-size: 12px; word-break: break-all; }
  .ro-value a { color: var(--accent-text); }
  .mode-dot { display: inline-block; width: 6px; height: 6px; margin-right: 6px; vertical-align: middle; border-radius: 50%; background: var(--success); }
  .mode-dot.lan { background: var(--warning); }

  .lib-grid { display: grid; grid-template-columns: 90px 1fr 140px; gap: 8px; align-items: center; margin-bottom: 8px; }
  .lib-h { font-size: 11px; text-transform: uppercase; letter-spacing: .05em; color: var(--text-tertiary); }
  .lib-label { font-size: 13px; }
  .grid3 { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; }
  .grid3 .field { margin: 0; }
  .grid3 .help { display: block; }

  .center { display: flex; justify-content: center; padding: 40px; }

  /* Phones: full-screen sheet, compact tab labels, stacked grids. */
  @media (max-width: 640px) {
    .backdrop { padding: 0; }
    .modal {
      width: 100%; height: 100%; max-height: none; border-radius: 0; border: none;
      padding-top: env(safe-area-inset-top); padding-bottom: env(safe-area-inset-bottom);
    }
    .t-full { display: none; }
    .t-short { display: inline; }
    .tabs { padding: 0 8px; }
    .tab { padding: 9px 7px 10px; }
    .grid3 { grid-template-columns: 1fr; }
    .lib-grid { grid-template-columns: 70px 1fr; }
    .lib-grid .lib-h:nth-child(3) { display: none; }
    .lib-grid input.mono { grid-column: 2; }
    .input { font-size: 16px; } /* no iOS zoom on focus */
    .narrow { max-width: none; }
  }
  kbd {
    font: inherit; font-size: 10px; opacity: 0.65; margin-left: 4px;
    border: 1px solid currentColor; border-radius: 4px; padding: 0 4px;
  }
  @media (hover: none) and (pointer: coarse) { kbd { display: none; } }
  .pref-langs { margin-top: 12px; }
  .lang-list { list-style: none; margin: 6px 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
  .lang-list li {
    display: flex; align-items: center; justify-content: space-between; gap: 10px;
    padding: 4px 8px; border: 1px solid var(--border-subtle); border-radius: var(--radius-sm);
  }
  .lang-actions { display: inline-flex; gap: 4px; }
  .lang-add { display: flex; gap: 6px; align-items: center; }
  .lang-add select {
    background: var(--bg-input); border: 1px solid var(--border); color: var(--text);
    border-radius: var(--radius-sm); padding: 4px 6px; max-width: 260px;
  }
  .btn.compact { padding: 3px 9px; font-size: 12px; }
</style>
