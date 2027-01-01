<script>
  // Full library scan: pick Plex or Silo, pick libraries, then watch the
  // server go through every title and send the artwork saved on disk.
  // The scan runs on the server; this dialog only starts, stops and shows it.
  import { api } from '../api.js';
  import { dialog } from '../stores/dialog.svelte.js';
  import { isDefaultEnter } from '../dialogKeys.js';
  import Icon from './Icon.svelte';
  import { modalFocus } from '../modalFocus.js';

  let { onClose } = $props();

  let view = $state('servers'); // servers | setup | progress | history
  let servers = $state([]);     // from scanOverview
  let server = $state(null);    // 'plex' | 'silo'
  let error = $state(null);
  let busy = $state(false);

  const names = { plex: 'Plex', silo: 'Silo' };
  // Same icons as Update Plex and Update Silo in the results.
  const icons = { plex: 'squareChevronRight', silo: 'pyramid' };
  const name = $derived(names[server] ?? '');

  // ---- 1. Server ---------------------------------------------------------
  let loaded = $state(false);
  loadServers(true);

  async function loadServers(first = false) {
    try {
      servers = await api.scanOverview();
      // Opened while one scan runs: go straight to it.
      const active = servers.filter((s) => s.job?.active);
      if (first && active.length === 1) await openServer(active[0]);
    } catch (e) { error = e.message; }
    loaded = true;
  }

  async function openServer(s) {
    server = s.server;
    status = null;
    error = null;
    if (s.job?.active) {
      view = 'progress';
    } else {
      view = 'setup';
      await Promise.all([loadLibraries(), refresh()]);
    }
  }

  function backToServers() {
    view = 'servers';
    server = null;
    error = null;
    loadServers();
  }

  function serverLine(s) {
    if (!s.configured) return 'Not configured (Settings > Connections)';
    const j = s.job;
    if (!j) return 'Not scanned yet';
    if (j.active) return j.total ? `Running: ${n(j.counts.processed)} of ${n(j.total)} titles` : 'Running';
    if (j.state === 'finished') return `Last scan finished ${when(j.finishedAt)}`;
    return `Scan ${stateWord[j.state]} at ${n(j.counts.processed)}${j.total ? ` of ${n(j.total)}` : ''} titles, can be resumed`;
  }

  // ---- 2. Setup ----------------------------------------------------------
  let libraries = $state(null);
  let picked = $state({});
  let onlyChanged = $state(true);
  let delay = $state(1); // replaced by the value in Settings
  api.getSettings().then((s) => { delay = s.scanTitlePause ?? 1; }).catch(() => {});
  const pickedIds = $derived((libraries ?? []).filter((l) => picked[l.id]).map((l) => l.id));

  async function loadLibraries() {
    libraries = null;
    const forServer = server;
    try {
      const list = await api.scanLibraries(forServer);
      if (server !== forServer) return;
      libraries = list;
      picked = Object.fromEntries(list.map((l) => [l.id, true]));
    } catch (e) {
      if (server === forServer) { error = e.message; libraries = []; }
    }
  }

  async function command(call) {
    if (busy) return;
    busy = true;
    error = null;
    try {
      status = await call();
      view = 'progress';
    } catch (e) { error = e.message; }
    busy = false;
  }

  async function start() {
    if (pickedIds.length === 0) return;
    if (resumable && job.state !== 'finished') {
      const choice = await dialog.choose({
        title: 'Start a new scan?',
        message: `The ${stateWord[job.state]} scan can then no longer be resumed. The history of what was sent is kept.`,
        options: [{ id: 'new', label: 'Start new scan', primary: true }]
      });
      if (choice !== 'new') return;
    }
    command(() => api.scanStart(server, { libraryIds: pickedIds, onlyChanged, delaySeconds: Number(delay) }));
  }
  // From the setup view the pause on screen applies; otherwise the scan keeps its own.
  const resume = () => command(() => api.scanResume(server, view === 'setup' ? { delaySeconds: Number(delay) } : {}));
  const stop = () => command(() => api.scanStop(server));

  // ---- 3. Progress -------------------------------------------------------
  let status = $state(null);
  const job = $derived(status?.job ?? null);
  const resumable = $derived(!!job?.canResume);
  const stateWord = { stopped: 'cancelled', paused: 'paused', interrupted: 'interrupted', finished: 'finished' };

  async function refresh() {
    const forServer = server;
    try {
      const s = await api.scanStatus(forServer);
      if (server === forServer) status = s;
    } catch (e) { if (server === forServer) error = e.message; }
  }

  // Poll while the progress view is open; once a second only while it runs.
  $effect(() => {
    if (view !== 'progress') return;
    let gone = false;
    let timer;
    async function tick() {
      await refresh();
      if (!gone) timer = setTimeout(tick, status?.job?.active === false ? 10000 : 1000);
    }
    tick();
    return () => { gone = true; clearTimeout(timer); };
  });

  const pct = (done, total) => (total ? Math.min(100, (100 * done) / total) : 0);
  const heading = $derived(
    !job ? '' : status.stopping ? 'Cancelling after the current image'
      : job.state === 'listing' ? 'Reading the libraries'
      : job.state === 'running' ? 'Updating artwork'
      : job.state === 'finished' ? 'Scan finished'
      : job.state === 'stopped' ? 'Scan cancelled'
      : job.state === 'paused' ? 'Scan paused'
      : 'Scan interrupted by an app restart');

  function counts(c) {
    const parts = [`${n(c.updated)} updated`];
    if (c.unchanged) parts.push(`${n(c.unchanged)} unchanged`);
    if (c.noArtwork) parts.push(`${n(c.noArtwork)} without artwork`);
    return parts.join(' · ');
  }

  // ---- 4. History --------------------------------------------------------
  let histLibrary = $state('');
  let histStatus = $state('');
  let histQuery = $state('');
  let hist = $state(null); // { total, items }
  let histFrom = 'setup';
  const libNames = $derived(Object.fromEntries((libraries ?? []).map((l) => [l.id, l.name])));

  function openHistory(filter = '') {
    histFrom = view;
    histLibrary = '';
    histStatus = filter;
    histQuery = '';
    view = 'history';
    if (!libraries) loadLibraries();
  }

  let histSeq = 0;
  async function loadHistory(offset = 0) {
    const seq = ++histSeq;
    try {
      const page = await api.scanHistory(server, { library: histLibrary, status: histStatus, q: histQuery.trim(), offset });
      if (seq !== histSeq) return;
      hist = offset ? { total: page.total, items: [...hist.items, ...page.items] } : page;
    } catch (e) { if (seq === histSeq) error = e.message; }
  }
  $effect(() => {
    if (view !== 'history') return;
    void [histLibrary, histStatus, histQuery];
    const t = setTimeout(() => loadHistory(), 200);
    return () => clearTimeout(t);
  });

  // ---- Shared ------------------------------------------------------------
  const n = (v) => Number(v).toLocaleString();
  function when(sec) {
    if (!sec) return '';
    return new Date(sec * 1000).toLocaleString([], { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
  }
  function duration(s) {
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    return h ? `${h} h ${m} min` : m ? `${m} min ${s % 60} s` : `${s} s`;
  }
  const statusText = { updated: 'Updated', unchanged: 'Unchanged', noArtwork: 'No artwork', failed: 'Failed' };
  const images = (c) => `${n(c)} image${c === 1 ? '' : 's'}`;

  function goBack() {
    if (view === 'history') view = histFrom;
    else backToServers();
  }

  function onKeydown(e) {
    if (dialog.open) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      if (view === 'history') goBack();
      else onClose?.();
    } else if (view === 'setup' && isDefaultEnter(e)) {
      e.preventDefault();
      start();
    }
  }
</script>

<svelte:window onkeydown={onKeydown} />

{#snippet bar(done, total, label)}
  <div class="bar" role="progressbar" aria-label={label} aria-valuemin="0" aria-valuemax="100"
    aria-valuenow={Math.floor(pct(done, total))}>
    <div class="fill" style:width={`${pct(done, total)}%`}></div>
  </div>
{/snippet}

{#snippet caution()}
  <div class="notice warn caution" role="note">
    <span class="caution-icon"><Icon name="alert" size={18} /></span>
    <div>
      <strong>This can take a very long time.</strong>
      A large library can take many hours, and {name || 'the server'} is kept busy throughout. The scan runs on the server,
      so you can close this window, and you can cancel it and resume later.
    </div>
  </div>
{/snippet}

<div class="backdrop" role="presentation" onclick={(e) => { if (e.target === e.currentTarget) onClose?.(); }}>
  <div class="modal" role="dialog" aria-modal="true" use:modalFocus aria-labelledby="scan-title">
    <header>
      {#if view !== 'servers'}
        <button class="icon-btn" onclick={goBack} title="Back" aria-label="Back"><Icon name="back" size={18} /></button>
      {/if}
      <div class="title" id="scan-title">
        {view === 'servers' ? 'Full library scan' : view === 'history' ? `${name} scan history` : `${name} library scan`}
      </div>
      <button class="icon-btn" onclick={() => onClose?.()} title="Close" aria-label="Close"><Icon name="close" /></button>
    </header>

    <div class="body">
      {#if error}<div class="notice bad">{error}</div>{/if}

      {#if view === 'servers'}
        <p class="muted intro">
          Goes through every title in your libraries and updates its artwork with what is saved on disk.
          Which server do you want to scan?
        </p>
        {@render caution()}
        {#if !loaded}<div class="center"><div class="spinner"></div></div>{/if}
        <div class="servers">
          {#each servers as s (s.server)}
            <button class="server {s.server}" disabled={!s.configured} onclick={() => openServer(s)}>
              <span class="server-name"><Icon name={icons[s.server]} size={20} /> {names[s.server]}</span>
              <span class="small">{s.address}</span>
              <span class="small server-line" class:live={s.job?.active}>{serverLine(s)}</span>
            </button>
          {/each}
        </div>

      {:else if view === 'setup'}
        {#if resumable}
          <div class="notice resume">
            <div>
              {#if job.state === 'finished'}
                <strong>{n(job.counts.failed)} title{job.counts.failed === 1 ? '' : 's'} failed</strong> in the last scan.
              {:else}
                <strong>The last scan was {stateWord[job.state]}</strong>
                after {n(job.counts.processed)}{job.total ? ` of ${n(job.total)}` : ''} titles, {when(job.finishedAt ?? job.startedAt)}.
              {/if}
              {#if job.message}<div class="small">{job.message}</div>{/if}
            </div>
            <button class="btn" disabled={busy} onclick={resume}>{job.state === 'finished' ? 'Try again' : 'Resume'}</button>
          </div>
        {/if}

        {@render caution()}

        <div class="label">Libraries</div>
        {#if !libraries}
          <div class="center"><div class="spinner"></div></div>
        {:else}
          <div class="libs">
            {#each libraries as l (l.id)}
              <label class="lib">
                <input type="checkbox" bind:checked={picked[l.id]} />
                <span class="grow">{l.name}</span>
                <span class="tertiary small">{l.lastScannedAt ? `Scanned ${when(l.lastScannedAt)}` : 'Not scanned yet'}</span>
              </label>
            {:else}
              {#if !error}<p class="muted">{name} has no movie or TV libraries.</p>{/if}
            {/each}
          </div>
        {/if}

        <label class="option">
          <input type="checkbox" bind:checked={onlyChanged} />
          <span>
            Skip artwork already sent
            <span class="muted small block">Images a previous scan sent are left out unless the file on disk has changed. Untick to send everything again.</span>
          </span>
        </label>

        <label class="option">
          <span class="grow">
            Pause between titles
            <span class="muted small block">Titles are sent one at a time. A longer pause is easier on {name}. The default is in Settings &gt; General.</span>
          </span>
          <select class="input delay" bind:value={delay}>
            {#each [...new Set([0.5, 1, 2, 5, 10, 30, delay])].sort((a, b) => a - b) as d}
              <option value={d}>{d} second{d === 1 ? '' : 's'}</option>
            {/each}
          </select>
        </label>

        <p class="muted small">
          {#if server === 'plex'}
            Replacing a movie or show poster removes its “Overlay” label, so Kometa adds its overlay again on its next run.
          {:else}
            Silo has no slot for square art, and it locks the artwork it receives against metadata refreshes.
          {/if}
        </p>

        <div class="actions">
          <button class="btn btn-ghost left" onclick={() => openHistory()}>History</button>
          <button class="btn" onclick={() => onClose?.()}>Close</button>
          <button class="btn btn-primary" disabled={busy || pickedIds.length === 0} onclick={start}>
            {resumable ? 'Start new scan' : 'Start scan'}
          </button>
        </div>

      {:else if view === 'progress'}
        {#if !job}
          <div class="center"><div class="spinner"></div></div>
        {:else}
          <div class="overall">
            <div class="row">
              <span class="heading">{heading}</span>
              {#if job.total}<span class="big">{Math.floor(pct(job.counts.processed, job.total))}%</span>{/if}
            </div>
            {@render bar(job.counts.processed, job.total, 'All libraries')}
            <div class="row small muted">
              <span>{job.total ? `${n(job.counts.processed)} of ${n(job.total)} titles` : 'Counting titles'} · {images(job.counts.images)} sent</span>
              <span>{duration(job.activeSeconds)}</span>
            </div>
          </div>

          {#if job.message}<div class="notice bad">{job.message}</div>{/if}
          {#each job.warnings as w}<div class="notice warn">{w}</div>{/each}

          {#if job.active}
            <div class="now" aria-live="off">
              {#if status.current}
                <div class="row">
                  <span class="now-title">{status.current.title}</span>
                  {#if status.current.total}
                    <span class="small muted">image {Math.min(status.current.done + 1, status.current.total)} of {status.current.total}</span>
                  {/if}
                </div>
                {@render bar(status.current.done, status.current.total, 'Current title')}
                <div class="small muted">{status.activity ?? status.current.step}</div>
              {:else}
                <div class="small muted">{status.activity ?? 'Looking for the next title with artwork to send'}</div>
              {/if}
            </div>
          {/if}

          <div class="label">Libraries</div>
          <div class="libs">
            {#each job.libraries as l (l.id)}
              {@const done = l.total !== undefined && l.total !== null && job.total !== undefined && job.total !== null && l.counts.processed >= l.total}
              <div class="lib-progress" class:here={status.current?.libraryId === l.id}>
                <div class="row">
                  <span class="lib-name">{l.name}{#if done}<span class="ok"><Icon name="check" size={14} /></span>{/if}</span>
                  <span class="small muted">{n(l.counts.processed)}{l.total != null ? ` of ${n(l.total)}` : ''}</span>
                </div>
                {@render bar(done && l.total === 0 ? 1 : l.counts.processed, l.total || 1, l.name)}
                <div class="small tertiary">
                  {counts(l.counts)}{#if l.counts.failed}{' · '}<span class="bad-text">{n(l.counts.failed)} failed</span>{/if}
                </div>
              </div>
            {/each}
          </div>

          {#if status.recent.length}
            <div class="label">Latest titles</div>
            <ul class="recent">
              {#each status.recent as r}
                <li>
                  <span class="mark {r.status}"><Icon name={r.status === 'failed' ? 'close' : 'check'} size={13} /></span>
                  <span class="grow">
                    <span>{r.title}</span>
                    {#if r.note}<span class="small tertiary block">{r.note}</span>{/if}
                  </span>
                  <span class="small tertiary side">{r.status === 'unchanged' ? 'Unchanged' : images(r.images)}</span>
                </li>
              {/each}
            </ul>
          {/if}

          <div class="actions">
            {#if job.active}
              <span class="small muted left">You can close this window. The scan keeps running.</span>
              <button class="btn" onclick={() => onClose?.()}>Close</button>
              <button class="btn btn-danger" disabled={busy || status.stopping} onclick={stop}>Cancel scan</button>
            {:else}
              <button class="btn btn-ghost left" onclick={() => openHistory(job.counts.failed ? 'failed' : '')}>
                {job.counts.failed ? 'Show failed titles' : 'History'}
              </button>
              <button class="btn" onclick={() => onClose?.()}>Close</button>
              {#if resumable}
                <button class="btn btn-primary" disabled={busy} onclick={resume}>
                  {job.state === 'finished' ? 'Try failed titles again' : 'Resume scan'}
                </button>
              {/if}
            {/if}
          </div>
        {/if}

      {:else if view === 'history'}
        {#if status?.runs?.length}
          <details class="runs">
            <summary>Past scans ({status.runs.length})</summary>
            {#each status.runs as r (r.id)}
              <div class="run">
                <div>{when(r.startedAt)} <span class="muted">{stateWord[r.state]}</span></div>
                <div class="small tertiary">{r.libraries.join(', ')}</div>
                <div class="small tertiary">{counts(r.counts)}{r.counts.failed ? ` · ${n(r.counts.failed)} failed` : ''} · {images(r.counts.images)} sent</div>
              </div>
            {/each}
          </details>
        {/if}
        <div class="filters">
          <input class="input" placeholder="Find a title" bind:value={histQuery} aria-label="Find a title" />
          <select class="input" bind:value={histLibrary} aria-label="Library">
            <option value="">All libraries</option>
            {#each libraries ?? [] as l (l.id)}<option value={l.id}>{l.name}</option>{/each}
          </select>
          <select class="input" bind:value={histStatus} aria-label="Result">
            <option value="">All results</option>
            {#each Object.entries(statusText) as [id, label]}<option value={id}>{label}</option>{/each}
          </select>
        </div>
        {#if !hist}
          <div class="center"><div class="spinner"></div></div>
        {:else}
          <div class="small muted">{n(hist.total)} title{hist.total === 1 ? '' : 's'}</div>
          <ul class="recent">
            {#each hist.items as h}
              <li>
                <span class="grow">
                  <span>{h.title}</span>
                  <span class="small tertiary block">{libNames[h.library] ? `${libNames[h.library]} · ` : ''}{when(h.at)}</span>
                  {#if h.note}<span class="small tertiary block">{h.note}</span>{/if}
                </span>
                <span class="small side {h.status}">{h.status === 'updated' ? images(h.images) : statusText[h.status]}</span>
              </li>
            {/each}
          </ul>
          {#if hist.items.length < hist.total}
            <div class="center more"><button class="btn" onclick={() => loadHistory(hist.items.length)}>Show more</button></div>
          {/if}
        {/if}
      {/if}
    </div>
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
  header { display: flex; align-items: center; gap: 8px; padding: 14px 18px; border-bottom: 1px solid var(--border-subtle); }
  .title { font-weight: 600; font-size: 16px; flex: 1; }
  .icon-btn { background: transparent; border: none; color: var(--text-secondary); display: inline-flex; padding: 4px; border-radius: 4px; }
  .icon-btn:hover { color: var(--text); }
  .body > .recent:last-child { padding-bottom: 14px; }
  .body { padding: 18px 18px 0; overflow-y: auto; min-height: 0; }
  .small { font-size: 12px; }
  .block { display: block; }
  .grow { flex: 1; min-width: 0; overflow-wrap: anywhere; }
  .intro { margin: 0 0 14px; }
  .center { display: flex; justify-content: center; padding: 24px; }
  .more { padding: 12px 0; }
  .row { display: flex; justify-content: space-between; align-items: baseline; gap: 12px; }
  .label { font-weight: 600; font-size: 13px; margin: 16px 0 6px; }
  .body > .label:first-child { margin-top: 0; }

  .servers { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; padding-bottom: 18px; }
  .server {
    display: flex; flex-direction: column; gap: 4px; text-align: left; padding: 14px;
    border: 1px solid; border-radius: 10px; overflow-wrap: anywhere;
  }
  /* The colours of Update Plex and Update Silo in Results.svelte. */
  .server.plex { background: #e5a00d; border-color: #e5a00d; color: #1f2326; }
  .server.silo { background: #01b4e4; border-color: #01b4e4; color: #06222b; }
  .server.plex:hover:not(:disabled) { background: #cc8e0b; border-color: #cc8e0b; }
  .server.silo:hover:not(:disabled) { background: #019fca; border-color: #019fca; }
  .server:focus-visible { outline: 2px solid var(--text); outline-offset: 2px; }
  .server:disabled { opacity: 0.55; cursor: not-allowed; }
  .server-name { display: inline-flex; align-items: center; gap: 8px; font-size: 17px; font-weight: 600; }
  .server-line { margin-top: 6px; }
  .server-line.live { font-weight: 700; }

  .notice { padding: 9px 12px; border-radius: 6px; margin-bottom: 12px; font-size: 13px; border: 1px solid var(--border); }
  .notice.bad { background: rgba(224,82,82,0.12); border-color: var(--danger); color: #f3b4b4; }
  .notice.warn { background: rgba(243,156,18,0.12); border-color: var(--warning); color: #f5cf8f; }
  .caution { display: flex; gap: 10px; line-height: 1.45; }
  .caution strong { display: block; }
  .caution-icon { flex-shrink: 0; display: inline-flex; }
  .notice.resume { display: flex; align-items: center; justify-content: space-between; gap: 12px; border-color: var(--accent); background: rgba(59,130,246,0.1); }
  .notice.resume .btn { flex-shrink: 0; }

  .libs { display: flex; flex-direction: column; gap: 6px; }
  .lib, .lib-progress { padding: 9px 12px; background: var(--bg-input); border: 1px solid transparent; border-radius: 6px; }
  .lib { display: flex; align-items: center; gap: 10px; cursor: pointer; }
  .lib-progress { display: flex; flex-direction: column; gap: 5px; }
  .lib-progress.here { border-color: var(--accent); }
  .lib-name { font-weight: 500; display: inline-flex; align-items: center; gap: 6px; }
  .ok { color: var(--success); display: inline-flex; }
  .option { display: flex; align-items: flex-start; gap: 10px; margin: 14px 0; cursor: pointer; }
  .option input { margin-top: 4px; }
  .delay { width: 130px; flex-shrink: 0; }

  .bar { height: 6px; border-radius: 3px; background: var(--border-subtle); overflow: hidden; }
  .now .bar, .overall .bar { background: var(--bg); }
  .fill { height: 100%; background: var(--accent); border-radius: 3px; transition: width 0.4s ease-out; }
  .overall { display: flex; flex-direction: column; gap: 6px; margin-bottom: 14px; }
  .overall .bar { height: 10px; border-radius: 5px; }
  .heading { font-weight: 600; }
  .big { font-size: 20px; font-weight: 600; font-variant-numeric: tabular-nums; }
  .now { min-height: 74px; display: flex; flex-direction: column; justify-content: center; gap: 6px; padding: 10px 12px; border: 1px solid var(--border); border-radius: 8px; }
  .now-title { font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .now .row > .small { flex-shrink: 0; }

  .recent { list-style: none; margin: 0; padding: 0 0 4px; }
  .recent li { display: flex; align-items: flex-start; gap: 8px; padding: 7px 2px; border-bottom: 1px solid var(--border-subtle); }
  .recent li:last-child { border-bottom: none; }
  .side { flex-shrink: 0; padding-top: 2px; }
  .mark { display: inline-flex; padding-top: 4px; color: var(--text-tertiary); }
  .mark.updated, .side.updated { color: var(--success); }
  .mark.failed, .side.failed, .bad-text { color: var(--danger-text); }
  .side.unchanged, .side.noArtwork { color: var(--text-tertiary); }

  .filters { display: flex; gap: 8px; margin: 0 0 10px; }
  .filters .input:first-child { flex: 1.4; }
  .filters .input { flex: 1; min-width: 0; }
  .runs { margin-bottom: 14px; }
  .runs summary { cursor: pointer; font-weight: 600; font-size: 13px; }
  .run { padding: 8px 0 8px 14px; border-bottom: 1px solid var(--border-subtle); font-size: 13px; }

  /* Always in reach, however long the list above is. */
  .actions {
    position: sticky; bottom: 0; display: flex; align-items: center; justify-content: flex-end; gap: 8px;
    margin: 14px -18px 0; padding: 12px 18px; background: var(--bg-elevated); border-top: 1px solid var(--border-subtle);
  }
  .actions .left { margin-right: auto; }

  @media (max-width: 640px) {
    .backdrop { padding: max(10px, env(safe-area-inset-top)) 10px max(10px, env(safe-area-inset-bottom)); }
    .modal { max-height: 100%; }
    .servers { grid-template-columns: 1fr; }
    .filters { flex-wrap: wrap; }
    .filters .input:first-child { flex-basis: 100%; }
    .filters .input { font-size: 16px; }
    .actions { flex-wrap: wrap; }
    span.left { flex-basis: 100%; }
  }
</style>
