<script>
  import { api } from '../api.js';
  import { toasts } from '../stores/toast.svelte.js';
  import Icon from './Icon.svelte';
  import StatusMark from './StatusMark.svelte';
  import { modalFocus } from '../modalFocus.js';
  import ImageViewer from './ImageViewer.svelte';
  import FolderPath from './FolderPath.svelte';
  import { dialog } from '../stores/dialog.svelte.js';
  import { isDefaultEnter } from '../dialogKeys.js';
  import { newSaves, samePath } from '../stores/newSaves.svelte.js';
  import { onMount } from 'svelte';

  // target 'plex' (default), 'silo' or 'both' (Update Servers). Silo has
  // one catalog (no 4K library) and no Overlay label, so
  // those controls are Plex-only; the scan → select → upload flow is shared.
  // 'both' scans and uploads to Plex and Silo side by side: Silo's tasks are
  // tagged server: 'silo' and listed in their own group.
  let { item: openedFor, mediaType: openedType, target = 'plex', onClose } = $props();
  // Kept from when the dialog opened: an upload finishes, and reports, after
  // the dialog is closed, when the props have been cleared.
  const item = openedFor;
  const mediaType = openedType;
  const isSilo = target === 'silo';
  const isBoth = target === 'both';
  const targetName = isBoth ? 'Plex and Silo' : isSilo ? 'Silo' : 'Plex';
  const title = isBoth ? 'Update Servers' : `Update ${targetName}`;

  // When artwork was just saved for this title and not sent yet, the scan
  // starts by itself and the list holds only that, all selected; "Show all"
  // adds the title's other artwork, unselected. With nothing new, everything
  // is listed and selected.
  const serverIds = isBoth ? ['plex', 'silo'] : [target];
  const NAMES = { plex: 'Plex', silo: 'Silo' };
  const onlyNew = newSaves.list(mediaType, item.id, serverIds).length > 0;

  let phase = $state(onlyNew ? 'scanning' : 'configure'); // configure | scanning | select | uploading | done
  let uhd = $state(false);
  let collectionKind = $state('movie'); // only used when mediaType === collection
  let tasks = $state([]);
  let selected = $state({}); // taskId -> bool
  let assetFolder = $state('');
  let warnings = $state([]);
  let siloTitle = $state(''); // Silo's name for the matched item
  let plexMatches = $state([]); // matched Plex items, e.g. "Catching Dust (2023)"

  // "Search Plex as" / "Search Silo as": a title / year used only to find the
  // title on that server, for when its metadata disagrees with TMDB (e.g.
  // 2023 vs 2024). Each server has its own, as they can disagree differently.
  // The asset folder is still found from the TMDB title and year. Offered
  // after a not-found scan, or on request. Not kept beyond this dialog.
  const tmdbYear = $derived(String(item.year ?? ''));
  const canOverride = $derived(mediaType !== 'collection');
  // missing: not found by the latest scan; missed: not found by TMDB id at
  // some point since the dialog opened.
  let overrides = $state({
    plex: { show: false, title: '', year: '', missing: false, missed: false },
    silo: { show: false, title: '', year: '', missing: false, missed: false }
  });

  function openOverride(server) {
    const o = overrides[server];
    if (!o.show) { o.title = item.title; o.year = tmdbYear; }
    o.show = true;
  }
  function resetOverride(server) {
    overrides[server].title = item.title;
    overrides[server].year = tmdbYear;
  }
  const changed = (o) => o.show && (o.title.trim() !== item.title || o.year.trim() !== tmdbYear);
  // Silo is searched by TMDB id first, so once that has failed the TMDB title
  // and year are worth searching for as they are.
  const overrideFor = (server) => {
    const o = overrides[server];
    return serverIds.includes(server) && (changed(o) || (server === 'silo' && o.show && o.missed));
  };
  const overrideFields = (server) => (overrideFor(server)
    ? { searchTitle: overrides[server].title.trim(), searchYear: overrides[server].year.trim() } : {});
  const yearInvalid = (o) => o.show && o.year.trim() !== '' && !/^\d{4}$/.test(o.year.trim());
  const titleInvalid = (o) => o.show && o.title.trim() === '';
  const overrideInvalid = $derived(serverIds.some((s) => yearInvalid(overrides[s]) || titleInvalid(overrides[s])));
  const overriding = $derived(serverIds.filter(overrideFor));
  const missedOn = $derived(canOverride ? serverIds.filter((s) => overrides[s].missing) : []);

  // A scan's answer for one server: a title it could not find opens the
  // fields to search it with other values.
  function noteMiss(server, err) {
    const missing = err?.status === 422 && new RegExp(`^Not found in ${NAMES[server]}`).test(err.message ?? '');
    overrides[server].missing = missing;
    if (missing) overrides[server].missed = true;
    if (missing && canOverride) openOverride(server);
  }

  // "Also update the 4K library" starts from the "Always update 4K library"
  // setting; the user can still untick it for this update.
  // A late settings response never overrides a box the user already changed.
  let uhdTouched = false;
  // "Show artwork previews before updating media servers": a thumbnail beside
  // each image in the list; tap it to view the image full screen. Task paths
  // are absolute, the image routes take paths relative to the asset folder.
  let previews = $state(false);
  let assetRoot = $state('');
  let scannedAt = $state(0); // cache-buster: a file may have been replaced
  let viewing = $state(null); // { items, index }
  let always4K = false;
  const settingsLoaded = api.getSettings()
    .then(async (s) => {
      always4K = !!s.alwaysUpdate4K;
      if (!isSilo && !uhdTouched) uhd = !!s.alwaysUpdate4K;
      if (s.plexShowAssetPreview === false) return;
      assetRoot = (await api.getConnection()).assetPath.replace(/\/+$/, '') + '/';
      previews = true;
    })
    .catch(() => {});

  function shapeOf(t) {
    if (/poster/i.test(t.type)) return 'poster';
    if (t.type === 'Logo') return 'logo';
    return t.type === 'Square Art' ? 'square' : 'wide';
  }
  function fileOf(t) {
    if (!t.filePath.startsWith(assetRoot)) return null;
    return { path: t.filePath.slice(assetRoot.length), name: t.filePath.split('/').pop(), size: 0, modified: scannedAt };
  }
  // The viewer moves through the images of the section it was opened from.
  function openPreview(sectionTasks, t) {
    const list = sectionTasks.filter(fileOf);
    viewing = {
      index: list.indexOf(t),
      items: list.map((x) => ({ file: fileOf(x), shape: shapeOf(x), caption: shortName(x) }))
    };
  }

  let results = $state([]);
  let error = $state(null);

  const isCollection = $derived(mediaType === 'collection');

  // ---- Artwork just saved ------------------------------------------------
  const serverOf = (t) => (isSilo || t.server === 'silo' ? 'silo' : 'plex');
  let fresh = $state([]);      // newSaves entries when the scan ran
  let showAll = $state(false);
  let unsent = $state([]);     // "Plex: S02E07.jpg ..." for saves with no place there
  const freshFor = (t) => fresh.find((e) => e.waiting[serverOf(t)] && samePath(e.path, t.filePath));
  const listed = $derived(onlyNew && !showAll ? tasks.filter(freshFor) : tasks);
  const hiddenCount = $derived(tasks.length - listed.length);

  onMount(() => {
    if (onlyNew) {
      // The "Saved ..." notices would cover the Upload button.
      for (const t of [...toasts.items]) if (t.kind === 'success') toasts.dismiss(t.id);
      scanNew();
    }
  });

  // The 4K library is looked at whenever there is one, so that it can be
  // chosen in the list; it starts selected only with "Always update 4K".
  async function scanNew() {
    await settingsLoaded;
    let has4K = false;
    if (!isSilo) {
      try {
        const libs = await api.getLibraries();
        has4K = !!(mediaType === 'tv' ? libs.shows4K : libs.movies4K)?.sectionId;
      } catch { /* standard library only */ }
    }
    await runScan(has4K);
  }

  function selectNew(checked4K) {
    const inPlex = tasks.filter((t) => serverOf(t) === 'plex' && freshFor(t));
    const only4K = inPlex.length > 0 && inPlex.every((t) => t.isUHD);
    return Object.fromEntries(tasks.map((t) => [t.taskId, !!freshFor(t) && (!t.isUHD || checked4K || only4K)]));
  }

  // Saves a server has no place for (an episode it lacks, a numbered copy).
  // Said once, then no longer counted as waiting.
  function reportUnsent(scanned) {
    unsent = [];
    for (const server of scanned) {
      const none = fresh.filter((e) => e.waiting[server]
        && !tasks.some((t) => serverOf(t) === server && samePath(e.path, t.filePath)));
      if (!none.length) continue;
      const names = none.map((e) => e.path.split('/').pop());
      const more = names.length > 6 ? ` and ${names.length - 6} more` : '';
      unsent.push(`${NAMES[server]} has no match for ${names.slice(0, 6).join(', ')}${more}.`);
      newSaves.settle(mediaType, item.id, server, none);
    }
  }

  // A file is done with on a server once it arrived and no copy of it failed.
  // Also after an ordinary update, so a gallery does not offer it again.
  function settleSent() {
    const ok = new Map(results.map((r) => [r.taskId, r.success]));
    for (const server of serverIds) {
      const sent = tasks.filter((t) => serverOf(t) === server && ok.has(t.taskId));
      const done = newSaves.list(mediaType, item.id, [server]).filter((e) => {
        const seen = fresh.find((f) => f.slotKey === e.slotKey);
        if (!seen || seen.seq !== e.seq) return false; // saved after the scan
        const mine = sent.filter((t) => samePath(e.path, t.filePath));
        return mine.length > 0 && mine.every((t) => ok.get(t.taskId));
      });
      newSaves.settle(mediaType, item.id, server, done);
    }
  }

  // with4K: look in the 4K library too (default: the checkbox).
  async function runScan(with4K = uhd) {
    phase = 'scanning';
    error = null;
    fresh = newSaves.list(mediaType, item.id, serverIds);
    showAll = false;
    try {
      const siloScan = () => api.siloScan({
        tmdbId: item.id, title: item.title, year: item.year || '', mediaType,
        collectionKind: isCollection ? collectionKind : null,
        ...overrideFields('silo')
      });
      const res = isBoth
        ? await scanBoth(siloScan, with4K)
        : isSilo
        ? await siloScan()
        : await plexScanRequest(with4K);
      if (!isBoth) noteMiss(target, null);
      scannedAt = Date.now();
      tasks = res.tasks;
      assetFolder = res.assetFolder;
      // Notes about artwork that is not listed would only distract, and
      // reportUnsent names new artwork that has no place on a server.
      warnings = onlyNew ? (res.failures ?? []) : (res.warnings ?? []);
      siloTitle = res.siloTitle ?? '';
      plexMatches = res.plexMatches ?? [];
      openSections = new Set(['hd|art', '4k|art', 'silo|art']);
      if (onlyNew) {
        selected = selectNew(uhdTouched ? uhd : always4K);
        reportUnsent(res.scanned ?? serverIds);
        // Open the seasons too, unless that makes a very long list.
        if (listed.length <= 40) openSections = new Set(buildGroups(listed).flatMap((g) => g.sections.map((x) => x.key)));
      } else {
        // Everything starts selected; sections and items can be cleared after.
        selected = Object.fromEntries(tasks.map((t) => [t.taskId, true]));
      }
      if (tasks.length === 0) {
        // With Update Servers, say what went wrong on the other server.
        if (res.failures?.length) error = res.failures.join(' ');
        toasts.info('No uploadable assets found in that folder.');
        phase = 'configure';
      } else {
        phase = 'select';
      }
    } catch (e) {
      error = e.message;
      phase = 'configure';
      // Title / year mismatch: offer to search with other values. (scanBoth
      // has already done so for each server.)
      if (!isBoth) noteMiss(target, e);
    }
  }


  // Update Servers: both scans at once. One server failing still leaves the
  // other's artwork to send; its error is shown as a warning.
  async function scanBoth(siloScan, with4K) {
    const [p, s] = await Promise.allSettled([plexScanRequest(with4K), siloScan()]);
    noteMiss('plex', p.reason);
    noteMiss('silo', s.reason);
    if (p.status === 'rejected' && s.status === 'rejected') {
      throw new Error(`Plex: ${p.reason.message} Silo: ${s.reason.message}`);
    }
    const plex = p.status === 'fulfilled' ? p.value : null;
    const silo = s.status === 'fulfilled' ? s.value : null;
    const warn = [];
    if (!plex) warn.push(`Plex: ${p.reason.message}`);
    if (!silo) warn.push(`Silo: ${s.reason.message}`);
    return {
      tasks: [...(plex?.tasks ?? []), ...(silo?.tasks ?? []).map((t) => ({ ...t, server: 'silo' }))],
      assetFolder: plex?.assetFolder ?? silo?.assetFolder ?? '',
      warnings: [...warn, ...(plex?.warnings ?? []), ...(silo?.warnings ?? []).map((w) => `Silo: ${w}`)],
      failures: warn,
      scanned: [...(plex ? ['plex'] : []), ...(silo ? ['silo'] : [])],
      siloTitle: silo?.siloTitle ?? '',
      plexMatches: plex?.plexMatches ?? []
    };
  }

  function plexScanRequest(with4K) {
    return api.plexScan({
      tmdbId: item.id,
      title: item.title,
      year: item.year,
      mediaType,
      collectionKind: isCollection ? collectionKind : null,
      uhd: with4K,
      ...overrideFields('plex')
    });
  }

  // Enter presses the default button for the current step, Escape the
  // secondary one: Cancel, Back (asset list) or Done. While scanning or
  // uploading Escape still closes, as before; Enter does nothing.
  function onWindowKeydown(e) {
    if (dialog.open || viewing) return; // a prompt or the image viewer owns the keyboard
    if (e.key === 'Escape') {
      e.preventDefault();
      if (phase === 'select') phase = 'configure';
      else onClose?.();
      return;
    }
    if (!isDefaultEnter(e)) return;
    if (phase === 'configure') {
      e.preventDefault();
      if (!overrideInvalid) runScan();
    } else if (phase === 'select') {
      e.preventDefault();
      if (selectedCount > 0) runUpload();
    } else if (phase === 'done') {
      e.preventDefault();
      onClose?.();
    }
  }

  function toggle(taskId) {
    selected = { ...selected, [taskId]: !selected[taskId] };
  }

  // Select / clear every task in one group ('hd' or '4k').
  function toggleGroup(key, value) {
    const next = { ...selected };
    for (const t of listed) if (groupOf(t) === key) next[t.taskId] = value;
    selected = next;
  }

  // Select or clear every task in every group at once.
  function selectAll(value) {
    selected = { ...selected, ...Object.fromEntries(listed.map((t) => [t.taskId, value])) };
  }

  function groupOf(t) {
    if (t.server === 'silo') return 'silo';
    return t.isUHD ? '4k' : 'hd';
  }

  // Season number of an episode title card ("S06E03"), else null. Read from
  // the display name, falling back to the file name (S06E03.jpg).
  function seasonOf(t) {
    if (t.type !== 'Episode Title Card') return null;
    const m = /S(\d+)E\d+/i.exec(t.displayName) ?? /S(\d+)E\d+/i.exec(t.filePath.split('/').pop() ?? '');
    return m ? Number(m[1]) : -1; // -1: a title card whose season can't be read
  }

  function count(list) {
    return list.filter((t) => selected[t.taskId]).length;
  }

  // HD and 4K tasks in separate lists, so 4K items are not buried below a
  // long run of HD title cards. Empty groups are not shown. Inside each
  // library: one Artwork section (poster, backdrop, logo, square art and
  // season posters), then one section per season of title cards. Used for
  // both the asset list and the upload results.
  function buildGroups(all) {
    return [
      { key: 'hd', label: isSilo ? 'Silo' : isBoth ? 'Plex HD library' : 'HD library' },
      { key: '4k', label: isBoth ? 'Plex 4K library' : '4K library' },
      { key: 'silo', label: 'Silo' }
    ]
      .map((g) => {
        const list = all.filter((t) => groupOf(t) === g.key);
        const art = list.filter((t) => seasonOf(t) === null);
        const bySeason = new Map();
        for (const t of list) {
          const sn = seasonOf(t);
          if (sn === null) continue;
          if (!bySeason.has(sn)) bySeason.set(sn, []);
          bySeason.get(sn).push(t);
        }
        const sections = [];
        if (art.length) {
          sections.push({ key: `${g.key}|art`, label: mediaType === 'collection' ? 'Collection artwork' : 'Artwork', tasks: art });
        }
        for (const [sn, ts] of [...bySeason.entries()].sort((a, b) => a[0] - b[0])) {
          sections.push({
            key: `${g.key}|s${sn}`, season: sn,
            label: sn === -1 ? 'Other title cards' : sn === 0 ? 'Specials' : `Season ${sn}`,
            tasks: ts
          });
        }
        return { ...g, tasks: list, sections };
      })
      .filter((g) => g.tasks.length > 0);
  }

  const groups = $derived(
    buildGroups(listed).map((g) => ({
      ...g,
      chosen: count(g.tasks),
      sections: g.sections.map((x) => ({ ...x, chosen: count(x.tasks) }))
    }))
  );

  // Upload results, grouped like the asset list. Each entry is the task
  // with its result merged in (success, error, displayName from the server).
  const resultGroups = $derived.by(() => {
    const byId = new Map(results.map((r) => [r.taskId, r]));
    const done = tasks.filter((t) => byId.has(t.taskId)).map((t) => ({ ...t, ...byId.get(t.taskId) }));
    const fails = (list) => list.filter((t) => !t.success).length;
    return buildGroups(done).map((g) => ({
      ...g,
      failed: fails(g.tasks),
      sections: g.sections.map((x) => ({ ...x, failed: fails(x.tasks) }))
    }));
  });
  const resultOk = $derived(results.filter((r) => r.success).length);
  const resultFailed = $derived(results.length - resultOk);

  // Sections that are expanded. Artwork starts open; seasons start closed
  // and are selected from their header checkbox without opening them.
  let openSections = $state(new Set());

  function toggleOpen(key) {
    const next = new Set(openSections);
    if (next.has(key)) next.delete(key); else next.add(key);
    openSections = next;
  }

  // Header checkbox: select the whole section, or clear it if it is all
  // selected already.
  function toggleSection(section) {
    const value = section.chosen < section.tasks.length;
    const next = { ...selected };
    for (const t of section.tasks) next[t.taskId] = value;
    selected = next;
  }

  // Sets the native indeterminate state, which has no HTML attribute.
  function indeterminate(node, value) {
    node.indeterminate = value;
    return { update(v) { node.indeterminate = v; } };
  }

  // ---- Resizable dialog -------------------------------------------------
  // In the asset list and results steps the dialog is wider, its height
  // fits the content (up to nearly the full window, then the list scrolls),
  // and it can be resized from its bottom-right corner. A hand-set width is
  // remembered (per browser); height is not, so each step fits its content
  // again. The shorter first step is not resizable.
  const SIZE_KEY = 'plexUpdateModalWidth';
  // How an image's upload state is shown.
  const UPLOAD_MARK = { waiting: 'queued', uploading: 'saving', done: 'saved', failed: 'failed' };
  const UPLOAD_LABEL = { waiting: 'Waiting', uploading: 'Uploading', done: 'Uploaded', failed: 'Failed' };

  let modalEl = $state(null);
  const tall = $derived(phase === 'select' || phase === 'uploading' || phase === 'done');

  $effect(() => {
    if (!modalEl) return;
    // Each step starts at its natural height; a hand-dragged height from
    // the previous step would otherwise stick.
    modalEl.style.height = '';
    if (tall) {
      let w = null;
      try { w = localStorage.getItem(SIZE_KEY); } catch {}
      modalEl.style.width = w ?? '';
    } else {
      modalEl.style.width = '';
    }
  });

  $effect(() => {
    if (!modalEl || !tall || typeof ResizeObserver === 'undefined') return;
    // The browser writes width inline only once the user drags the resize
    // handle (or a saved width was applied), so only that is stored.
    const ro = new ResizeObserver(() => {
      const w = modalEl.style.width;
      if (w) { try { localStorage.setItem(SIZE_KEY, w); } catch {} }
    });
    ro.observe(modalEl);
    return () => ro.disconnect();
  });

  // The (4K) suffix is redundant inside the 4K list.
  function shortName(t) {
    return t.isUHD ? t.displayName.replace(/ \(4K\)$/, '') : t.displayName;
  }

  const selectedCount = $derived(Object.values(selected).filter(Boolean).length);

  // ---- Uploading -----------------------------------------------------------
  // The server reports each image as it starts and finishes. progress holds
  // { state: 'waiting' | 'uploading' | 'done' | 'failed', error } by taskId.
  let uploading = $state([]);              // the tasks being sent
  let progress = $state({});
  let preparing = $state(false);           // Plex: removing the Overlay label
  let toggledWhileUploading = $state({});  // sections opened or closed by hand
  const stateOf = (t) => progress[t.taskId]?.state ?? 'waiting';

  function onUploadEvent(e) {
    if (e.event === 'preparing') preparing = true;
    else if (e.event === 'start') {
      // Only Plex prepares, and it does so before its first image.
      if (serverOf(uploading.find((t) => t.taskId === e.taskId) ?? {}) === 'plex') preparing = false;
      progress[e.taskId] = { state: 'uploading' };
    } else if (e.event === 'result') {
      progress[e.result.taskId] = { state: e.result.success ? 'done' : 'failed', error: e.result.error };
    }
  }

  function tally(list) {
    const n = { total: list.length, done: 0, failed: 0, current: null };
    for (const t of list) {
      const st = stateOf(t);
      if (st === 'done') n.done++;
      else if (st === 'failed') n.failed++;
      else if (st === 'uploading') n.current = t;
    }
    return { ...n, finished: n.done + n.failed };
  }

  const uploadTally = $derived(tally(uploading));
  // One line per server: both run at the same time in Update Servers.
  const serverTallies = $derived(
    serverIds.map((id) => ({ id, name: NAMES[id], ...tally(uploading.filter((t) => serverOf(t) === id)) }))
      .filter((s) => s.total > 0)
  );
  // A short list is shown in full. In a long one the section being sent is
  // open, as is any with a failure, so the current image stays in view.
  const uploadGroups = $derived(
    buildGroups(uploading).map((g) => ({
      ...g,
      sections: g.sections.map((x) => {
        const n = tally(x.tasks);
        const open = toggledWhileUploading[x.key] ?? (uploading.length <= 25 || !!n.current || n.failed > 0);
        return { ...x, ...n, open };
      })
    }))
  );

  function currentLabel(s) {
    if (s.id === 'plex' && preparing) return 'Removing the Overlay label…';
    if (s.current) return `${shortName(s.current)}${s.current.isUHD ? ' (4K)' : ''}`;
    return s.finished === s.total ? 'Finished' : 'Starting…';
  }

  // Images the server did not confirm because the connection was cut.
  function unconfirmed(list, res) {
    if (!res.interrupted) return res;
    const known = new Set(res.results.map((r) => r.taskId));
    const lost = list.filter((t) => !known.has(t.taskId)).map((t) => ({
      taskId: t.taskId, displayName: t.displayName, success: false,
      error: 'The connection was lost before this was confirmed. It may still have been sent.'
    }));
    return { ...res, results: [...res.results, ...lost], failed: res.failed + lost.length };
  }

  async function runUpload() {
    const chosen = tasks.filter((t) => selected[t.taskId]);
    if (chosen.length === 0) return;
    uploading = chosen;
    progress = {};
    preparing = false;
    toggledWhileUploading = {};
    phase = 'uploading';
    error = null;
    try {
      const res = isBoth ? await uploadBoth(chosen)
        : unconfirmed(chosen, await (isSilo ? api.siloUpload : api.plexUpload)(chosen, onUploadEvent));
      results = res.results;
      settleSent();
      // Results: Artwork open, seasons collapsed, except any with failures.
      const open = new Set();
      for (const g of resultGroups) {
        for (const x of g.sections) if (x.season === undefined || x.failed > 0) open.add(x.key);
      }
      openSections = open;
      phase = 'done';
      if (isBoth) {
        const parts = res.perServer.map((s) => `${s.name}: ${s.completed} uploaded${s.failed ? `, ${s.failed} failed` : ''}`);
        const msg = parts.join(' · ') + (res.overlayRemoved ? ' · Overlay label removed' : '');
        if (res.failed === 0) toasts.success(msg); else toasts.error(msg);
      } else if (res.failed === 0) {
        toasts.success(`Uploaded ${res.completed} asset${res.completed === 1 ? '' : 's'} to ${targetName}${res.overlayRemoved ? ', Overlay label removed' : ''}.`);
      } else {
        toasts.error(`${res.completed} uploaded, ${res.failed} failed.`);
      }
    } catch (e) {
      error = e.message;
      phase = 'select';
    }
  }

  // Update Servers: Plex and Silo uploads run side by side (they are
  // different machines). A server whose whole request fails marks all its
  // images failed with that error; the other server's results still count.
  async function uploadBoth(chosen) {
    const plexTasks = chosen.filter((t) => t.server !== 'silo');
    const siloTasks = chosen.filter((t) => t.server === 'silo').map(({ server, ...t }) => t);
    const run = async (name, list, call) => {
      if (!list.length) return null;
      try {
        return { name, ...unconfirmed(list, await call(list, onUploadEvent)) };
      } catch (e) {
        const failed = list.map((t) => ({ taskId: t.taskId, displayName: t.displayName, success: false, error: e.message }));
        for (const result of failed) onUploadEvent({ event: 'result', result });
        return { name, completed: 0, failed: list.length, results: failed };
      }
    };
    const perServer = (await Promise.all([
      run('Plex', plexTasks, api.plexUpload),
      run('Silo', siloTasks, api.siloUpload)
    ])).filter(Boolean);
    return {
      perServer,
      results: perServer.flatMap((s) => s.results),
      completed: perServer.reduce((n, s) => n + s.completed, 0),
      failed: perServer.reduce((n, s) => n + s.failed, 0),
      overlayRemoved: perServer.some((s) => s.overlayRemoved)
    };
  }
