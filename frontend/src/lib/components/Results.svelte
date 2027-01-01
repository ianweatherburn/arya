<script>
  import { api } from '../api.js';
  import { fadeIn } from '../fadeIn.js';
  import Icon from './Icon.svelte';
  import Segment from './Segment.svelte';
  import SourceBadge from './SourceBadge.svelte';
  import SourceTabs from './SourceTabs.svelte';
  import { viewport } from '../stores/viewport.svelte.js';
  import { tmdbUrl, mediuxUrl, tpdbSearchUrl, openOnTpdb } from '../links.js';
  import LocalAssets from './LocalAssets.svelte';
  import { toasts } from '../stores/toast.svelte.js';
  import { sortResults, SORT_MODES } from '../sortResults.js';
  import { untrack } from 'svelte';

  let {
    results = [], mediaType, query = '', showTmdbId = false, showFirstLocal = false, mediuxEnabled = false, plexEnabled = true, siloEnabled = false, combineUpdates = false,
    tmdbEnabled = true, phoneSource = 'tmdb', tpdb = { enabled: false, scrape: false, zip: false },
    localRefreshKey = 0, pumUrl = '',
    onOpenGallery, onOpenMediux, onOpenTpdb, onPlexUpdate, onSiloUpdate, onServersUpdate, onEditTags
  } = $props();

  // "Check files": open this title in Plex Unavailable Manager, which names
  // titles by their Plex ratingKeys (#item/<HD key>,<4K key>). Same window,
  // so on an iPhone home-screen app it opens in a Safari sheet with Done.
  let checking = $state(null);
  async function checkFiles(item) {
    if (checking) return;
    checking = item.id;
    try {
      const { ratingKeys } = await api.plexKeys(mediaType, item.id, item.title, item.year);
      if (!ratingKeys.length) {
        toasts.error(`'${item.title}' was not found in your Plex libraries.`);
        return;
      }
      window.location.assign(`${pumUrl}/#item/${ratingKeys.join(',')}`);
    } catch (e) {
      toasts.error(`Could not open Plex Unavailable Manager: ${e.message}`);
    } finally {
      checking = null;
    }
  }

  // Sort order, remembered on this device. Newest first by default; see
  // sortResults.js for how exact title matches are kept at the top.
  const SORT_KEY = 'tmdb.resultsSort';
  let sortMode = $state(readSort());
  function readSort() {
    try { return localStorage.getItem(SORT_KEY) === 'relevance' ? 'relevance' : 'newest'; }
    catch { return 'newest'; }
  }
  function setSort(id) {
    sortMode = id;
    try { localStorage.setItem(SORT_KEY, id); } catch { /* private mode etc. */ }
  }
  const sorted = $derived(sortResults(results, query, sortMode));
  // Collections have no dates, so sorting by date would change nothing.
  const canSort = $derived(results.length > 1 && results.some((r) => r.date || r.year));

  // Which result rows have the Show Local panel open, keyed by TMDB id.
  let localOpen = $state({});

  // "Show local assets for the first search result": open the panel on the
  // top row once per new result list. Changing the sort order afterwards
  // does not move it, and the user can still close it.
  let seededResults = null;
  $effect(() => {
    if (results === seededResults) return;
    seededResults = results;
    untrack(() => {
      if (showFirstLocal && sorted.length > 0) localOpen = { ...localOpen, [sorted[0].id]: true };
    });
  });

  function toggleLocal(id) {
    localOpen = { ...localOpen, [id]: !localOpen[id] };
  }

  // Mediux buttons per media type. Season artwork only exists for shows.
  // Season backdrops are one chip away inside the gallery.
  const MEDIUX_BUTTONS = [
    { kind: 'poster', label: 'Posters' },
    { kind: 'backdrop', label: 'Backdrops' },
    { kind: 'logo', label: 'Logos' },
    { kind: 'squareArt', label: 'Square art' },
    { kind: 'seasonPoster', label: 'Season posters', short: 'Seasons', tvOnly: true },
    { kind: 'titlecard', label: 'Title cards', tvOnly: true },
    { kind: 'all', label: 'Sets' }
  ];
  const mediuxButtons = $derived(MEDIUX_BUTTONS.filter((b) => !b.tvOnly || mediaType === 'tv'));

  // ThePosterDB has posters only (title posters, show covers, season
  // posters, collection posters). Posters and Sets read its website; ZIP
  // imports a set ZIP downloaded from ThePosterDB.
  const tpdbButtons = $derived([
    ...(tpdb.scrape ? [
      { view: 'posters', label: 'Posters', title: 'Posters for this title on ThePosterDB' },
      { view: 'sets', label: mediaType === 'tv' ? 'Sets & seasons' : 'Sets', short: 'Sets',
        title: mediaType === 'tv' ? 'ThePosterDB sets, with their season posters' : 'ThePosterDB sets for this title' }
    ] : []),
    ...(tpdb.zip ? [{ view: 'zip', label: 'Import ZIP', short: 'ZIP', title: 'Save posters from a ThePosterDB set ZIP' }] : [])
  ]);

  // The artwork sources that are on, with the title's address on each website.
  const sourcesOf = (item) => [
    ...(tmdbEnabled ? [{ id: 'tmdb', name: 'TMDB', href: tmdbUrl(mediaType, item.id, 'poster'), title: "This title's artwork on TMDB" }] : []),
    ...(mediuxEnabled ? [{ id: 'mediux', name: 'Mediux', href: mediuxUrl(mediaType, item.id), title: 'This title on Mediux' }] : []),
    ...(tpdb.enabled && tpdbButtons.length ? [{
      id: 'tpdb', name: 'TPDb', href: tpdbSearchUrl(mediaType, item.title), title: 'This title on ThePosterDB',
      onclick: tpdb.scrape ? (e) => openOnTpdb(e, mediaType, item) : undefined
    }] : [])
  ];
  // Phones show one of them: the one tapped for this title, else the one
  // preferred in Settings, else the first that is on.
  let chosen = $state({}); // TMDB id -> source
  function sourceFor(item, sources) {
    const on = (id) => sources.some((s) => s.id === id);
    return [chosen[item.id], phoneSource].find(on) ?? sources[0]?.id;
  }

  // Click-to-copy on the title, the year and the TMDB ID under the poster:
  // a plain click copies just that piece; Option/Alt+click on any of them
  // copies the full Kometa-style name, e.g. "Maniac (2018) {tmdb-73411}".
  // navigator.clipboard is only exposed in secure contexts, and this app is
  // normally reached over plain http:// on the LAN, so copyText falls back
  // to the execCommand path there rather than failing silently.
  function fullName(item) {
    return `${item.title}${item.year ? ` (${item.year})` : ''} {tmdb-${item.id}}`;
  }

  async function copyPart(e, item, part) {
    if (e.altKey) {
      const full = fullName(item);
      if (await copyText(full)) toasts.success(`Copied "${full}"`);
      return;
    }
    const text = part === 'year' ? String(item.year) : part === 'id' ? String(item.id) : item.title;
    if (!text) return;
    const what = part === 'year' ? 'year' : part === 'id' ? 'TMDB ID' : 'title';
    if (await copyText(text)) toasts.success(`Copied ${what} "${text}"`);
  }

  const copyHint = 'Click to copy · Option+click copies Title (Year) {tmdb-ID}';

  // Returns true when the text reached the clipboard.
  async function copyText(text) {
    try {
      if (navigator.clipboard && window.isSecureContext) {
        try {
          await navigator.clipboard.writeText(text);
          return true;
        } catch {
          // Permission refused: fall through to the execCommand path.
        }
      }
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.top = '-1000px';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      ta.setSelectionRange(0, ta.value.length);
      const ok = document.execCommand('copy');
      document.body.removeChild(ta);
      if (!ok) throw new Error('execCommand copy rejected');
      return true;
    } catch (err) {
      toasts.error(`Could not copy: ${err.message}`);
      return false;
    }
  }
