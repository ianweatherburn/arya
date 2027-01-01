<script>
  // ThePosterDB gallery. ThePosterDB has no API: the server reads its pages
  // (one request at a time, cached) and this view shows what it found.
  //
  //   Posters  The title's posters (movie posters, show covers, collection
  //            posters), 24 a page, newest first, each crediting its uploader.
  //   Sets     The sets those posters belong to. A set loads when expanded,
  //            with its "Additional Posters" and links to its "Additional
  //            Sets", which load on expand too. Shows get their season
  //            posters here; collection sets list their films, which save
  //            to each film's own folder.
  //   ZIP      A set ZIP downloaded from ThePosterDB while signed in. No
  //            website reading involved.
  //
  // The title is found by searching ThePosterDB and checking each result's
  // TMDB id (collections: by exact name). If nothing matches, the search
  // results are offered to pick from, or a theposterdb.com address can be
  // pasted. The choice is remembered on the server.
  //
  // Saving uses the app-wide download queue and the same Overwrite / Keep
  // both / Cancel rules as TMDB and Mediux. Files: poster.jpg, SeasonNN.jpg
  // (Season00 = Specials).
  import { api } from '../api.js';
  import { fadeIn } from '../fadeIn.js';
  import { toasts } from '../stores/toast.svelte.js';
  import { dialog } from '../stores/dialog.svelte.js';
  import { saveWithConflictPrompt } from '../saveConflict.js';
  import { GRID_SIZES, mediuxColumnCount } from '../constants.js';
  import Icon from './Icon.svelte';
  import Segment from './Segment.svelte';
  import StatusMark from './StatusMark.svelte';
  import GalleryTitle from './GalleryTitle.svelte';
  import ZoomButton from './ZoomButton.svelte';
  import ImageViewer from './ImageViewer.svelte';
  import GridSkeleton from './GridSkeleton.svelte';
  import FlipButton from './FlipButton.svelte';
  import OnDiskStrip from './OnDiskStrip.svelte';
  import NewSavesBar from './NewSavesBar.svelte';
  import { diskSlots } from '../stores/diskSlots.svelte.js';
  import { tpdbSearchUrl } from '../links.js';
  import { swipeBack, bindHistoryBack } from '../backNavigation.js';
  import { untrack } from 'svelte';
  import { viewport } from '../stores/viewport.svelte.js';
  import { downloads } from '../stores/downloads.svelte.js';

  let {
    item, mediaType, initialView = 'posters', tpdb = { enabled: true, scrape: true, zip: true },
    gridSize = 'medium', onClose, onGridSizeChange,
    // Update buttons for artwork just saved. `covered`: the update dialog is
    // open on top, and owns the keyboard and swipes.
    servers = {}, covered = false, onUpdate
  } = $props();

  $effect(() => untrack(() => bindHistoryBack(() => onClose?.())));

  const isShow = $derived(mediaType === 'tv');
  const isCollection = $derived(mediaType === 'collection');
  let localGrid = $state(untrack(() => gridSize));
  let view = $state(untrack(() => {
    if (initialView === 'zip' && tpdb.zip) return 'zip';
    if (!tpdb.scrape) return 'zip';
    return initialView === 'sets' ? 'sets' : 'posters';
  }));

  // The image shown large over the gallery: { items, index } or null.
  let viewing = $state(null);
  const byUploader = (p) => (p.uploader ? `by ${p.uploader}` : '');
  function viewLarge(list, index) {
    viewing = {
      index,
      onPick: (i, e) => { if (!busy(statusOf(list[i]))) saveOne(list[i], takeFlip(e)); },
      items: list.map((p) => ({
        key: `p${p.id}`, src: api.tpdbPosterUrl(p.id), thumb: p.thumbnail, costly: true,
        caption: p.title, sub: byUploader(p), shape: 'poster'
      }))
    };
  }
  // matched: this title's files, the only ones that can be saved.
  function viewZip(files, index, matched) {
    viewing = {
      index,
      onPick: matched ? (i, e) => { if (!busy(zipStatus(files[i]))) saveZipOne(files[i], takeFlip(e)); } : undefined,
      items: files.map((f) => ({
        key: `z${f.index}`, src: api.tpdbZipPreviewUrl(zip.id, f.index, 1000), thumb: api.tpdbZipPreviewUrl(zip.id, f.index),
        caption: f.title, sub: f.fileName, shape: 'poster'
      }))
    };
  }

  // ---- Finding the title on ThePosterDB ------------------------------------
  let match = $state(null);       // TPDbTitleMatch
  let matching = $state(false);
  let matchError = $state(null);
  const media = $derived(match?.found ? match.media : null);

  // Posters of the title, page by page.
  let posters = $state([]);
  let page = $state(0);
  let hasMore = $state(false);
  let loadingPosters = $state(false);
  let postersError = $state(null);

  $effect(() => { untrack(() => { if (tpdb.scrape) findTitle(); }); });

  async function findTitle() {
    matching = true;
    matchError = null;
    try {
      match = await api.tpdbTitle(mediaType, item.id, item.title, item.year);
      posters = []; page = 0; hasMore = false;
      if (match.found) await loadMore();
    } catch (e) {
      matchError = e.message;
    } finally {
      matching = false;
    }
  }

  async function loadMore() {
    if (!media || loadingPosters) return;
    loadingPosters = true;
    postersError = null;
    try {
      const res = await api.tpdbMedia(media.id, page + 1);
      const known = new Set(posters.map((p) => p.id));
      posters = [...posters, ...res.posters.filter((p) => !known.has(p.id))];
      page = res.page;
      hasMore = res.hasMore;
      checkDisk(res.posters);
    } catch (e) {
      postersError = e.message;
    } finally {
      loadingPosters = false;
    }
  }

  async function pickCandidate(c) {
    try {
      await api.tpdbLink({ mediaType, tmdbId: item.id, mediaId: c.id });
      toasts.success(`'${item.title}' is now linked to “${c.title}” on ThePosterDB.`);
      await findTitle();
    } catch (e) {
      toasts.error(`Could not link: ${e.message}`);
    }
  }

  async function unlink() {
    const ok = await dialog.choose({
      title: 'Choose another ThePosterDB title?',
      message: `'${item.title}' is linked to “${media.title}” on ThePosterDB.`,
      detail: 'The link is forgotten and the ThePosterDB search results are shown, so you can pick the right one.',
      options: [{ id: 'yes', label: 'Choose again', primary: true }]
    });
    if (ok !== 'yes') return;
    try {
      await api.tpdbUnlink(mediaType, item.id);
      match = { ...match, found: false, media: null };
      posters = []; page = 0; hasMore = false;
      openSets = new Set();
    } catch (e) {
      toasts.error(e.message);
    }
  }

  // ---- Pasted addresses ------------------------------------------------------
  // A set address adds that set to the Sets view; a title address
  // (theposterdb.com/posters/…) links this title to it.
  let pasteText = $state('');
  let pasting = $state(false);
  let pastedSets = $state([]); // [{ id, posterId }]

  async function usePasted() {
    const url = pasteText.trim();
    if (!url) return;
    pasting = true;
    try {
      const target = await api.tpdbResolve(url);
      if (target.type === 'media') {
        await pickCandidate({ id: target.mediaId, title: url });
      } else if (target.type === 'set' && target.setId) {
        if (target.tmdbId && target.tmdbId !== item.id && !isCollection) {
          toasts.error(`That poster is for another title on ThePosterDB (TMDB ${target.tmdbId}). Showing its set anyway.`);
        }
        if (!pastedSets.some((s) => s.id === target.setId)) pastedSets = [{ id: target.setId }, ...pastedSets];
        view = 'sets';
        openSet(target.setId);
      }
      pasteText = '';
    } catch (e) {
      toasts.error(e.message);
    } finally {
      pasting = false;
    }
  }

  // ---- Which posters belong to this title ------------------------------------
  const norm = (s) => (s ?? '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase()
    .replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, ' ').trim();
  const itemYear = $derived(item.year ? Number(String(item.year).slice(0, 4)) : null);

  // The poster's title is this title: same as ThePosterDB's own title name,
  // or the same name and year as TMDB's.
  function isThisTitle(p) {
    if (media?.title && norm(p.baseTitle) === norm(media.title)) return true;
    if (norm(p.name) !== norm(item.title)) return false;
    return isCollection || !itemYear || !p.year || Math.abs(p.year - itemYear) <= 1;
  }

  // What saving this poster does here: { kind, film } or null (another title).
  function roleOf(p) {
    if (isShow) return p.type === 'show' && isThisTitle(p) ? { kind: p.kind, film: false } : null;
    if (mediaType === 'movie') return p.type === 'movie' && isThisTitle(p) ? { kind: 'poster', film: false } : null;
    if (p.type === 'collection') return isThisTitle(p) ? { kind: 'poster', film: false } : null;
    if (p.type === 'movie') return { kind: 'poster', film: true };
    return null;
  }

  const titlePosters = $derived(posters.filter((p) => roleOf(p)?.kind === 'poster' && !roleOf(p)?.film));

  // ---- Sets ------------------------------------------------------------------
  // From the posters loaded so far, in ThePosterDB's order, plus pasted sets.
  const setList = $derived.by(() => {
    const out = [];
    const seen = new Set();
    for (const s of pastedSets) {
      if (seen.has(s.id)) continue;
      seen.add(s.id);
      out.push({ id: s.id, uploader: setDetails[s.id]?.detail?.author ?? null, cover: null, pasted: true });
    }
    for (const p of posters) {
      if (!p.setId || seen.has(p.setId)) continue;
      seen.add(p.setId);
      out.push({ id: p.setId, uploader: p.uploader, cover: p, pasted: false });
    }
    return out;
  });

  // The poster shown beside a set, to tell the sets apart: the title's own
  // poster, else a season's or film's. From what has been loaded already, so
  // it costs ThePosterDB nothing; a pasted set gets one once it is opened.
  const covers = $derived.by(() => {
    const out = new Map();
    const offer = (setId, p) => {
      if (!setId || !p.thumbnail || !roleOf(p)) return;
      const best = out.get(setId);
      if (!best || (best.kind !== 'poster' && p.kind === 'poster')) out.set(setId, p);
    };
    for (const p of posters) offer(p.setId, p);
    for (const [id, st] of Object.entries(setDetails)) {
      for (const p of st?.detail ? [...st.detail.posters, ...st.detail.additionalPosters] : []) offer(Number(id), p);
    }
    return out;
  });

  let openSets = $state(new Set());
  let setDetails = $state({}); // setId -> { loading, error, detail }
  const setLoads = new Map();

  function loadSet(id) {
    if (!setLoads.has(id)) {
      setDetails[id] = { loading: true, error: null, detail: null };
      setLoads.set(id, api.tpdbSet(id)
        .then((detail) => {
          setDetails[id] = { loading: false, error: null, detail };
          checkDisk([...detail.posters, ...detail.additionalPosters]);
          return detail;
        })
        .catch((e) => {
          setDetails[id] = { loading: false, error: e.message, detail: null };
          setLoads.delete(id);
          return null;
        }));
    }
    return setLoads.get(id);
  }

  function openSet(id) {
    if (!openSets.has(id)) openSets = new Set([...openSets, id]);
    loadSet(id);
  }

  function toggleSet(id) {
    const next = new Set(openSets);
    if (next.has(id)) next.delete(id); else { next.add(id); loadSet(id); }
    openSets = next;
  }

  // One set opens by itself the first time the Sets view has just one.
  let autoOpened = false;
  $effect(() => {
    if (autoOpened || view !== 'sets' || setList.length !== 1) return;
    autoOpened = true;
    untrack(() => openSet(setList[0].id));
  });

  function pad(n) { return String(n).padStart(2, '0'); }
  function seasonLabel(n) { return n === 0 ? 'Specials' : `Season ${n}`; }

  // A set's posters for this title, grouped: title poster(s), seasons,
  // films (collections). Posters for other titles are counted, not shown.
  function groupsOf(list) {
    const own = [];
    const seasons = [];
    const films = [];
    let others = 0;
    for (const p of list) {
      const r = roleOf(p);
      if (!r) { others++; continue; }
      if (r.film) films.push(p);
      else if (r.kind === 'seasonPoster') seasons.push(p);
      else own.push(p);
    }
    seasons.sort((a, b) => (a.season ?? 0) - (b.season ?? 0));
    const groups = [];
    if (own.length) groups.push({ key: 'own', label: isShow ? 'Show poster' : isCollection ? 'Collection poster' : 'Poster', posters: own });
    if (seasons.length) groups.push({ key: 'seasons', label: 'Season posters', posters: seasons });
    if (films.length) groups.push({ key: 'films', label: 'Films', film: true, posters: films });
    return { groups, others };
  }

  const savable = (list) => list.filter((p) => !!roleOf(p));

  // ---- Labels, names and saving -----------------------------------------------
  function posterLabel(p) {
    const r = roleOf(p);
    if (r?.film) return p.title;
    if (p.kind === 'seasonPoster') return seasonLabel(p.season);
    return p.title;
  }

  function fileName(p) {
    const r = roleOf(p);
    if (r?.film) return `${p.baseTitle}/poster.jpg`;
    return r?.kind === 'seasonPoster' ? `Season${pad(p.season)}.jpg` : 'poster.jpg';
  }

  // Files already in the local store (films are in their own folders, which
  // this title's check does not cover).
  const disk = untrack(() => diskSlots({ mediaType, tmdbId: item.id, title: item.title, year: item.year }));
  const slotFor = (p) => {
    const r = roleOf(p);
    if (!r || r.film) return null;
    return { kind: r.kind, season: r.kind === 'seasonPoster' ? p.season : null };
  };
  const diskOf = (p) => { const s = slotFor(p); return s ? disk.files(s) : undefined; };
  function checkDisk(list) {
    const slots = (list ?? []).map(slotFor).filter(Boolean);
    return slots.length ? disk.check(slots) : Promise.resolve();
  }

  function cellTitle(p) {
    const files = diskOf(p);
    const parts = [files?.length ? `Already on disk as ${files[0].name}` : `Save as ${fileName(p)}`];
    if (p.uploader) parts.push(`by ${p.uploader}`);
    if (roleOf(p)?.film) parts.push("saved to this film's folder");
    return parts.join(' · ');
  }

  const statusKey = (p) => `tpdb:${p.id}`;
  const statusOf = (p) => downloads.status[statusKey(p)];
  const busy = (status) => status === 'saving' || status === 'queued';
  const groupKey = (key) => `tpdb:${mediaType}:${item.id}:${key}`;

  // Flip: mirrors the one image that is clicked next (see FlipButton). The
  // buttons that save several images never flip.
  let mirror = $state(false);
  function takeFlip(e) {
    const flip = mirror || e.altKey;
    if (flip) mirror = false;
    return flip;
  }

  function payload(p, flip) {
    const r = roleOf(p);
    return {
      posterId: p.id,
      kind: r.kind,
      season: r.kind === 'seasonPoster' ? p.season : null,
      mediaType,
      title: item.title,
      year: item.year,
      tmdbId: item.id,
      film: r.film,
      flip
    };
  }

  function queueItem(p, bulk, flip = false) {
    const rearm = () => { if (flip) mirror = true; };
    return {
      key: statusKey(p),
      name: `${fileName(p)}${flip ? ' (flipped)' : ''}`,
      run: async (memo) => {
        try {
          const res = await saveWithConflictPrompt(api.tpdbDownload, payload(p, flip), { memo: bulk ? memo : null });
          if (!res) { rearm(); return 'cancelled'; }
          const s = slotFor(p);
          if (s) disk.saved(s, res);
          if (!bulk) toasts.success(`${res.replaced?.length ? 'Replaced' : 'Saved'} ${res.relativePath}${flip ? ' (flipped)' : ''}`);
          return 'saved';
        } catch (e) {
          rearm();
          if (!bulk) toasts.error(`Save failed: ${e.message}`);
          return 'failed';
        }
      }
    };
  }

  function saveOne(p, flip) {
    if (!roleOf(p)) return;
    downloads.enqueue({ label: `ThePosterDB · ${item.title}`, items: [queueItem(p, false, flip)], onFinish: () => {} });
  }

  // Missing = no file on disk for that slot and not saved or queued now.
  function missingOf(list) {
    const seen = new Set();
    const out = [];
    for (const p of savable(list)) {
      const s = slotFor(p);
      if (!s) continue;
      const k = `${s.kind}|${s.season ?? ''}`;
      if (seen.has(k)) continue;
      seen.add(k);
      const files = diskOf(p);
      const st = statusOf(p);
      if (files && files.length === 0 && st !== 'saved' && st !== 'queued' && st !== 'saving') out.push(p);
    }
    return out;
  }

  function saveGroup(key, label, list, onlyMissing = false) {
    if (downloads.jobFor(groupKey(key))) return;
    const all = onlyMissing ? missingOf(list) : savable(list);
    if (all.length === 0) {
      toasts.success(onlyMissing ? `Everything from ${label} is already on disk.` : `Nothing in ${label} to save for this title.`);
      return;
    }
    const pending = all.filter((p) => statusOf(p) !== 'saved');
    const files = pending.length ? pending : all;
    const note = onlyMissing ? 'Files already on disk are skipped.'
      : 'If any file already exists you will be asked once whether to overwrite or keep both.';
    if (!window.confirm(`Save ${files.length} ${files.length === 1 ? 'file' : 'files'} from ${label}?\n${note}`)) return;
    downloads.enqueue({
      label: `ThePosterDB · ${item.title} · ${label}${onlyMissing ? ' (missing)' : ''}`,
      groupKey: groupKey(key),
      items: files.map((p) => queueItem(p, true))
    });
  }

  // ---- ZIP import --------------------------------------------------------------
  let zip = $state(null);        // TPDbZipImport
  let uploading = $state(false);
  let zipError = $state(null);
  let fileInput = $state(null);

  async function uploadZip(e) {
    const file = e.currentTarget.files?.[0];
    e.currentTarget.value = '';
    if (!file) return;
    uploading = true;
    zipError = null;
    try {
      if (zip) api.tpdbZipDiscard(zip.id).catch(() => {});
      zip = await api.tpdbZipUpload(file);
      disk.check(zip.files.map(zipSlot).filter(Boolean));
    } catch (err) {
      zipError = err.message;
    } finally {
      uploading = false;
    }
  }

  // What a ZIP file saves as here, or null when it is for another title.
  function zipRole(f) {
    const same = norm(f.name) === norm(item.title)
      && (isCollection || !itemYear || !f.year || Math.abs(f.year - itemYear) <= 1);
    if (!same) return null;
    if (isShow) return { kind: f.season != null ? 'seasonPoster' : 'poster' };
    if (f.season != null) return null; // a season poster for a movie or collection
    return { kind: 'poster' };
  }
  const zipSlot = (f) => {
    const r = zipRole(f);
    return r ? { kind: r.kind, season: r.kind === 'seasonPoster' ? f.season : null } : null;
  };
  const zipFileName = (f) => (zipRole(f)?.kind === 'seasonPoster' ? `Season${pad(f.season)}.jpg` : 'poster.jpg');
  const zipKey = (f) => `tpdbzip:${zip?.id}:${f.index}`;
  const zipStatus = (f) => downloads.status[zipKey(f)];
  const zipDisk = (f) => { const s = zipSlot(f); return s ? disk.files(s) : undefined; };

  const zipMatched = $derived((zip?.files ?? []).filter((f) => !!zipRole(f)));
  const zipOther = $derived((zip?.files ?? []).filter((f) => !zipRole(f)));

  function zipQueueItem(f, bulk, flip = false) {
    const r = zipRole(f);
    const rearm = () => { if (flip) mirror = true; };
    return {
      key: zipKey(f),
      name: `${zipFileName(f)}${flip ? ' (flipped)' : ''}`,
      run: async (memo) => {
        try {
          const res = await saveWithConflictPrompt(api.tpdbZipSave, {
            zipId: zip.id, index: f.index, kind: r.kind,
            season: r.kind === 'seasonPoster' ? f.season : null,
            mediaType, title: item.title, year: item.year, tmdbId: item.id, flip
          }, { memo: bulk ? memo : null });
          if (!res) { rearm(); return 'cancelled'; }
          disk.saved(zipSlot(f), res);
          if (!bulk) toasts.success(`${res.replaced?.length ? 'Replaced' : 'Saved'} ${res.relativePath}${flip ? ' (flipped)' : ''}`);
          return 'saved';
        } catch (e) {
          rearm();
          if (!bulk) toasts.error(`Save failed: ${e.message}`);
          return 'failed';
        }
      }
    };
  }

  function saveZipOne(f, flip) {
    if (!zipRole(f)) return;
    downloads.enqueue({ label: `ThePosterDB ZIP · ${item.title}`, items: [zipQueueItem(f, false, flip)], onFinish: () => {} });
  }

  function saveZipAll(onlyMissing) {
    const key = `zip:${zip.id}:${onlyMissing ? 'missing' : 'all'}`;
    if (downloads.jobFor(groupKey(key))) return;
    const list = zipMatched.filter((f) => {
      if (!onlyMissing) return zipStatus(f) !== 'saved';
      const files = zipDisk(f);
      return files && files.length === 0 && zipStatus(f) !== 'saved';
    });
    if (list.length === 0) { toasts.success(onlyMissing ? 'Everything in this ZIP is already on disk.' : 'Everything in this ZIP is saved.'); return; }
    if (!window.confirm(`Save ${list.length} ${list.length === 1 ? 'file' : 'files'} from ${zip.originalName}?`)) return;
    downloads.enqueue({
      label: `ThePosterDB ZIP · ${item.title}`,
      groupKey: groupKey(key),
      items: list.map((f) => zipQueueItem(f, true))
    });
  }

  // ---- View helpers ------------------------------------------------------------
  function setGrid(id) {
    localGrid = id;
    onGridSizeChange?.(id);
  }

  const count = $derived.by(() => {
    const n = view === 'sets' ? setList.length : view === 'zip' ? (zip?.files.length ?? 0) : titlePosters.length;
    const more = view !== 'zip' && hasMore ? '+' : ''; // further pages not loaded yet
    return n ? `${n}${more} ${view === 'sets' ? 'set' : 'image'}${n === 1 && !more ? '' : 's'}` : '';
  });
  const viewTitle = $derived(view === 'sets' ? (isShow ? 'Sets & seasons' : 'Sets') : view === 'zip' ? 'ZIP import' : 'Posters');

  function onWindowKeydown(e) {
    if (covered || viewing) return;
    if (dialog.open) return;
    if (e.key === 'Escape') { onClose?.(); return; }
    if (e.ctrlKey && !e.metaKey && !e.altKey) {
      const gs = GRID_SIZES.find((g) => g.shortcut === e.key);
      if (gs) { e.preventDefault(); setGrid(gs.id); }
    }
  }

  // Thumbnails load from images.theposterdb.com; if that fails, through the
  // server (which caches them).
  function thumbError(e, p) {
    const img = e.currentTarget;
    if (img.dataset.fallback || !p.thumbnail) return;
    img.dataset.fallback = '1';
    img.src = api.tpdbThumbUrl(p.thumbnail);
  }

  const columns = $derived(mediuxColumnCount(localGrid, 'poster', viewport.phone));

  // Discard the server's copy of an uploaded ZIP when the gallery closes.
  $effect(() => () => { if (zip) api.tpdbZipDiscard(zip.id).catch(() => {}); });