</script>

<svelte:window onkeydown={onWindowKeydown} />

<div class="backdrop" role="presentation" onclick={(e) => { if (e.target.classList.contains('backdrop')) onClose?.(); }}>
  <div class="modal" class:tall bind:this={modalEl} role="dialog" aria-modal="true" aria-labelledby="update-title" use:modalFocus>
    <header class="m-head">
      <div>
        <div class="m-title" id="update-title">{title}</div>
        <div class="muted m-sub">{item.title}{item.year ? ` (${item.year})` : ''}</div>
      </div>
      <button class="icon-btn" onclick={() => onClose?.()} title="Close" aria-label="Close"><Icon name="close" /></button>
    </header>

    <div class="m-body">
      {#if error}
        <div class="err">{error}</div>
      {/if}

      {#if phase === 'configure'}
        {#if isBoth}
          <p class="muted">
            This scans the asset folder on disk for this title and sends the
            artwork to Plex and to Silo.
            {#if isCollection}
              Silo collections take a poster and a backdrop; a logo and square
              art go to Plex only. The collection must already exist on a server
              for its artwork to be sent there.
            {:else}
              In Plex, posters remove the “Overlay” label first. Silo has no
              square-art slot, so square art goes to Plex only, and Silo locks
              the artwork it receives.
            {/if}
          </p>
        {:else if isSilo && isCollection}
          <p class="muted">
            This scans the asset folder on disk for this collection and sends
            its poster and backdrop to Silo. Silo collections take no logo or
            square art. The collection must already exist in Silo.
          </p>
        {:else if isSilo}
          <p class="muted">
            This scans the asset folder on disk for this title and sends the
            artwork to Silo: poster, backdrop and logo, season posters and
            title cards. Silo has no square-art slot, so square art is skipped.
            Silo locks the artwork it receives, so a metadata refresh will not
            replace it.
          </p>
        {:else}
          <p class="muted">
            This scans the asset folder on disk for this title and uploads the
            artwork to Plex. Posters trigger removal of the “Overlay” label first,
            so Kometa applies its overlay again.
          </p>
        {/if}

        {#if isCollection}
          <label class="field">
            <span>Collection type</span>
            <select class="input" bind:value={collectionKind}>
              <option value="movie">Movie collection</option>
              <option value="series">Series collection</option>
            </select>
          </label>
        {/if}

        {#if canOverride}
          {#each serverIds.filter((s) => overrides[s].show) as s (s)}
            {@const o = overrides[s]}
            <fieldset class="override">
              <legend>Search {NAMES[s]} as</legend>
              <p class="help">
                {NAMES[s]} may list this title under a different name or year. These
                values are only used to find it in {NAMES[s]}; the asset folder is
                still <span class="folder-name">{item.title}{tmdbYear ? ` (${tmdbYear})` : ''}</span>.
                Leave the year empty to search without one.
              </p>
              <div class="override-row">
                <label class="o-title">
                  <span>Title</span>
                  <input class="input" class:invalid={titleInvalid(o)} bind:value={o.title} />
                </label>
                <label class="o-year">
                  <span>Year</span>
                  <input class="input" class:invalid={yearInvalid(o)} bind:value={o.year} inputmode="numeric" maxlength="4"
                    placeholder="Any" />
                </label>
              </div>
              {#if changed(o)}
                <button type="button" class="link" onclick={() => resetOverride(s)}>Reset to TMDB values</button>
              {/if}
            </fieldset>
          {/each}
          {#each serverIds.filter((s) => !overrides[s].show) as s (s)}
            <button type="button" class="link" onclick={() => openOverride(s)}>Search {NAMES[s]} with a different title or year…</button>
          {/each}
        {/if}

        {#if !isSilo}
          <label class="check">
            <input type="checkbox" bind:checked={uhd} onchange={() => (uhdTouched = true)} />
            <span>Also update the 4K library</span>
          </label>
        {/if}

        <div class="m-actions">
          <button class="btn" onclick={() => onClose?.()}>Cancel <kbd>Esc</kbd></button>
          <button class="btn btn-primary" disabled={overrideInvalid} onclick={() => runScan()}>
            {overriding.length ? `Search ${overriding.map((s) => NAMES[s]).join(' and ')} & scan` : 'Scan assets'} <kbd>↵</kbd>
          </button>
        </div>
      {:else if phase === 'scanning'}
        <div class="center"><div class="spinner"></div><span class="muted">Scanning…</span></div>
      {:else if phase === 'select'}
        <div class="muted folder"><span>Folder:</span> <FolderPath path={assetFolder} {mediaType} /></div>
        {#if siloTitle}
          <div class="muted folder">Silo item: <span class:matched-override={overrideFor('silo')}>{siloTitle}</span></div>
        {/if}
        {#each plexMatches as m}
          <div class="muted folder">Plex item: <span class:matched-override={overrideFor('plex')}>{m}</span></div>
        {/each}
        {#each warnings as w}
          <div class="warn">{w}</div>
        {/each}
        {#each missedOn as s (s)}
          <button type="button" class="link" onclick={() => (phase = 'configure')}>
            Search {NAMES[s]} with a different title or year…
          </button>
        {/each}
        {#each unsent as u}
          <div class="warn">{u}</div>
        {/each}
        {#if onlyNew && hiddenCount > 0}
          <p class="only-new muted">
            {listed.length ? 'Showing the artwork you just saved.' : 'Nothing you just saved can be sent.'}
            <button type="button" class="link" onclick={() => (showAll = true)}>
              Show all artwork for this title ({hiddenCount} more)
            </button>
          </p>
        {/if}
        {#if groups.length > 1}
          <div class="global-sel">
            <span class="tertiary">{selectedCount} of {listed.length} selected</span>
            <div class="sel-actions">
              <button class="btn btn-ghost" disabled={selectedCount === listed.length} onclick={() => selectAll(true)}>
                {isBoth ? 'All Servers & Libraries' : 'All Libraries'}
              </button>
              <button class="btn btn-ghost" disabled={selectedCount === 0} onclick={() => selectAll(false)}>
                {isBoth ? 'No Servers & Libraries' : 'No Libraries'}
              </button>
            </div>
          </div>
        {/if}
        <div class="groups">
          {#each groups as g (g.key)}
            <section class="group">
              <div class="group-head">
                <span class="group-title">{g.label}</span>
                <span class="tertiary group-count">{g.chosen} of {g.tasks.length} selected</span>
                <div class="sel-actions">
                  <button class="btn btn-ghost" onclick={() => toggleGroup(g.key, true)}>All</button>
                  <button class="btn btn-ghost" onclick={() => toggleGroup(g.key, false)}>None</button>
                </div>
              </div>
              {#each g.sections as sec (sec.key)}
                {@const open = openSections.has(sec.key)}
                {@const all = sec.chosen === sec.tasks.length}
                <div class="section" class:open>
                  <div class="sec-head" class:has-sel={sec.chosen > 0}>
                    <input
                      type="checkbox"
                      checked={all}
                      use:indeterminate={sec.chosen > 0 && !all}
                      onchange={() => toggleSection(sec)}
                      aria-label={`Select all of ${sec.label}`}
                      title={all ? `Clear ${sec.label}` : `Select all of ${sec.label}`}
                    />
                    <button type="button" class="sec-toggle" aria-expanded={open} onclick={() => toggleOpen(sec.key)}>
                      <span class="chev" class:open><Icon name="chevron" size={14} /></span>
                      <span class="sec-title">{sec.label}</span>
                      <span class="tertiary sec-count">{sec.chosen} of {sec.tasks.length}</span>
                    </button>
                  </div>
                  {#if open}
                    <div class="task-list">
                      {#each sec.tasks as t (t.taskId)}
                        <label class="task">
                          <input type="checkbox" checked={selected[t.taskId]} onchange={() => toggle(t.taskId)} />
                          {#if previews && fileOf(t)}
                            <button type="button" class="preview {shapeOf(t)}" title="View full screen"
                              aria-label={`View ${shortName(t)} full screen`} onclick={() => openPreview(sec.tasks, t)}>
                              <img src={api.localThumbUrl(fileOf(t), 200)} alt="" loading="lazy"
                                onerror={(e) => (e.currentTarget.style.visibility = 'hidden')} />
                            </button>
                          {/if}
                          <span class="task-name">{shortName(t)}</span>
                          <span class="tertiary task-file">{t.filePath.split('/').pop()}</span>
                        </label>
                      {/each}
                    </div>
                  {/if}
                </div>
              {/each}
            </section>
          {/each}
        </div>
        <div class="m-actions">
          <button class="btn" onclick={() => (phase = 'configure')}>Back <kbd>Esc</kbd></button>
          <button class="btn btn-primary" disabled={selectedCount === 0} onclick={runUpload}>
            Upload {selectedCount} selected <kbd>↵</kbd>
          </button>
        </div>
      {:else if phase === 'uploading'}
        <div class="up-head">
          <div class="up-total">
            <span class="up-count">{uploadTally.done} of {uploadTally.total} uploaded</span>
            {#if uploadTally.failed > 0}<span class="bad-text">{uploadTally.failed} failed</span>{/if}
          </div>
          {#each serverTallies as s (s.id)}
            {@const pct = Math.round((s.finished / s.total) * 100)}
            <div class="up-server">
              <div class="up-line">
                <StatusMark status={s.finished < s.total ? 'saving' : s.failed ? 'failed' : 'saved'}
                  label={s.finished < s.total ? 'Uploading' : s.failed ? 'Finished with failures' : 'Uploaded'} />
                <span class="up-name">{s.name}</span>
                <span class="muted up-current">{currentLabel(s)}</span>
                <span class="tertiary up-num">{s.done} of {s.total}</span>
              </div>
              <div class="up-bar" role="progressbar" aria-label={`${s.name} upload`} aria-valuemin="0" aria-valuemax={s.total} aria-valuenow={s.finished}>
                <div class="up-fill" style={`width: ${pct}%`}></div>
              </div>
            </div>
          {/each}
          <div class="tertiary up-note">You can close this dialog; the upload carries on.</div>
        </div>
        <div class="groups">
          {#each uploadGroups as g (g.key)}
            <section class="group">
              {#if uploadGroups.length > 1}
                <div class="group-head"><span class="group-title">{g.label}</span></div>
              {/if}
              {#each g.sections as sec (sec.key)}
                <div class="section" class:open={sec.open}>
                  <div class="sec-head">
                    <button type="button" class="sec-toggle" aria-expanded={sec.open}
                      onclick={() => (toggledWhileUploading[sec.key] = !sec.open)}>
                      <span class="chev" class:open={sec.open}><Icon name="chevron" size={14} /></span>
                      <span class="sec-title">{sec.label}</span>
                      <span class="tertiary sec-count">
                        {#if sec.failed > 0}<span class="bad-text">{sec.failed} failed</span> ·{' '}{/if}{sec.done} of {sec.total} uploaded
                      </span>
                    </button>
                  </div>
                  {#if sec.open}
                    <div class="task-list">
                      {#each sec.tasks as t (t.taskId)}
                        {@const st = stateOf(t)}
                        <div class="result up-item" class:waiting={st === 'waiting'} data-state={st}>
                          <span class="up-icon">
                            <StatusMark status={UPLOAD_MARK[st]} label={UPLOAD_LABEL[st]} />
                          </span>
                          <span class="task-name">{shortName(t)}</span>
                          {#if st === 'failed'}<span class="tertiary up-error">{progress[t.taskId].error}</span>
                          {:else}<span class="tertiary up-state">{UPLOAD_LABEL[st]}{st === 'uploading' ? '…' : ''}</span>{/if}
                        </div>
                      {/each}
                    </div>
                  {/if}
                </div>
              {/each}
            </section>
          {/each}
        </div>
      {:else if phase === 'done'}
        <div class="done-bar">
          <span class="done-summary">
            <span class="result-icon" class:ok={resultFailed === 0} class:bad={resultFailed > 0}>
              <Icon name={resultFailed === 0 ? 'check' : 'close'} size={14} />
            </span>
            {resultOk} updated{#if resultFailed > 0}, <span class="bad-text">{resultFailed} failed</span>{/if}
          </span>
          <button class="btn btn-primary" onclick={() => onClose?.()}>Done <kbd>↵</kbd></button>
        </div>
        <div class="groups">
          {#each resultGroups as g (g.key)}
            <section class="group">
              {#if resultGroups.length > 1}
                <div class="group-head"><span class="group-title">{g.label}</span></div>
              {/if}
              {#each g.sections as sec (sec.key)}
                {@const open = openSections.has(sec.key)}
                <div class="section" class:open>
                  <div class="sec-head">
                    <button type="button" class="sec-toggle" aria-expanded={open} onclick={() => toggleOpen(sec.key)}>
                      <span class="chev" class:open><Icon name="chevron" size={14} /></span>
                      <span class="sec-title">{sec.label}</span>
                      <span class="tertiary sec-count">
                        {#if sec.failed > 0}<span class="bad-text">{sec.failed} failed</span> ·{' '}{/if}{sec.tasks.length - sec.failed} of {sec.tasks.length} updated
                      </span>
                    </button>
                  </div>
                  {#if open}
                    <div class="task-list">
                      {#each sec.tasks as r (r.taskId)}
                        <div class="result">
                          <span class="result-icon" class:ok={r.success} class:bad={!r.success}>
                            <Icon name={r.success ? 'check' : 'close'} size={14} />
                          </span>
                          <span class="task-name">{shortName(r)}</span>
                          {#if !r.success}<span class="tertiary task-file">{r.error}</span>{/if}
                        </div>
                      {/each}
                    </div>
                  {/if}
                </div>
              {/each}
            </section>
          {/each}
        </div>
      {/if}
    </div>
  </div>
</div>

{#if viewing}
  <ImageViewer items={viewing.items} index={viewing.index}
    onIndexChange={(i) => (viewing = { ...viewing, index: i })}
    onClose={() => (viewing = null)} />
{/if}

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
    width: 520px; max-width: 100%;
    max-height: 85vh;
    display: flex; flex-direction: column;
    overflow: hidden;
    min-width: min(360px, 100%); min-height: 240px;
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
  /* Asset list / results: open tall, and allow most of the window. */
  /* Corner handle to resize (needs the non-visible overflow above). */
  .modal.tall { resize: both; width: 640px; height: auto; max-width: calc(100vw - 40px); max-height: calc(100vh - 40px); }
  .m-body { padding: 18px; overflow-y: auto; flex: 1; min-height: 0; }
  .err {
    background: rgba(224,82,82,0.12);
    border: 1px solid var(--danger);
    color: #f3b4b4;
    padding: 8px 12px; border-radius: 6px; margin-bottom: 12px; font-size: 13px;
  }
  .field { display: block; margin: 14px 0; }
  .field span { display: block; margin-bottom: 6px; font-size: 13px; }
  .check { display: flex; align-items: center; gap: 8px; margin: 14px 0; }
  .override {
    border: 1px solid var(--border); border-radius: 8px;
    padding: 10px 12px 12px; margin: 14px 0;
  }
  .override legend { font-size: 13px; font-weight: 600; padding: 0 4px; }
  .override .help { font-size: 12px; margin: 2px 0 10px; color: var(--text-secondary); }
  .override-row { display: flex; gap: 10px; }
  .override-row label { display: flex; flex-direction: column; gap: 4px; font-size: 12px; }
  .o-title { flex: 1; min-width: 0; }
  .o-year { width: 84px; }
  .override-row .input { width: 100%; }
  .input.invalid { border-color: var(--danger); }
  .link {
    background: none; border: none; padding: 0; margin: 10px 0 0;
    color: var(--accent-text); font-size: 12px; cursor: pointer;
  }
  .link:hover { text-decoration: underline; }
  .matched-override { color: #e5a00d; }
  .folder-name { font-family: var(--mono); font-size: 11px; color: var(--text); }
  kbd {
    font: inherit; font-size: 10px; opacity: 0.65; margin-left: 4px;
    border: 1px solid currentColor; border-radius: 4px; padding: 0 4px;
  }
  @media (hover: none) and (pointer: coarse) { kbd { display: none; } }
  .m-actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 18px; }
  .center { display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 40px; }
  .folder { font-size: 12px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; margin-bottom: 10px; }
  .warn {
    background: rgba(243,156,18,0.12); border: 1px solid var(--warning); color: #f5cf8f;
    padding: 6px 10px; border-radius: 6px; margin-bottom: 10px; font-size: 12px;
  }
  .only-new { font-size: 12px; margin: 0 0 12px; }
  .groups { display: flex; flex-direction: column; gap: 14px; }
  .group-head { display: flex; align-items: center; gap: 10px; margin-bottom: 6px; }
  .group-title { font-weight: 600; font-size: 13px; }
  .group-count { font-size: 12px; }
  .sel-actions { display: flex; gap: 4px; flex-shrink: 0; margin-left: auto; }
  .sel-actions .btn { padding: 3px 10px; font-size: 12px; }
  .task-list { display: flex; flex-direction: column; gap: 4px; }
  .section { border: 1px solid var(--border-subtle); border-radius: 8px; margin-bottom: 6px; }
  .section.open { padding-bottom: 6px; }
  .section .task-list { padding: 0 6px; }
  .sec-head { display: flex; align-items: center; gap: 8px; padding: 6px 10px; }
  .sec-toggle {
    flex: 1; min-width: 0; display: flex; align-items: center; gap: 6px;
    background: transparent; border: none; color: var(--text);
    padding: 2px 0; text-align: left; cursor: pointer;
  }
  .sec-title { font-size: 13px; font-weight: 500; }
  .sec-head.has-sel .sec-title { color: #fff; }
  .sec-count { font-size: 12px; margin-left: auto; }
  .chev { display: inline-flex; color: var(--text-secondary); transform: rotate(-90deg); transition: transform 0.15s; }
  .chev.open { transform: rotate(0deg); }
  .task, .result {
    display: flex; align-items: center; gap: 10px;
    padding: 8px 10px; border-radius: 6px; background: var(--bg-input);
  }
  /* One column width for every shape, so the names line up. */
  .preview {
    flex: 0 0 72px; height: 60px; padding: 0; border: none; background: none; cursor: zoom-in;
    display: flex; align-items: center; justify-content: center; border-radius: 4px;
  }
  .preview:focus-visible { outline: 2px solid var(--accent); }
  .preview img { display: block; max-width: 72px; max-height: 60px; border-radius: 3px; }
  .preview.logo { background: var(--bg-elevated); }
  .task-name { flex-shrink: 0; }
  .task-file { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 12px; }
  .result-icon { display: inline-flex; }
  /* Upload progress: the totals stay in view while the list scrolls. */
  .up-head {
    position: sticky; top: -18px; z-index: 1; margin: -18px -18px 14px; padding: 14px 18px 12px;
    background: var(--bg-elevated); border-bottom: 1px solid var(--border-subtle);
    display: flex; flex-direction: column; gap: 10px;
  }
  .up-total { display: flex; align-items: baseline; gap: 10px; font-size: 13px; }
  .up-count { font-size: 15px; font-weight: 600; }
  .up-line { display: flex; align-items: center; gap: 8px; font-size: 13px; margin-bottom: 5px; }
  .up-name { font-weight: 500; }
  .up-current { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .up-num { margin-left: auto; flex-shrink: 0; font-size: 12px; }
  .up-bar { height: 6px; border-radius: 3px; background: var(--border); overflow: hidden; }
  .up-fill { height: 100%; background: var(--accent); border-radius: 3px; transition: width 0.25s ease-out; }
  .up-note { font-size: 11px; }
  .up-item { font-size: 13px; }
  .up-item.waiting .task-name, .up-item.waiting .up-icon { opacity: 0.55; }
  .up-icon { display: inline-flex; width: 18px; justify-content: center; flex-shrink: 0; }
  .up-state { margin-left: auto; font-size: 12px; }
  .up-error { font-size: 12px; min-width: 0; overflow-wrap: anywhere; }
  .done-bar {
    display: flex; align-items: center; justify-content: space-between; gap: 12px;
    margin-bottom: 14px; padding-bottom: 14px; border-bottom: 1px solid var(--border-subtle);
  }
  .done-summary { display: inline-flex; align-items: center; gap: 8px; font-size: 14px; }
  .bad-text { color: var(--danger-text); }
  .result-icon.ok { color: var(--success); }
  .result-icon.bad { color: var(--danger-text); }
  /* Select all / none across every server and library. */
  .global-sel {
    display: flex; align-items: center; justify-content: space-between; gap: 12px;
    padding: 8px 10px; margin: 4px 0 10px;
    border: 1px solid var(--border); border-radius: 8px; background: var(--bg-input);
  }
</style>