</script>

{#snippet sourceButtons(source, item)}
  <div class="actions">
    {#if source === 'tmdb'}
      <button class="btn" onclick={() => onOpenGallery?.(item, 'poster')}>Posters</button>
      <button class="btn" onclick={() => onOpenGallery?.(item, 'backdrop')}>Backdrops</button>
      {#if mediaType !== 'collection'}
        <!-- TMDB has no logos for collections. -->
        <button class="btn" onclick={() => onOpenGallery?.(item, 'logo')}>Logos</button>
      {/if}
    {:else if source === 'mediux'}
      {#each mediuxButtons as b (b.kind)}
        <button class="btn" title={b.kind === 'all' ? 'Browse Mediux sets' : `${b.label} on Mediux`}
          onclick={() => onOpenMediux?.(item, b.kind)}
        ><span class="lbl-full">{b.label}</span><span class="lbl-short">{b.short ?? b.label}</span></button>
      {/each}
    {:else}
      {#each tpdbButtons as b (b.view)}
        <button class="btn" title={b.title} onclick={() => onOpenTpdb?.(item, b.view)}
        ><span class="lbl-full">{b.label}</span><span class="lbl-short">{b.short ?? b.label}</span></button>
      {/each}
    {/if}
  </div>
{/snippet}

{#if results.length === 0}
  <div class="empty tertiary">No results. Try a different search.</div>
{:else}
  <div class="results">
    {#if canSort}
      <div class="sort-bar">
        <span class="tertiary">{results.length} results</span>
        <Segment small label="Sort results" value={sortMode} onChange={setSort}
          items={SORT_MODES.map((m) => ({
            id: m.id, title: m.label,
            hint: m.id === 'newest' ? 'Exact title matches first, then newest first' : 'TMDB relevance order'
          }))} />
      </div>
    {/if}
    {#each sorted as item (item.id)}
      <div class="row">
       <div class="row-main">
        <div class="thumb">
          {#if item.posterPath}
            <img src={api.thumbUrl(item.posterPath, 'w185')} alt="" loading="lazy" use:fadeIn />
          {:else}
            <div class="thumb-empty"></div>
          {/if}
          {#if showTmdbId}
            <button
              class="tmdb-id"
              type="button"
              onclick={(e) => copyPart(e, item, 'id')}
              title={`Copy TMDB ID · Option+click copies ${fullName(item)}`}
              aria-label={`Copy TMDB ID ${item.id} to the clipboard`}
            >{item.id}</button>
          {/if}
        </div>

        <div class="meta">
          <div class="title-line">
            <button type="button" class="title copyable" title={copyHint}
              aria-label={`Copy title ${item.title}`}
              onclick={(e) => copyPart(e, item, 'title')}>{item.title}</button>
            {#if item.year}
              <button type="button" class="year tertiary copyable" title={copyHint}
                aria-label={`Copy year ${item.year}`}
                onclick={(e) => copyPart(e, item, 'year')}>{item.year}</button>
            {/if}
            <!-- Top right: Check files (Plex Unavailable Manager, when set
                 up; not for collections), Edit tags (not for collections
                 either), then the local artwork toggle.
                 Green closed folder = click to show local artwork; orange
                 open folder = click to hide it. -->
            <span class="title-actions">
            {#if pumUrl && mediaType !== 'collection'}
              <button
                class="pum-toggle"
                type="button"
                disabled={checking === item.id}
                aria-label="Check files"
                title="Check files: open this title in Plex Unavailable Manager"
                onclick={() => checkFiles(item)}
              >
                {#if checking === item.id}<span class="mini-spinner"></span>{:else}<Icon name="bolt" size={14} />{/if}
              </button>
            {/if}
            {#if mediaType !== 'collection' && (plexEnabled || siloEnabled)}
              <button
                class="tag-toggle"
                type="button"
                aria-label="Edit genres, collections and labels"
                title="Edit genres, collections and labels"
                onclick={() => onEditTags?.(item)}
              ><Icon name="tag" size={14} /></button>
            {/if}
            <button
              class="local-toggle"
              type="button"
              class:active={localOpen[item.id]}
              aria-expanded={!!localOpen[item.id]}
              aria-label={localOpen[item.id] ? 'Hide local artwork' : 'Show local artwork'}
              title={localOpen[item.id]
                ? 'Hide the artwork saved locally for this title'
                : 'Show the artwork saved locally for this title'}
              onclick={() => toggleLocal(item.id)}
            >
              <Icon name={localOpen[item.id] ? 'folderOpen' : 'folder'} size={15} />
            </button>
            </span>
          </div>
          {#if item.overview}
            <p class="overview muted">{item.overview}</p>
          {/if}
        </div>

          <!-- Direct child of .row-main so phones can give it the full card
               width; on desktop the grid places it under the text as before. -->
          <div class="button-area">
           <div class="sources">
          {#if viewport.narrow}
            <!-- Phones: one source at a time, to save space. -->
            {@const sources = sourcesOf(item)}
            {@const source = sourceFor(item, sources)}
            {#if source}
              <SourceTabs {sources} value={source} onChange={(id) => (chosen = { ...chosen, [item.id]: id })} />
              {@render sourceButtons(source, item)}
            {/if}
          {:else}
            {#each sourcesOf(item) as s (s.id)}
              <div class="source-row">
                <SourceBadge source={s.id} href={s.href} title={s.title} onclick={s.onclick}>{s.name}</SourceBadge>
                {@render sourceButtons(s.id, item)}
              </div>
            {/each}
          {/if}
           </div>

           <!-- Update Plex and Update Silo, for the servers that are set up. -->
           <div class="side">
            {#if combineUpdates && plexEnabled && siloEnabled}
              <button class="btn servers-btn" onclick={() => onServersUpdate?.(item)}
                title="Send the artwork saved locally for this title to Plex and Silo">
                <Icon name="servers" size={15} /> Update Servers
              </button>
            {:else}
            {#if plexEnabled}
              <button class="btn plex-btn" onclick={() => onPlexUpdate?.(item)}
                title="Send the artwork saved locally for this title to Plex">
                <Icon name="squareChevronRight" size={15} /> Update Plex
              </button>
            {/if}
            {#if siloEnabled}
              <button class="btn silo-btn" onclick={() => onSiloUpdate?.(item)}
                title="Send the artwork saved locally for this title to Silo">
                <Icon name="pyramid" size={15} /> Update Silo
              </button>
            {/if}
            {/if}
           </div>
          </div>
       </div>
        {#if localOpen[item.id]}
          <LocalAssets
            {item} {mediaType} refreshKey={localRefreshKey} {mediuxEnabled}
            onOpenMediux={(kind, season) => onOpenMediux?.(item, kind, season)}
          />
        {/if}
      </div>
    {/each}
  </div>
{/if}

<style>
  .empty { padding: 40px; text-align: center; }
  .results { display: flex; flex-direction: column; gap: 10px; }
  .sort-bar { display: flex; align-items: center; justify-content: space-between; gap: 12px; font-size: 12px; }
  .row {
    background: var(--bg-elevated);
    border: 1px solid var(--border-subtle);
    border-radius: var(--radius);
    padding: 12px;
  }
  /* Desktop: poster on the left spanning both rows; text, then buttons. */
  .row-main {
    display: grid;
    grid-template-columns: 80px minmax(0, 1fr);
    grid-template-rows: auto auto;
    column-gap: 14px;
  }
  .row-main > .thumb { grid-row: 1 / span 2; }
  .row-main > .meta { grid-column: 2; }
  .row-main > .button-area { grid-column: 2; }
  .lbl-short { display: none; }
  .thumb { flex: 0 0 80px; }
  .thumb img { width: 80px; aspect-ratio: 2 / 3; border-radius: 6px; display: block; }
  .tmdb-id {
    display: block;
    width: 80px;
    margin-top: 6px;
    padding: 2px 0;
    background: transparent;
    border: none;
    color: var(--text-secondary);
    font-family: var(--mono);
    font-size: 11px;
    text-align: center;
    cursor: copy;
  }
  .tmdb-id:hover { color: var(--text); }
  .thumb-empty {
    width: 80px; height: 120px;
    background: var(--bg-input);
    border-radius: 6px;
  }
  .meta { flex: 1; min-width: 0; }
  .title-line { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .title { font-size: 16px; font-weight: 600; min-width: 0; overflow-wrap: anywhere; }
  /* Title and year copy on click (see copyPart). Buttons reset to look
     like the plain text they were. */
  .copyable {
    background: none; border: none; padding: 0; margin: 0;
    font: inherit; color: inherit; text-align: left;
    cursor: copy; border-radius: 3px;
  }
  .title.copyable { font-size: 16px; font-weight: 600; color: var(--text); }
  .year.copyable { font-size: 14px; color: var(--text-tertiary); }
  .copyable:hover { text-decoration: underline; text-decoration-color: var(--text-tertiary); text-underline-offset: 3px; }
  .copyable:focus-visible, .local-toggle:focus-visible, .pum-toggle:focus-visible, .tag-toggle:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
  /* Check files + tags + local toggle, pinned top right of the title line, 10px
     apart so each is easy to hit on a phone. */
  .title-actions {
    margin-left: auto; align-self: flex-start; flex: 0 0 auto;
    display: inline-flex; align-items: center; gap: 10px;
  }
  /* Check files (Plex Unavailable Manager): same size as the folder. */
  .pum-toggle {
    display: inline-flex; align-items: center; justify-content: center;
    width: 26px; height: 22px; padding: 0; line-height: 0; border-radius: 4px;
    background: transparent;
    border: 1px solid color-mix(in srgb, var(--accent) 55%, transparent);
    color: var(--accent-text);
  }
  .pum-toggle:hover:not(:disabled) { background: color-mix(in srgb, var(--accent) 14%, transparent); border-color: var(--accent); }
  .pum-toggle .mini-spinner { width: 12px; height: 12px; }
  /* Edit tags: same size, in a colour none of its neighbours use. */
  .tag-toggle {
    display: inline-flex; align-items: center; justify-content: center;
    width: 26px; height: 22px; padding: 0; line-height: 0; border-radius: 4px;
    background: transparent;
    border: 1px solid color-mix(in srgb, #b18cff 55%, transparent);
    color: #b18cff;
  }
  .tag-toggle:hover { background: color-mix(in srgb, #b18cff 14%, transparent); border-color: #b18cff; }
  /* Local-artwork toggle, pinned top right of the title line. Its colour
     says what a click will do: green = show, orange = hide. */
  .local-toggle {
    display: inline-flex; align-items: center; justify-content: center;
    width: 26px; height: 22px;
    padding: 0;
    line-height: 0;
    border-radius: 4px;
    background: transparent;
    border: 1px solid color-mix(in srgb, var(--success) 55%, transparent);
    color: var(--success);
  }
  .local-toggle:hover { background: color-mix(in srgb, var(--success) 14%, transparent); border-color: var(--success); }
  .local-toggle.active { border-color: rgba(229,160,13,0.55); color: #e5a00d; }
  .local-toggle.active:hover { background: rgba(229,160,13,0.14); border-color: #e5a00d; }
  .year { font-size: 14px; }
  .overview {
    margin: 6px 0 10px;
    font-size: 13px;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .source-row { display: flex; align-items: center; gap: 10px; margin-top: 8px; }
  .source-row :global(.source-badge) { flex: 0 0 auto; }
  .actions { display: flex; gap: 8px; flex-wrap: wrap; flex: 1; }
  .button-area { display: flex; gap: 10px; align-items: flex-start; }
  .sources { flex: 1; min-width: 0; }
  /* At the bottom right, level with the last source. */
  .side { flex: 0 0 auto; align-self: flex-end; display: flex; flex-direction: column; gap: 8px; margin-top: 8px; }
  .side .btn { justify-content: center; }
  /* Update Plex in Plex gold; Update Silo in the TMDB badge cyan (Silo's
     own #0034FB was too saturated here). Both fills are light enough that
     dark text is the readable choice. */
  .side .plex-btn {
    background: #e5a00d; border-color: #e5a00d; color: #1f2326; font-weight: 600;
  }
  .side .plex-btn:hover { background: #cc8e0b; border-color: #cc8e0b; }
  .side .silo-btn {
    background: #01b4e4; border-color: #01b4e4; color: #06222b; font-weight: 600;
  }
  .side .silo-btn:hover { background: #019fca; border-color: #019fca; }
  /* Update Servers in the app's blue. */
  .side .servers-btn {
    background: var(--accent-fill); border-color: var(--accent-fill); color: #fff; font-weight: 600;
  }
  .side .servers-btn:hover { background: var(--accent-hover); border-color: var(--accent-hover); }

  /* Phones: poster and text side by side at the top, then the actions at
     full card width. Primary actions (Update Plex, Update Silo) come first
     as two equal buttons, or one full-width button without Silo; then the
     sources side by side (SourceTabs), and the chosen one's buttons in a
     3-column grid. */
  @media (max-width: 640px) {
    .row { padding: 12px; }
    .row-main { grid-template-columns: 64px minmax(0, 1fr); column-gap: 12px; }
    .row-main > .thumb { grid-row: 1; }
    .thumb { flex-basis: 64px; }
    .thumb img, .thumb-empty, .tmdb-id { width: 64px; }
    .thumb-empty { height: 96px; }
    .row-main > .button-area { grid-column: 1 / -1; margin-top: 12px; }
    .title, .title.copyable { font-size: 15px; }
    .overview { -webkit-line-clamp: 3; line-clamp: 3; margin-bottom: 0; }

    .button-area { flex-direction: column; align-items: stretch; gap: 12px; }
    .side {
      order: -1; margin-top: 0; align-self: stretch;
      display: grid; grid-template-columns: 1fr 1fr; gap: 8px;
    }
    .side .btn { padding: 10px 8px; }
    .side .btn:only-child { grid-column: 1 / -1; }
    .sources { display: flex; flex-direction: column; gap: 12px; }
    .actions {
      width: 100%;
      display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 6px;
    }
    .actions .btn {
      justify-content: center; padding: 8px 4px; font-size: 13px;
      white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    .lbl-full { display: none; }
    .lbl-short { display: inline; }
  }
</style>