</script>

<svelte:window onkeydown={onWindowKeydown} />

<div class="gallery" use:swipeBack={{ onBack: () => onClose?.(), enabled: !dialog.open && !covered && !viewing }}>
  <header class="g-head">
    <button class="btn btn-ghost back" onclick={() => onClose?.()}>
      <Icon name="back" size={16} /> Back
    </button>

    <GalleryTitle source="tpdb" name="ThePosterDB" short="TPDb" heading={viewTitle} {item} {count}
      href={media?.url ?? match?.searchURL ?? tpdbSearchUrl(mediaType, item.title)} page={!!media}
      linkTitle={media ? `“${media.title}” on ThePosterDB` : 'Search ThePosterDB'} />

    <div class="g-controls">
      {#if mirror}
        <span class="save-hint mirror-hint pointer-only">Click a poster to flip and save it</span>
        <span class="save-hint mirror-hint touch-only">Tap a poster to flip and save it</span>
      {:else}
        <span class="tertiary save-hint pointer-only">Click a poster to save it · Alt-click to flip and save</span>
        <span class="tertiary save-hint touch-only">Tap a poster to save it · swipe right to go back</span>
      {/if}
      <FlipButton bind:active={mirror} />
      <Segment small label="Image size" value={localGrid} onChange={setGrid}
        items={GRID_SIZES.map((g) => ({ id: g.id, title: g.name, hint: `${g.name} (Ctrl+${g.shortcut})` }))} />
    </div>

    <div class="chips">
      {#if tpdb.scrape}
        <button class="chip" class:active={view === 'posters'} onclick={() => (view = 'posters')}>
          Posters {#if titlePosters.length}<span class="chip-count">{titlePosters.length}{hasMore ? '+' : ''}</span>{/if}
        </button>
        <button class="chip" class:active={view === 'sets'} onclick={() => (view = 'sets')}>
          {isShow ? 'Sets & seasons' : 'Sets'} {#if setList.length}<span class="chip-count">{setList.length}{hasMore ? '+' : ''}</span>{/if}
        </button>
      {/if}
      {#if tpdb.zip}
        <button class="chip" class:active={view === 'zip'} onclick={() => (view = 'zip')}>ZIP import</button>
      {/if}
      {#if tpdb.scrape && view !== 'zip'}
        <form class="paste" onsubmit={(e) => { e.preventDefault(); usePasted(); }}>
          <input class="input paste-input" type="url" inputmode="url" spellcheck="false" autocomplete="off"
            placeholder="Paste a theposterdb.com set, poster or title address"
            bind:value={pasteText} />
          <button class="btn compact" type="submit" disabled={pasting || !pasteText.trim()}>
            {#if pasting}<span class="mini-spinner"></span>{:else}Open{/if}
          </button>
        </form>
      {/if}
    </div>
  </header>

  <div class="g-body">
    {#if view === 'zip'}
      <section class="set">
        <div class="set-head">
          <div class="set-title">
            <span class="set-name">Import a ThePosterDB set ZIP</span>
            <span class="tertiary">Sign in on ThePosterDB, use “Download” on a set, then choose the ZIP here.</span>
          </div>
          <span class="set-actions">
            <input bind:this={fileInput} class="hidden-file" type="file" accept=".zip,application/zip" onchange={uploadZip} />
            <button class="btn" disabled={uploading} onclick={() => fileInput?.click()}>
              {#if uploading}<span class="mini-spinner"></span> Uploading…{:else}<Icon name="folderOpen" size={14} /> {zip ? 'Choose another ZIP' : 'Choose ZIP'}{/if}
            </button>
          </span>
        </div>
        {#if zipError}<div class="tertiary inline-load err">{zipError}</div>{/if}
        {#if zip}
          {@const allProg = downloads.jobFor(groupKey(`zip:${zip.id}:all`))}
          {@const missProg = downloads.jobFor(groupKey(`zip:${zip.id}:missing`))}
          <div class="group-label tertiary creator-row">
            <span>{zip.originalName} · {zip.files.length} {zip.files.length === 1 ? 'image' : 'images'}, {zipMatched.length} for this title</span>
            {#if zipMatched.length > 1}
              <span class="creator-actions">
                <button class="btn compact" disabled={!!missProg} onclick={() => saveZipAll(true)}
                  title="Save only the files that are not on disk yet">
                  {#if missProg}Saving {missProg.done}/{missProg.total}…{:else}<Icon name="download" size={12} /> Save missing{/if}
                </button>
                <button class="btn compact" disabled={!!allProg} onclick={() => saveZipAll(false)}>
                  {#if allProg}Saving {allProg.done}/{allProg.total}…{:else}<Icon name="download" size={12} /> Save all {zipMatched.length}{/if}
                </button>
              </span>
            {/if}
          </div>
          {#if zipMatched.length === 0}
            <div class="tertiary inline-load">No file in this ZIP is named for '{item.title}'. ThePosterDB names files “Title (Year).jpg” and “Title (Year) - Season N.jpg”.</div>
          {:else}
            {@render zipGrid(zipMatched, true)}
          {/if}
          {#if zipOther.length}
            <div class="group-label tertiary">Other titles in this ZIP · {zipOther.length}
              <span class="film-note">{isCollection ? "save films from each film's own search result" : 'open those titles to save them'}</span></div>
            {@render zipGrid(zipOther, false)}
          {/if}
        {/if}
      </section>

    {:else if matching && !match}
      <GridSkeleton sets={view === 'sets'} tall {columns} label="Loading from ThePosterDB" />
    {:else if matchError}
      <div class="empty-notice is-error">
        <div class="en-heading"><Icon name="alert" size={18} /> Error</div>
        <div class="en-title">Could not look up '{item.title}' on ThePosterDB</div>
        <div class="en-sub muted">{matchError}</div>
        <button class="btn en-toggle" onclick={findTitle}>Try again</button>
      </div>
    {:else if match && !match.found}
      <div class="empty-notice">
        <div class="en-title">Which ThePosterDB title is '{item.title}{item.year ? ` (${item.year})` : ''}'?</div>
        <div class="en-sub muted">
          {#if isCollection}
            ThePosterDB has no TMDB ids for collections, and no result has exactly this name.
          {:else}
            No ThePosterDB search result carries this title's TMDB id ({item.id}).
          {/if}
          Pick one, paste its theposterdb.com address above, or
          <a href={match.searchURL} target="_blank" rel="noopener noreferrer">search ThePosterDB</a>.
        </div>
        {#if match.candidates.length}
          <div class="candidates">
            {#each match.candidates.slice(0, 15) as c (c.id)}
              <span class="cand">
                <button class="btn compact" onclick={() => pickCandidate(c)}>{c.title}</button>
                <a class="tertiary ext" href={c.url} target="_blank" rel="noopener noreferrer" title="Open on ThePosterDB">↗</a>
              </span>
            {/each}
          </div>
        {:else}
          <div class="en-sub tertiary">The search found nothing.</div>
        {/if}
      </div>
    {:else if media}
      {#if view === 'posters'}
        <section class="set">
          <div class="set-head">
            <div class="set-title">
              <span class="set-name">{isShow ? 'Show posters' : isCollection ? 'Collection posters' : 'Posters'}</span>
              <span class="tertiary">{titlePosters.length}{hasMore ? '+' : ''}, newest first</span>
              <button type="button" class="link tertiary" onclick={unlink} title="Link this title to a different ThePosterDB title">Not the right title?</button>
            </div>
          </div>
          <OnDiskStrip files={disk.files({ kind: 'poster' })} noun="poster" />
          {#if titlePosters.length}
            {@render grid(titlePosters, true)}
          {:else if !loadingPosters}
            <div class="tertiary inline-load">No posters for this title on the pages loaded so far.</div>
          {/if}
          {@render more()}
        </section>
      {:else}
        {#if setList.length === 0 && !loadingPosters}
          <div class="center tertiary">No sets found for this title yet.</div>
        {/if}
        {#each setList as s (s.id)}
          {@render setSection(s.id, s.uploader, s.pasted, 0)}
        {/each}
        {#if setList.length}<section class="set more-only">{@render more()}</section>{/if}
      {/if}
    {/if}

    {#snippet more()}
      {#if postersError}<div class="tertiary inline-load err">{postersError}</div>{/if}
      {#if loadingPosters}
        <div class="inline-load"><span class="mini-spinner"></span> Loading posters…</div>
      {:else if hasMore}
        <div class="more"><button class="btn" onclick={loadMore}>Load more posters (page {page + 1})</button></div>
      {/if}
    {/snippet}

    {#snippet setSection(id, uploader, pasted, depth)}
      {@const open = openSets.has(id)}
      {@const st = setDetails[id]}
      {@const d = st?.detail}
      {@const all = d ? [...d.posters, ...d.additionalPosters] : []}
      {@const prog = downloads.jobFor(groupKey(`set:${id}`))}
      {@const missProg = downloads.jobFor(groupKey(`set:${id}|missing`))}
      <section class="set" class:nested={depth > 0}>
        <div class="set-head">
          <!-- For the pointer only: the button with the set's name does the same. -->
          <button type="button" class="cover" tabindex="-1" aria-hidden="true" onclick={() => toggleSet(id)}>
            {#if covers.get(id)}
              {@const c = covers.get(id)}
              {#key c.id}<img src={c.thumbnail} alt="" loading="lazy" use:fadeIn onerror={(e) => thumbError(e, c)} />{/key}
            {/if}
          </button>
          <div class="set-title">
            <button type="button" class="disclose" aria-expanded={open} onclick={() => toggleSet(id)}>
              <span class="chev" class:open><Icon name="chevron" size={16} /></span>
              <span class="set-name">{d?.title ?? `Set ${id}`}</span>
            </button>
            {#if d?.author || uploader}<span class="tertiary">by {d?.author ?? uploader}</span>{/if}
            {#if pasted}<span class="lang-badge">pasted</span>{/if}
            {#if d}<span class="tertiary">{savable(all).length} for this title</span>{/if}
            <a class="tertiary ext arrow" href={`https://theposterdb.com/set/${id}`} target="_blank" rel="noopener noreferrer"
              title="This set on ThePosterDB" aria-label="This set on ThePosterDB">↗</a>
          </div>
          {#if d && savable(all).length > 1}
            <span class="set-actions">
              <button class="btn compact" disabled={!!missProg || !!prog}
                title="Save only the posters whose files are not in the local store yet"
                onclick={() => saveGroup(`set:${id}|missing`, `“${d.title}”`, all, true)}>
                {#if missProg}Saving {missProg.done}/{missProg.total}…{:else}<Icon name="download" size={12} /> Save missing{/if}
              </button>
              <button class="btn compact" disabled={!!prog || !!missProg}
                onclick={() => saveGroup(`set:${id}`, `“${d.title}”`, all)}>
                {#if prog}Saving {prog.done}/{prog.total}…{:else}<Icon name="download" size={12} /> Save set{/if}
              </button>
            </span>
          {/if}
        </div>

        {#if open}
          {#if !st || st.loading}
            <div class="inline-load"><span class="mini-spinner"></span> Loading set…</div>
          {:else if st.error}
            <div class="tertiary inline-load err">{st.error}</div>
          {:else}
            {@const main = groupsOf(d.posters)}
            {@const mainAll = main.groups.flatMap((g) => g.posters)}
            {#each main.groups as g (g.key)}
              <div class="group-label tertiary">{g.label}{#if g.film}<span class="film-note">each saved to its film's folder</span>{/if}</div>
              {@render grid(g.posters, false, mainAll)}
            {/each}
            {#if main.groups.length === 0}
              <div class="tertiary inline-load">Nothing in this set is for '{item.title}'.</div>
            {/if}
            {#if main.others}<div class="tertiary others">{main.others} other {main.others === 1 ? 'poster' : 'posters'} in this set {main.others === 1 ? 'is' : 'are'} for other titles.</div>{/if}

            {#if d.additionalPosters.length}
              {@const extra = groupsOf(d.additionalPosters)}
              <div class="group-label sub-head">Additional posters</div>
              {#each extra.groups as g (g.key)}
                <div class="group-label tertiary">{g.label}</div>
                {@render grid(g.posters, false)}
              {/each}
              {#if extra.groups.length === 0}
                <div class="tertiary others">{d.additionalPosters.length} additional {d.additionalPosters.length === 1 ? 'poster is' : 'posters are'} for other titles.</div>
              {/if}
            {/if}

            {#if d.additionalSets.length && depth === 0}
              <div class="group-label sub-head">Additional sets · {d.additionalSets.length}</div>
              {#each d.additionalSets as a (a.id)}
                {@render setSection(a.id, null, false, 1)}
              {/each}
            {/if}
          {/if}
        {/if}
      </section>
    {/snippet}

    <!-- all: what the viewer goes through, when that is more than this grid (a whole set). -->
    {#snippet grid(list, showCredit, all = list)}
      <div class="grid" style={`grid-template-columns: repeat(${columns}, 1fr);`}>
        {#each list as p (p.id)}
          {@const files = diskOf(p)}
          <div class="cell-wrap">
           <div class="tile" data-image={`p${p.id}`}>
            <button
              class="cell"
              class:mirrored={mirror}
              class:saved={statusOf(p) === 'saved'}
              class:failed={statusOf(p) === 'failed'}
              class:have={!showCredit && !!files?.length && statusOf(p) !== 'saved'}
              disabled={busy(statusOf(p))}
              onclick={(e) => saveOne(p, takeFlip(e))}
              title={cellTitle(p)}
            >
              {#if p.thumbnail}
                <img src={p.thumbnail} alt={posterLabel(p)} loading="lazy" use:fadeIn onerror={(e) => thumbError(e, p)} />
              {:else}
                <span class="noimg tertiary">No preview</span>
              {/if}
              <span class="label">{posterLabel(p)}</span>
              {#if statusOf(p)}<StatusMark tile status={statusOf(p)} />{/if}
              {#if !showCredit && files?.length && statusOf(p) !== 'saved'}
                <span class="on-disk" title={`Already on disk as ${files[0].name}`}><Icon name="folder" size={11} /> On disk</span>
              {/if}
            </button>
            <ZoomButton label={posterLabel(p)} onclick={() => viewLarge(all, all.indexOf(p))} />
           </div>
            {#if showCredit}
              <div class="credit tertiary">
                {#if p.uploader}by {p.uploader}{/if}
                {#if p.setId}<button type="button" class="link" onclick={() => { view = 'sets'; openSet(p.setId); }}
                  title="Show this poster's set">· set</button>{/if}
              </div>
            {:else if roleOf(p)?.film || p.kind === 'seasonPoster'}
              <div class="credit tertiary">{p.title}</div>
            {/if}
          </div>
        {/each}
      </div>
    {/snippet}

    {#snippet zipGrid(files, matched)}
      <div class="grid" style={`grid-template-columns: repeat(${columns}, 1fr);`}>
        {#each files as f, i (f.index)}
          {@const st = zipStatus(f)}
          {@const onDisk = matched ? zipDisk(f) : undefined}
          <div class="cell-wrap">
           <div class="tile" data-image={`z${f.index}`}>
            <button
              class="cell"
              class:mirrored={mirror && matched}
              class:saved={st === 'saved'}
              class:failed={st === 'failed'}
              class:have={!!onDisk?.length && st !== 'saved'}
              class:other={!matched}
              disabled={!matched || busy(st)}
              onclick={(e) => saveZipOne(f, takeFlip(e))}
              title={matched ? (onDisk?.length ? `Already on disk as ${onDisk[0].name}` : `Save as ${zipFileName(f)}`) : `${f.fileName}: not this title`}
            >
              <img src={api.tpdbZipPreviewUrl(zip.id, f.index)} alt={f.title} loading="lazy" use:fadeIn />
              <span class="label">{f.title}</span>
              {#if st}<StatusMark tile status={st} />{/if}
              {#if onDisk?.length && st !== 'saved'}
                <span class="on-disk"><Icon name="folder" size={11} /> On disk</span>
              {/if}
            </button>
            <ZoomButton label={f.title} onclick={() => viewZip(files, i, matched)} />
           </div>
            <div class="credit tertiary">{matched ? zipFileName(f) : f.fileName}</div>
          </div>
        {/each}
      </div>
    {/snippet}
  </div>

  <NewSavesBar {item} {mediaType} {...servers} {onUpdate} />
</div>

{#if viewing}
  <ImageViewer items={viewing.items} index={viewing.index} historyBack
    mirrored={mirror && !!viewing.onPick} onPick={viewing.onPick}
    onIndexChange={(i) => (viewing = { ...viewing, index: i })}
    onClose={() => (viewing = null)} />
{/if}

<style>
  .gallery {
    position: fixed; inset: 0; background: var(--bg);
    display: flex; flex-direction: column; z-index: 100;
  }
  .g-head {
    display: flex; align-items: center; gap: 16px;
    padding: 14px max(20px, env(safe-area-inset-right)) 14px max(20px, env(safe-area-inset-left));
    padding-top: max(14px, calc(env(safe-area-inset-top) + 8px));
    border-bottom: 1px solid var(--border); background: var(--bg-elevated); flex-wrap: wrap;
  }
  .back { gap: 4px; }
  @media (max-width: 640px) {
    .g-head { gap: 12px 8px; padding-left: max(12px, env(safe-area-inset-left)); padding-right: max(12px, env(safe-area-inset-right)); }
    .back { padding-left: 4px; padding-right: 8px; }
  }
  .g-controls { display: flex; align-items: center; gap: 16px; flex-wrap: wrap; }
  .save-hint { font-size: 12px; }
  .mirror-hint { color: var(--accent-text); }
  /* Preview of the flip: only the image is mirrored, not its labels. */
  .cell.mirrored img { transform: scaleX(-1); }
  .cell.mirrored { border-color: color-mix(in srgb, var(--accent) 60%, transparent); }

  .chips { flex-basis: 100%; display: flex; gap: 6px; flex-wrap: wrap; align-items: center; }
  .chip {
    background: var(--bg-input); border: 1px solid var(--border); color: var(--text-secondary);
    border-radius: 999px; padding: 4px 12px; font-size: 12px;
  }
  .chip:hover { color: var(--text); }
  .chip.active { background: var(--accent-fill); border-color: var(--accent-fill); color: #fff; }
  .chip-count { margin-left: 4px; font-size: 11px; opacity: 0.8; }
  .chip.active .chip-count { opacity: 1; }
  .paste { margin-left: auto; display: inline-flex; gap: 6px; align-items: center; flex: 0 1 420px; min-width: 220px; }
  .paste-input { flex: 1; min-width: 0; padding: 4px 10px; font-size: 12px; }

  .g-body {
    flex: 1; overflow-y: auto; padding: 20px;
    padding-bottom: max(20px, env(safe-area-inset-bottom));
    -webkit-overflow-scrolling: touch;
  }
  .center { display: flex; align-items: center; justify-content: center; height: 60vh; text-align: center; }
  .inline-load { display: flex; align-items: center; gap: 8px; padding: 12px 0 4px 22px; font-size: 13px; }
  .err { color: var(--danger-text); }
  .more { display: flex; justify-content: center; padding-top: 14px; }

  .set {
    background: var(--bg-elevated); border: 1px solid var(--border-subtle);
    border-radius: var(--radius); padding: 14px 16px 18px; margin-bottom: 18px;
  }
  .set.nested { background: var(--bg); margin: 10px 0 0; }
  .set.more-only { background: transparent; border: none; padding: 0; }
  .set-head { display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap; margin-bottom: 6px; }
  .set-title { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; font-size: 13px; }
  .cover { flex: 0 0 80px; padding: 0; border: none; background: none; cursor: pointer; }
  .cover img, .cover:empty { display: block; width: 80px; aspect-ratio: 2 / 3; border-radius: 6px; object-fit: cover; background: var(--bg-input); }
  .cover + .set-title { flex: 1 1 200px; min-width: 0; }
  .set-name { font-size: 15px; font-weight: 600; }
  .set-actions { display: inline-flex; gap: 8px; flex-wrap: wrap; }
  .ext { text-decoration: none; }
  .ext:hover { color: var(--text); }
  .arrow { font-size: 16px; line-height: 1; padding: 8px; margin: -8px; }
  .lang-badge {
    font-size: 11px; padding: 1px 8px; border-radius: 999px;
    border: 1px solid var(--border); color: var(--text-secondary);
  }
  .link { background: none; border: none; padding: 0; color: var(--accent-text); font-size: 12px; cursor: pointer; }
  .link:hover { text-decoration: underline; }

  .group-label { font-size: 12px; text-transform: uppercase; letter-spacing: 0.04em; margin: 14px 0 8px; }
  .group-label.sub-head { color: var(--text-secondary); border-top: 1px solid var(--border-subtle); padding-top: 12px; }
  .film-note { margin-left: 8px; text-transform: none; letter-spacing: 0; opacity: 0.8; }
  .others { font-size: 12px; margin-top: 8px; }
  .creator-row { display: flex; align-items: center; justify-content: space-between; gap: 10px; text-transform: none; letter-spacing: 0; flex-wrap: wrap; }
  .creator-actions { display: inline-flex; gap: 8px; flex-wrap: wrap; }
  .btn.compact { padding: 4px 10px; font-size: 12px; gap: 5px; }
  .hidden-file { display: none; }

  .disclose {
    display: inline-flex; align-items: center; gap: 6px;
    background: transparent; border: none; color: var(--text);
    padding: 2px 0; text-align: left; cursor: pointer;
  }
  .disclose:hover .set-name { color: #fff; }
  .chev { display: inline-flex; color: var(--text-secondary); transform: rotate(-90deg); transition: transform 0.15s; }
  .chev.open { transform: rotate(0deg); }

  .grid { display: grid; gap: 14px; }
  .cell-wrap { min-width: 0; }
  .tile { position: relative; transition: transform 0.2s; }
  .cell {
    position: relative; width: 100%; background: transparent; border: 2px solid transparent;
    border-radius: 10px; padding: 0; cursor: pointer; overflow: hidden;
    transition: border-color 0.2s;
    touch-action: manipulation;
  }
  .cell.saved { border-color: var(--success); }
  .cell.failed { border-color: var(--danger, #e5484d); }
  .cell.other { cursor: default; }
  .cell.other img { opacity: 0.45; }
  .cell img {
    width: 100%; display: block; border-radius: 8px; aspect-ratio: 2 / 3;
    object-fit: contain; background-color: var(--bg-input);
  }
  .noimg { display: flex; align-items: center; justify-content: center; aspect-ratio: 2 / 3; background: var(--bg-input); border-radius: 8px; font-size: 12px; }
  .credit {
    font-size: 11px; margin-top: 4px; padding: 0 2px;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .credit .link { font-size: 11px; margin-left: 2px; }
  .label {
    position: absolute; left: 6px; right: max(20%, 34px); bottom: 8px; /* clear of the magnifying glass */
    background: rgba(0,0,0,0.72); color: #fff; font-size: 11px; font-weight: 500;
    padding: 3px 7px; border-radius: 6px; text-align: left;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    opacity: 0; transition: opacity 0.2s;
  }
  @media (hover: hover) {
    .tile:hover:not(:has(.other)) { transform: scale(1.03); }
    .tile:hover .cell:not(.other) { border-color: rgba(255,255,255,0.3); }
    .tile:hover .label { opacity: 1; }
  }
  .cell:active:not(.saved):not(.failed):not(.other) { border-color: var(--accent); }
  .touch-only { display: none; }
  @media (hover: none) and (pointer: coarse) {
    .touch-only { display: inline; }
    .pointer-only { display: none; }
  }
  .on-disk {
    position: absolute; top: 6px; left: 6px;
    display: inline-flex; align-items: center; gap: 4px;
    padding: 2px 7px 2px 6px; border-radius: 999px;
    background: rgba(0,0,0,0.78); color: #fff; font-size: 10px; font-weight: 600;
    border: 1px solid color-mix(in srgb, var(--accent) 70%, transparent);
    pointer-events: none;
  }
  .cell.have img { opacity: 0.6; }
  @media (hover: hover) { .cell.have:hover img { opacity: 1; } }

  .empty-notice {
    max-width: 640px; margin: 48px auto; padding: 24px 20px;
    display: flex; flex-direction: column; align-items: center; gap: 10px;
    text-align: center;
  }
  .empty-notice.is-error {
    border: 1px solid color-mix(in srgb, var(--danger) 35%, transparent);
    background: color-mix(in srgb, var(--danger) 7%, transparent);
    border-radius: 12px;
  }
  .en-heading { display: inline-flex; align-items: center; gap: 6px; color: var(--danger-text); font-weight: 600; font-size: 16px; }
  .en-title { font-size: 16px; font-weight: 600; }
  .is-error .en-title { color: var(--danger-text); }
  .en-sub { font-size: 13px; }
  .en-sub a { color: var(--accent-text); }
  .en-toggle { margin-top: 6px; display: inline-flex; align-items: center; gap: 6px; font-size: 13px; }
  .candidates { display: flex; flex-wrap: wrap; gap: 8px; justify-content: center; margin-top: 6px; }
  .cand { display: inline-flex; align-items: center; gap: 4px; }

  @media (max-width: 640px) {
    .g-body { padding: 12px max(12px, env(safe-area-inset-right)) max(16px, env(safe-area-inset-bottom)) max(12px, env(safe-area-inset-left)); }
    .grid { gap: 8px; }
    .set { padding: 12px 10px 14px; }
    .cover { flex-basis: 64px; }
    .cover img, .cover:empty { width: 64px; }
    .paste { margin-left: 0; flex-basis: 100%; }
  }
</style>
