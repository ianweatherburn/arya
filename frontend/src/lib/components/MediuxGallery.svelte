<script>
  // Mediux gallery (https://docs.mediux.io/api). Two ways through a title:
  //
  //   Sets     The title's Sets, from their headers (one request). A Set's
  //            artwork loads only when it is expanded (one request per Set),
  //            so a show with 30 Sets does not cost 30 requests up front.
  //   Artwork  One kind at a time (Posters, Title cards, ...), from Mediux's
  //            slot-grouped /assets routes: every public image, in a Set or
  //            not. Season kinds load per season as each season is opened.
  //
  // Sets are filtered by language and ordered with the preferred languages
  // (Settings) first, then by newest or most downloaded. Thumbnails load
  // straight from img.mediux.io (w300 AVIF, blurred placeholder first,
  // original as a fallback). Every image credits its creator.
  //
  // On disk: an image whose file (poster.jpg, Season12.jpg, S12E01.jpg ...)
  // is already in the local store is badged "On disk", and "Save missing"
  // buttons save only the images whose files are not there yet. Views where
  // every image saves to the same file (a title's posters, backdrops, logos,
  // square art) show the file on disk above the grid instead.
  import { api } from '../api.js';
  import { toasts } from '../stores/toast.svelte.js';
  import { dialog } from '../stores/dialog.svelte.js';
  import { saveWithConflictPrompt } from '../saveConflict.js';
  import {
    GRID_SIZES, MEDIUX_KINDS, MEDIUX_TITLE_KINDS, mediuxColumnCount, mediuxImage, mediuxLanguageName
  } from '../constants.js';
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
  import { diskSlots, slotOf, slotKey } from '../stores/diskSlots.svelte.js';
  import { mediuxUrl } from '../links.js';
  import { swipeBack, bindHistoryBack } from '../backNavigation.js';
  import { untrack } from 'svelte';
  import { viewport } from '../stores/viewport.svelte.js';
  import { downloads } from '../stores/downloads.svelte.js';

  let {
    item, mediaType, initialKind = 'all', initialSeason = null, gridSize = 'medium',
    preferredLanguages = ['xx', 'en'], onClose, onGridSizeChange,
    // Update buttons for artwork just saved. `covered`: the update dialog is
    // open on top, and owns the keyboard and swipes.
    servers = {}, covered = false, onUpdate
  } = $props();

  // Browser back (edge swipe, Android back, trackpad swipe, mouse back
  // button) returns to the results instead of leaving the app.
  $effect(() => untrack(() => bindHistoryBack(() => onClose?.())));

  const kindOf = (id) => MEDIUX_KINDS.find((k) => k.id === id);
  const isShow = $derived(mediaType === 'tv');

  // Kinds offered for this media type. Collections have no season art.
  const viewKinds = $derived(
    MEDIUX_KINDS.filter((k) => isShow || !k.seasonal)
  );

  // ---- Title record and Set list -------------------------------------------
  let info = $state(null);       // { mediuxId, title, year, sets, seasons }
  let onMediux = $state(true);
  let loading = $state(true);
  let error = $state(null);
  let localGrid = $state(gridSize);

  // The image shown large over the gallery: { items, index } or null.
  let viewing = $state(null);
  let jpgCopies = $state(false); // whether Mediux offers JPG copies (its /config)
  function viewLarge(assets, index) {
    viewing = {
      index,
      onPick: (i, e) => { if (!busy(assets[i])) saveOne(assets[i], takeFlip(e)); },
      items: assets.map((a) => {
        const [src, ...fallbacks] = mediuxImage.large(a, jpgCopies);
        return {
          key: a.id, src, fallbacks, thumb: mediuxImage.thumb(a), caption: assetLabel(a),
          shape: a.kind === 'logo' ? 'logo' : a.kind,
          sub: [a.creator && `by ${a.creator}`, a.language && langName(a.language),
            a.width && a.height && `${a.width}×${a.height}`].filter(Boolean).join(' · ')
        };
      })
    };
  }

  // 'sets', or a MEDIUX_KINDS id for the Artwork view.
  let view = $state(untrack(() => (initialKind && initialKind !== 'all' ? initialKind : 'sets')));
  let langFilter = $state('all');
  let sortBy = $state('preferred'); // 'preferred' | 'newest' | 'downloads'

  let languageNames = $state({});

  // Files already in the local store, by slot (see diskSlots).
  const disk = untrack(() => diskSlots({ mediaType, tmdbId: item.id, title: item.title, year: item.year }));
  const slotFor = (a) => ({ kind: a.kind, season: a.season, episode: a.episode, movieMediuxId: a.movie?.mediuxId });
  const diskOf = (a) => disk.files(slotFor(a));
  const checkDisk = (assets) => disk.check((assets ?? []).map(slotFor));

  $effect(() => { load(); });

  async function load() {
    loading = true;
    error = null;
    try {
      const res = await api.mediuxTitle(mediaType, item.id);
      onMediux = res.onMediux;
      info = res.info ?? null;
      jpgCopies = res.jpgCopies === true;
    } catch (e) {
      error = e.message;
    } finally {
      loading = false;
    }
    try {
      const list = await api.mediuxLanguages();
      languageNames = Object.fromEntries(list.map((l) => [l.code, l.name]));
    } catch { /* names fall back to the browser's */ }
  }

  const langName = (code) => mediuxLanguageName(code, languageNames);
  const prefRank = (code) => {
    const i = preferredLanguages.indexOf(code ?? '');
    return i === -1 ? preferredLanguages.length : i;
  };

  const sets = $derived(info?.sets ?? []);

  // Languages present among the Sets, preferred ones first.
  const setLanguages = $derived.by(() => {
    const counts = new Map();
    for (const s of sets) counts.set(s.language ?? '', (counts.get(s.language ?? '') ?? 0) + 1);
    return [...counts.entries()]
      .map(([code, count]) => ({ code, count }))
      .sort((a, b) => prefRank(a.code) - prefRank(b.code) || langName(a.code).localeCompare(langName(b.code)));
  });

  function compareSets(a, b) {
    if (sortBy === 'downloads') return (b.downloadCount ?? 0) - (a.downloadCount ?? 0);
    const newer = (b.updatedAt ?? '').localeCompare(a.updatedAt ?? '');
    if (sortBy === 'newest') return newer;
    return prefRank(a.language) - prefRank(b.language) || newer;
  }

  const visibleSets = $derived(
    sets
      .filter((s) => langFilter === 'all' || (s.language ?? '') === langFilter)
      .slice()
      .sort(compareSets)
  );

  // ---- Set details (loaded on expand) --------------------------------------
  let openSets = $state(new Set());
  let setDetails = $state({}); // setId -> { loading, error, detail }

  async function loadSet(id) {
    const cur = setDetails[id];
    if (cur?.detail || cur?.loading) return cur?.detail ?? null;
    setDetails[id] = { loading: true, error: null, detail: null };
    try {
      const detail = await api.mediuxSet(mediaType, id);
      setDetails[id] = { loading: false, error: null, detail };
      checkDisk(detail.artwork);
      return detail;
    } catch (e) {
      setDetails[id] = { loading: false, error: e.message, detail: null };
      return null;
    }
  }

  function toggleSet(id) {
    const next = new Set(openSets);
    if (next.has(id)) next.delete(id); else { next.add(id); loadSet(id); }
    openSets = next;
  }

  // A single Set opens by itself, once (it can then be collapsed).
  let autoOpened = false;
  $effect(() => {
    if (autoOpened || visibleSets.length !== 1) return;
    autoOpened = true;
    const id = visibleSets[0].id;
    untrack(() => { openSets = new Set([...openSets, id]); loadSet(id); });
  });

  // ---- Artwork view ---------------------------------------------------------
  let titleArt = $state(null);   // { loading, error, artwork }
  let seasonArt = $state({});    // seasonNumber -> { loading, error, artwork }
  let openSeasons = $state(new Set());

  async function loadTitleArt() {
    if (titleArt) return;
    titleArt = { loading: true, error: null, artwork: [] };
    try {
      const res = await api.mediuxArtwork(mediaType, item.id);
      titleArt = { loading: false, error: null, artwork: res.artwork };
      checkDisk(res.artwork);
    } catch (e) {
      titleArt = { loading: false, error: e.message, artwork: [] };
    }
  }

  // One load per season; callers that need the result (Save all seasons)
  // await the same promise as the season row that started it.
  const seasonLoads = new Map();
  function loadSeason(sn) {
    if (!seasonLoads.has(sn.seasonNumber)) {
      seasonArt[sn.seasonNumber] = { loading: true, error: null, artwork: [] };
      seasonLoads.set(sn.seasonNumber, api.mediuxSeason(item.id, sn.mediuxId, sn.seasonNumber)
        .then((res) => {
          seasonArt[sn.seasonNumber] = { loading: false, error: null, artwork: res.artwork };
          return checkDisk(res.artwork);
        })
        .catch((e) => {
          seasonArt[sn.seasonNumber] = { loading: false, error: e.message, artwork: [] };
          seasonLoads.delete(sn.seasonNumber); // let a later open try again
        }));
    }
    return seasonLoads.get(sn.seasonNumber);
  }

  // ---- Save one creator's season art for every season -----------------------
  // Loads any seasons not opened yet, then queues that creator's images of
  // the current kind from all of them as one job (same confirm, skip-saved
  // and overwrite rules as the per-season button). "missing" saves only
  // those whose files are not on disk yet. Follows the language filter,
  // like everything else in this view.
  let loadingAll = $state(null); // `${kind}|${creator}|${mode}` while seasons load
  const allKey = (kind, creator, mode) => `${kind}-${mode}|${creator}`;

  function creatorArt(creator, kind) {
    return info.seasons.flatMap((sn) =>
      artFor(seasonArt[sn.seasonNumber]?.artwork, kind).filter((a) => (a.creator ?? 'Unknown creator') === creator));
  }
  const allSeasonsLoaded = () => info.seasons.every((sn) => seasonArt[sn.seasonNumber] && !seasonArt[sn.seasonNumber].loading);

  async function saveCreatorAllSeasons(creator, kind, mode = 'all') {
    const key = allKey(kind, creator, mode);
    if (loadingAll || downloads.jobFor(groupKey(key))) return;
    loadingAll = `${kind}|${creator}|${mode}`;
    try {
      await Promise.all(info.seasons.map((sn) => loadSeason(sn)));
      if (mode === 'missing') await checkDisk(creatorArt(creator, kind));
    } finally {
      loadingAll = null;
    }
    const failed = info.seasons.filter((sn) => seasonArt[sn.seasonNumber]?.error).map((sn) => seasonLabel(sn.seasonNumber));
    if (failed.length) toasts.error(`Could not load ${failed.join(', ')} from Mediux; those seasons are left out.`);
    const art = creatorArt(creator, kind);
    const noun = kindOf(kind).title.toLowerCase();
    if (art.length === 0) { toasts.error(`No ${noun} by ${creator} to save.`); return; }
    const seasons = [...new Set(art.map((a) => a.season))].sort((a, b) => a - b);
    const span = seasons.length === 1 ? seasonLabel(seasons[0])
      : `${seasons.length} seasons (${seasons.map((n) => (n === 0 ? 'Specials' : n)).join(', ')})`;
    const label = `${creator}'s ${noun}, ${span}`;
    if (mode === 'missing') saveMissing(key, label, art);
    else saveGroup(key, label, art);
  }

  function toggleSeason(sn) {
    const next = new Set(openSeasons);
    if (next.has(sn.seasonNumber)) next.delete(sn.seasonNumber);
    else { next.add(sn.seasonNumber); loadSeason(sn); }
    openSeasons = next;
  }

  // Load what the current Artwork view needs.
  $effect(() => {
    if (!info || view === 'sets') return;
    if (MEDIUX_TITLE_KINDS.includes(view)) untrack(() => loadTitleArt());
  });

  // Opened on a season (Show Local's "On Mediux" tiles): open it once.
  let seasonOpened = false;
  $effect(() => {
    if (seasonOpened || !info || initialSeason == null || view === 'sets') return;
    const sn = info.seasons.find((s) => s.seasonNumber === initialSeason);
    seasonOpened = true;
    if (sn) untrack(() => { openSeasons = new Set([sn.seasonNumber]); loadSeason(sn); });
  });

  const langOk = (a) => langFilter === 'all' || (a.language ?? '') === langFilter;

  function artFor(list, kind) {
    return (list ?? []).filter((a) => a.kind === kind && langOk(a));
  }

  // Groups artwork by creator, preferred languages first within the list.
  function byCreator(list) {
    const map = new Map();
    for (const a of list) {
      const c = a.creator ?? 'Unknown creator';
      if (!map.has(c)) map.set(c, []);
      map.get(c).push(a);
    }
    return [...map.entries()].map(([creator, assets]) => ({ creator, assets }));
  }

  // ---- Grouping a Set's artwork ---------------------------------------------
  function pad(n) { return String(n).padStart(2, '0'); }
  function seasonLabel(n) { return n === 0 ? 'Specials' : `Season ${n}`; }

  // [{ key, label, kind, assets, collapsible }]
  function setGroups(set, detail) {
    const art = detail.artwork.filter(langOk);
    const out = [];
    const own = art.filter((a) => !a.movie);
    for (const k of MEDIUX_KINDS) {
      const assets = own.filter((a) => a.kind === k.id);
      if (assets.length === 0) continue;
      if (k.id === 'titlecard') {
        const seasons = [...new Set(assets.map((a) => a.season))].sort((a, b) => a - b);
        for (const sn of seasons) {
          out.push({
            key: `set:${set.id}|tc|${sn}`, kind: k, collapsible: true,
            label: `Title cards · ${seasonLabel(sn)}`, assets: assets.filter((a) => a.season === sn)
          });
        }
      } else {
        out.push({ key: `set:${set.id}|${k.id}`, kind: k, label: k.title, assets });
      }
    }
    // A Collection Set's films, each saved to its own folder.
    const films = new Map();
    for (const a of art.filter((x) => x.movie)) {
      const id = a.movie.mediuxId;
      if (!films.has(id)) films.set(id, { movie: a.movie, assets: [] });
      films.get(id).assets.push(a);
    }
    for (const { movie, assets } of films.values()) {
      out.push({
        key: `set:${set.id}|film|${movie.mediuxId}`, kind: kindOf('poster'), film: movie,
        label: `${movie.title}${movie.year ? ` (${movie.year})` : ''}`, assets
      });
    }
    return out;
  }

  let openGroups = $state(new Set());
  function toggleGroup(key) {
    const next = new Set(openGroups);
    if (next.has(key)) next.delete(key); else next.add(key);
    openGroups = next;
  }

  // ---- Labels, names and saving ---------------------------------------------
  function assetLabel(a) {
    const film = a.movie ? `${a.movie.title} · ` : '';
    if (a.kind === 'titlecard') return `S${pad(a.season)}E${pad(a.episode)}${a.episodeTitle ? ` · ${a.episodeTitle}` : ''}`;
    if (a.kind === 'seasonPoster') return seasonLabel(a.season);
    if (a.kind === 'seasonBackdrop') return `${seasonLabel(a.season)} backdrop`;
    return film + (kindOf(a.kind)?.single ?? a.kind);
  }

  function fileName(a) {
    const film = a.movie ? `${a.movie.title}/` : '';
    switch (a.kind) {
      case 'seasonPoster': return `Season${pad(a.season)}.jpg`;
      case 'seasonBackdrop': return `Season${pad(a.season)}_background.jpg`;
      case 'titlecard': return `Season ${pad(a.season)}/S${pad(a.season)}E${pad(a.episode)}.jpg`;
      default: return film + (kindOf(a.kind)?.file ?? '');
    }
  }

  function cellTitle(a) {
    const files = diskOf(a);
    const parts = [files?.length ? `Already on disk as ${files[0].name}` : `Save as ${fileName(a)}`];
    if (a.creator) parts.push(`by ${a.creator}`);
    if (a.language) parts.push(langName(a.language));
    if (a.width && a.height) parts.push(`${a.width}×${a.height}`);
    return parts.join(' · ');
  }

  // Saves run in the app-wide download queue, so they carry on (and stay
  // visible) after this gallery is closed. Per-asset state lives there too:
  // 'queued' | 'saving' | 'saved' | 'failed', or undefined.
  const statusKey = (a) => `mediux:${a.id}`;
  const statusOf = (a) => downloads.status[statusKey(a)];
  const busy = (a) => statusOf(a) === 'saving' || statusOf(a) === 'queued';
  // Queue group keys are scoped to this title.
  const groupKey = (key) => `${mediaType}:${item.id}:${key}`;

  // Flip: mirrors the one image that is clicked next (see FlipButton). The
  // buttons that save several images never flip.
  let mirror = $state(false);
  function takeFlip(e) {
    const flip = mirror || e.altKey;
    if (flip) mirror = false;
    return flip;
  }

  function payload(a, flip) {
    return {
      assetId: a.id,
      ext: a.ext,
      kind: a.kind,
      season: a.season ?? null,
      episode: a.episode ?? null,
      mediaType,
      title: item.title,
      year: item.year,
      tmdbId: item.id,
      movieMediuxId: a.movie?.mediuxId ?? null,
      flip
    };
  }

  // One queue item. Bulk items share the job's overwrite / keep-both answer
  // (memo) and report through the job's summary toast; a single save
  // toasts its own result.
  function queueItem(a, bulk, flip = false) {
    const rearm = () => { if (flip) mirror = true; };
    return {
      key: statusKey(a),
      name: `${fileName(a)}${flip ? ' (flipped)' : ''}`,
      run: async (memo) => {
        try {
          const res = await saveWithConflictPrompt(api.mediuxDownload, payload(a, flip), { memo: bulk ? memo : null });
          if (!res) { rearm(); return 'cancelled'; }
          disk.saved(slotFor(a), res);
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

  function saveOne(a, flip) {
    downloads.enqueue({ label: `Mediux · ${item.title}`, items: [queueItem(a, false, flip)], onFinish: () => {} });
  }

  function unsaved(assets) {
    return assets.filter((a) => statusOf(a) !== 'saved');
  }

  function saveGroup(key, label, all) {
    if (downloads.jobFor(groupKey(key))) return; // already queued or running
    if (all.length === 0) return;
    const pending = unsaved(all);
    const replaceNote = 'If any file already exists you will be asked once whether to overwrite or keep both.';

    // Images already saved this session (green tick) are skipped, unless
    // every one is saved, in which case offer to save them all again.
    let assets;
    let question;
    if (pending.length === 0) {
      assets = all;
      question = `All ${all.length} files from ${label} are already saved.\nSave them all again?`;
    } else if (pending.length < all.length) {
      assets = pending;
      question =
        `Save the ${pending.length} files from ${label} that are not saved yet?\n` +
        `The ${all.length - pending.length} already saved (green tick) will be skipped.\n${replaceNote}`;
    } else {
      assets = all;
      question = `Save all ${all.length} files from ${label}?\n${replaceNote}`;
    }
    if (!window.confirm(question)) return;

    downloads.enqueue({
      label: `${item.title} · ${label.replace(/^"|"$/g, '')}`,
      groupKey: groupKey(key),
      items: assets.map((a) => queueItem(a, true))
    });
  }

  // "Save set" on a collapsed Set loads its artwork first.
  async function saveSet(set) {
    const detail = await loadSet(set.id) ?? setDetails[set.id]?.detail;
    if (!detail) { toasts.error(`Could not load "${set.title}" from Mediux.`); return; }
    saveGroup(`set:${set.id}`, `"${set.title}"`, detail.artwork.filter(langOk));
  }

  function saveLabel(assets, fullLabel) {
    const pending = unsaved(assets);
    if (assets.length > 0 && pending.length === 0) return 'All saved';
    // Not saved this session but already on disk: saving them again means
    // replacing files, so the button keeps its plain label ("Save missing"
    // is the way to fill the gaps).
    const notOnDisk = pending.filter((a) => !diskOf(a)?.length);
    if (notOnDisk.length === 0) return fullLabel;
    if (pending.length < assets.length) return `Save ${pending.length} remaining`;
    return fullLabel;
  }

  // ---- Save missing ---------------------------------------------------------
  // Counts distinct files (slots): two creators' S12E01 are one file. A slot
  // is missing when the local store has no file for it and nothing in this
  // session has saved or queued it; the first image for a missing slot is
  // the one saved.
  function diskStats(assets) {
    const first = new Map();
    for (const a of assets) {
      const k = slotKey(slotOf(slotFor(a)));
      if (!first.has(k)) first.set(k, []);
      first.get(k).push(a);
    }
    let onDisk = 0;
    let unknown = 0;
    const missing = [];
    for (const group of first.values()) {
      const files = diskOf(group[0]);
      const st = group.map(statusOf);
      if (files === undefined || files === null) unknown++;
      else if (files.length > 0 || st.includes('saved')) onDisk++;
      else if (!st.includes('queued') && !st.includes('saving')) missing.push(group[0]);
    }
    return { slots: first.size, onDisk, unknown, missing };
  }

  function saveMissing(key, label, assets) {
    if (downloads.jobFor(groupKey(key))) return;
    const { missing, onDisk, unknown } = diskStats(assets);
    if (missing.length === 0) {
      toasts.success(unknown ? `Could not check the local store for ${label}.` : `Everything from ${label} is already on disk.`);
      return;
    }
    const n = missing.length;
    const skip = onDisk === 0 ? 'None of them is on disk yet.'
      : `The ${onDisk} already on disk will be skipped.`;
    if (!window.confirm(`Save the ${n} missing ${n === 1 ? 'file' : 'files'} from ${label}?\n${skip}`)) return;
    downloads.enqueue({
      label: `${item.title} · ${label.replace(/^"|"$/g, '')} (missing)`,
      groupKey: groupKey(key),
      items: missing.map((a) => queueItem(a, true))
    });
  }

  // "Save missing" on a Set loads its artwork (and what is on disk) first.
  let checkingSet = $state(null);
  async function saveSetMissing(set) {
    checkingSet = set.id;
    try {
      const detail = await loadSet(set.id) ?? setDetails[set.id]?.detail;
      if (!detail) { toasts.error(`Could not load "${set.title}" from Mediux.`); return; }
      await checkDisk(detail.artwork);
      saveMissing(`set:${set.id}|missing`, `"${set.title}"`, detail.artwork.filter(langOk));
    } finally {
      checkingSet = null;
    }
  }

  function missingLabel(stats, fallback = 'Save missing') {
    if (stats.unknown > 0) return fallback;
    return stats.missing.length ? `Save ${stats.missing.length} missing` : 'All on disk';
  }

  function setGrid(id) {
    localGrid = id;
    onGridSizeChange?.(id);
  }

  function setView(v) {
    view = v;
  }

  // What the view holds: images of a title kind, else sets or seasons.
  const count = $derived.by(() => {
    if (loading || !info) return '';
    const plural = (n, one) => (n ? `${n} ${one}${n === 1 ? '' : 's'}` : '');
    if (view === 'sets') return plural(visibleSets.length, 'set');
    if (!MEDIUX_TITLE_KINDS.includes(view)) return plural(info.seasons.length, 'season');
    return titleArt && !titleArt.loading ? plural(artFor(titleArt.artwork, view).length, 'image') : '';
  });
  const viewTitle = $derived(view === 'sets' ? 'Sets' : (kindOf(view)?.title ?? view));

  function onWindowKeydown(e) {
    if (covered || viewing) return;
    if (dialog.open) return; // the overwrite dialog owns the keyboard
    if (e.key === 'Escape') { onClose?.(); return; }
    if (e.ctrlKey && !e.metaKey && !e.altKey) {
      const gs = GRID_SIZES.find((g) => g.shortcut === e.key);
      if (gs) { e.preventDefault(); setGrid(gs.id); }
    }
  }

  // Thumbnail fallback: if the w300 AVIF is missing, show the original.
  function thumbError(e, a) {
    const img = e.currentTarget;
    if (img.dataset.fallback) return;
    img.dataset.fallback = '1';
    img.src = mediuxImage.original(a);
  }

  const formatCount = (n) => (n >= 1000 ? `${(n / 1000).toFixed(n >= 10000 ? 0 : 1)}k` : String(n));
</script>

<svelte:window onkeydown={onWindowKeydown} />

<div class="gallery" use:swipeBack={{ onBack: () => onClose?.(), enabled: !dialog.open && !covered && !viewing }}>
  <header class="g-head">
    <button class="btn btn-ghost back" onclick={() => onClose?.()}>
      <Icon name="back" size={16} /> Back
    </button>

    <GalleryTitle source="mediux" name="Mediux" heading={viewTitle} {item} {count}
      href={mediuxUrl(mediaType, item.id)} linkTitle="This title on Mediux" page={!loading && onMediux && !!info} />

    <div class="g-controls">
      {#if mirror}
        <span class="save-hint mirror-hint pointer-only">Click an image to flip and save it</span>
        <span class="save-hint mirror-hint touch-only">Tap an image to flip and save it</span>
      {:else}
        <span class="tertiary save-hint pointer-only">Click an image to save it · Alt-click to flip and save</span>
        <span class="tertiary save-hint touch-only">Tap an image to save it · swipe right to go back</span>
      {/if}
      <FlipButton bind:active={mirror} />
      <Segment small label="Image size" value={localGrid} onChange={setGrid}
        items={GRID_SIZES.map((g) => ({ id: g.id, title: g.name, hint: `${g.name} (Ctrl+${g.shortcut})` }))} />
    </div>

    {#if !loading && info}
      <div class="chips">
        <button class="chip" class:active={view === 'sets'} onclick={() => setView('sets')}>
          Sets <span class="chip-count">{sets.length}</span>
        </button>
        <span class="chip-sep" aria-hidden="true"></span>
        {#each viewKinds as k (k.id)}
          <button class="chip" class:active={view === k.id} onclick={() => setView(k.id)}>{k.title}</button>
        {/each}
      </div>
      <div class="chips">
        <span class="tertiary chips-label">Language</span>
        <button class="chip" class:active={langFilter === 'all'} onclick={() => (langFilter = 'all')}>All</button>
        {#each setLanguages as l (l.code)}
          <button class="chip" class:active={langFilter === l.code} onclick={() => (langFilter = l.code)}>
            {langName(l.code || null)} <span class="chip-count">{l.count}</span>
          </button>
        {/each}
        {#if view === 'sets'}
          <label class="sort tertiary">
            Sort
            <select bind:value={sortBy}>
              <option value="preferred">Preferred languages</option>
              <option value="newest">Newest</option>
              <option value="downloads">Most downloaded</option>
            </select>
          </label>
        {/if}
      </div>
    {/if}
  </header>

  <div class="g-body">
    {#if loading}
      <GridSkeleton sets={!MEDIUX_TITLE_KINDS.includes(view)} ratio={kindOf(view)?.ratio}
        columns={mediuxColumnCount(localGrid, view, viewport.phone)} label="Loading from Mediux" />
    {:else if error}
      <div class="empty-notice is-error">
        <div class="en-heading"><Icon name="alert" size={18} /> Error</div>
        <div class="en-title">Could not load '{item.title}' from Mediux</div>
        <div class="en-sub muted">{error}</div>
        <button class="btn en-toggle" onclick={load}>Try again</button>
      </div>
    {:else if !onMediux || !info}
      <div class="empty-notice">
        <div class="en-title">'{item.title}' is not on Mediux yet</div>
        <div class="en-sub muted">
          Titles are added on the <a href="https://mediux.io" target="_blank" rel="noopener noreferrer">Mediux site</a>.
        </div>
      </div>
    {:else if view === 'sets'}
      {#if sets.length === 0}
        <div class="empty-notice">
          <div class="en-title">No sets for '{item.title}' on Mediux yet</div>
          <div class="en-sub muted">Artwork outside sets is under the kinds above, such as Posters.</div>
        </div>
      {:else if visibleSets.length === 0}
        <div class="center tertiary">No sets in {langName(langFilter || null)}.</div>
      {/if}

      {#each visibleSets as set (set.id)}
        {@const open = openSets.has(set.id)}
        {@const st = setDetails[set.id]}
        {@const prog = downloads.jobFor(groupKey(`set:${set.id}`))}
        {@const missProg = downloads.jobFor(groupKey(`set:${set.id}|missing`))}
        {@const setStats = st?.detail ? diskStats(st.detail.artwork.filter(langOk)) : null}
        <section class="set">
          <div class="set-head">
            <div class="set-title">
              <button type="button" class="disclose" aria-expanded={open} onclick={() => toggleSet(set.id)}>
                <span class="chev" class:open><Icon name="chevron" size={16} /></span>
                <span class="set-name">{set.title}</span>
              </button>
              <span class="tertiary">by {set.creator}</span>
              <span class="lang-badge" class:pref={prefRank(set.language) < preferredLanguages.length}>{langName(set.language)}</span>
              {#if st?.detail?.edition}<span class="lang-badge">{st.detail.edition}</span>{/if}
              <span class="tertiary" title="Downloads on Mediux">↓ {formatCount(set.downloadCount ?? 0)}</span>
              <a class="tertiary ext arrow" href={set.url} target="_blank" rel="noopener noreferrer" title="This set on Mediux" aria-label="This set on Mediux">↗</a>
              {#if setStats && setStats.unknown === 0 && setStats.onDisk > 0}
                <span class="disk-count" title="Files from this set already in the local store">{setStats.onDisk} of {setStats.slots} on disk</span>
              {/if}
            </div>
            <span class="set-actions">
            {#if !setStats || setStats.unknown > 0 || (setStats.onDisk > 0)}
              <button class="btn" disabled={!!missProg || !!prog || st?.loading || checkingSet === set.id || setStats?.missing.length === 0 && setStats?.unknown === 0}
                title="Save only the images whose files are not in the local store yet"
                onclick={() => saveSetMissing(set)}>
                {#if missProg?.queued}Queued…
                {:else if missProg}Saving {missProg.done}/{missProg.total}…
                {:else if checkingSet === set.id}<span class="mini-spinner"></span> Checking…
                {:else if setStats && setStats.unknown === 0 && setStats.missing.length === 0}<Icon name="check" size={14} /> All on disk
                {:else}<Icon name="download" size={14} /> {setStats ? missingLabel(setStats) : 'Save missing'}{/if}
              </button>
            {/if}
            <button class="btn" disabled={!!prog || !!missProg || st?.loading} onclick={() => saveSet(set)}>
              {#if prog?.queued}
                Queued…
              {:else if prog}
                Saving {prog.done}/{prog.total}…
              {:else if st?.detail}
                <Icon name={unsaved(st.detail.artwork).length === 0 ? 'check' : 'download'} size={14} />
                {saveLabel(st.detail.artwork.filter(langOk), 'Save set')}
              {:else}
                <Icon name="download" size={14} /> Save set
              {/if}
            </button>
            </span>
          </div>

          {#if open}
            {#if !st || st.loading}
              <div class="inline-load"><span class="mini-spinner"></span> Loading set…</div>
            {:else if st.error}
              <div class="tertiary inline-load">{st.error}</div>
            {:else}
              {@const setAll = setGroups(set, st.detail).flatMap((g) => g.assets)}
              {#each setGroups(set, st.detail) as g (g.key)}
                {#if g.collapsible}
                  {@const groupOpen = openGroups.has(g.key)}
                  <button type="button" class="disclose group-toggle" aria-expanded={groupOpen} onclick={() => toggleGroup(g.key)}>
                    <span class="chev" class:open={groupOpen}><Icon name="chevron" size={14} /></span>
                    <span class="group-label-text">{g.label}</span>
                    <span class="season-count">{g.assets.length}</span>
                  </button>
                  {#if groupOpen}{@render grid(g.assets, g.kind, false, true, setAll)}{/if}
                {:else}
                  <div class="group-label tertiary">
                    {g.label}
                    {#if g.film}<span class="film-note">saved to this film's folder</span>{/if}
                  </div>
                  {@render grid(g.assets, g.kind, false, true, setAll)}
                {/if}
              {/each}
              {#if setGroups(set, st.detail).length === 0}
                <div class="tertiary inline-load">Nothing in this set matches the language filter.</div>
              {/if}
            {/if}
          {/if}
        </section>
      {/each}
    {:else if MEDIUX_TITLE_KINDS.includes(view)}
      {@const k = kindOf(view)}
      {#if !titleArt || titleArt.loading}
        <GridSkeleton ratio={k.ratio} columns={mediuxColumnCount(localGrid, k.id, viewport.phone)} label="Loading from Mediux" />
      {:else if titleArt.error}
        <div class="center tertiary">{titleArt.error}</div>
      {:else}
        {@const list = artFor(titleArt.artwork, view)}
        {#if list.length === 0}
          <div class="center tertiary">Mediux has no {k.title.toLowerCase()} for this title{langFilter !== 'all' ? ` in ${langName(langFilter || null)}` : ''}.</div>
        {:else}
          <section class="set">
            <div class="set-head">
              <div class="set-title">
                <span class="set-name">{k.title}</span>
                <span class="tertiary">{list.length} from {byCreator(list).length} {byCreator(list).length === 1 ? 'creator' : 'creators'}, newest first</span>
              </div>
            </div>
            <OnDiskStrip files={diskOf({ kind: view })} noun={k.single.toLowerCase()} />
            {@render grid(list, k, true, false)}
          </section>
        {/if}
      {/if}
    {:else}
      {@const k = kindOf(view)}
      <!-- Season kinds: one collapsible row per season, loaded on open. -->

      {#if info.seasons.length === 0}
        <div class="center tertiary">Mediux lists no seasons for this show.</div>
      {/if}
      <section class="set">
        <div class="seasons-list">
          {#each info.seasons as sn (sn.mediuxId)}
            {@const open = openSeasons.has(sn.seasonNumber)}
            {@const st = seasonArt[sn.seasonNumber]}
            {@const list = st ? artFor(st.artwork, view) : []}
            <div class="season">
              <div class="season-head">
                <button type="button" class="disclose" aria-expanded={open} onclick={() => toggleSeason(sn)}>
                  <span class="chev" class:open><Icon name="chevron" size={16} /></span>
                  <span class="season-name">{sn.title || seasonLabel(sn.seasonNumber)}</span>
                  {#if st && !st.loading}
                    {@const sstats = diskStats(list)}
                    <span class="tertiary season-count">{list.length} {list.length === 1 ? k.single.toLowerCase() : k.title.toLowerCase()}</span>
                    {#if list.length && sstats.unknown === 0 && sstats.onDisk > 0}
                      <span class="disk-count" title="Files for this season already in the local store">{sstats.onDisk} of {sstats.slots} on disk</span>
                    {/if}
                  {/if}
                </button>
              </div>
              {#if open}
                <div class="season-body">
                  {#if !st || st.loading}
                    <div class="inline-load"><span class="mini-spinner"></span> Loading…</div>
                  {:else if st.error}
                    <div class="tertiary inline-load">{st.error}</div>
                  {:else if list.length === 0}
                    <div class="tertiary inline-load">None on Mediux{langFilter !== 'all' ? ` in ${langName(langFilter || null)}` : ''}.</div>
                  {:else}
                    <!-- One row per creator, so their images can be saved together. -->
                    {#each byCreator(list) as c (c.creator)}
                      {@const key = `season:${sn.seasonNumber}|${view}|${c.creator}`}
                      {@const missKey = `season:${sn.seasonNumber}|${view}|${c.creator}|missing`}
                      {@const prog = downloads.jobFor(groupKey(key))}
                      {@const missProg = downloads.jobFor(groupKey(missKey))}
                      {@const allProg = downloads.jobFor(groupKey(allKey(view, c.creator, 'all')))}
                      {@const allMissProg = downloads.jobFor(groupKey(allKey(view, c.creator, 'missing')))}
                      {@const stats = diskStats(c.assets)}
                      {@const allLoaded = allSeasonsLoaded()}
                      {@const allStats = allLoaded ? diskStats(creatorArt(c.creator, view)) : null}
                      <div class="group-label tertiary creator-row">
                        <span>by {c.creator} · {c.assets.length}</span>
                        <span class="creator-actions">
                          {#if stats.slots > 1 && stats.unknown === 0 && stats.onDisk > 0}
                            <button class="btn compact" disabled={!!missProg || stats.missing.length === 0}
                              title={`Save only the ${k.title.toLowerCase()} for ${seasonLabel(sn.seasonNumber)} that are not on disk yet`}
                              onclick={() => saveMissing(missKey, `${c.creator} · ${seasonLabel(sn.seasonNumber)}`, c.assets)}>
                              {#if missProg}Saving {missProg.done}/{missProg.total}…
                              {:else if stats.missing.length === 0}<Icon name="check" size={12} /> All on disk
                              {:else}<Icon name="download" size={12} /> {missingLabel(stats)}{/if}
                            </button>
                          {/if}
                          {#if c.assets.length > 1}
                            <button class="btn compact" disabled={!!prog}
                              onclick={() => saveGroup(key, `${c.creator} · ${seasonLabel(sn.seasonNumber)}`, c.assets)}>
                              {#if prog}Saving {prog.done}/{prog.total}…{:else}<Icon name="download" size={12} /> {saveLabel(c.assets, `Save ${seasonLabel(sn.seasonNumber)}`)}{/if}
                            </button>
                          {/if}
                          {#if info.seasons.length > 1}
                            {#if !allStats || allStats.unknown > 0 || allStats.onDisk > 0}
                              <button class="btn compact" disabled={!!allMissProg || !!loadingAll || (allStats && allStats.unknown === 0 && allStats.missing.length === 0)}
                                title={`Save ${c.creator}'s ${k.title.toLowerCase()} for every season, skipping files already on disk`}
                                onclick={() => saveCreatorAllSeasons(c.creator, view, 'missing')}>
                                {#if allMissProg}Saving {allMissProg.done}/{allMissProg.total}…
                                {:else if loadingAll === `${view}|${c.creator}|missing`}<span class="mini-spinner"></span> Checking seasons…
                                {:else if allStats && allStats.unknown === 0 && allStats.missing.length === 0}<Icon name="check" size={12} /> All seasons on disk
                                {:else}<Icon name="download" size={12} /> {allStats && allStats.unknown === 0 ? `Save all ${allStats.missing.length} missing` : 'Save all missing'}{/if}
                              </button>
                            {/if}
                            <button class="btn compact" disabled={!!allProg || !!loadingAll}
                              title={`Save ${c.creator}'s ${k.title.toLowerCase()} for every season`}
                              onclick={() => saveCreatorAllSeasons(c.creator, view, 'all')}>
                              {#if allProg}Saving {allProg.done}/{allProg.total}…
                              {:else if loadingAll === `${view}|${c.creator}|all`}<span class="mini-spinner"></span> Loading seasons…
                              {:else}<Icon name="download" size={12} /> {allLoaded ? saveLabel(creatorArt(c.creator, view), 'Save all seasons') : 'Save all seasons'}{/if}
                            </button>
                          {/if}
                        </span>
                      </div>
                      {@render grid(c.assets, k, false)}
                    {/each}
                  {/if}
                </div>
              {/if}
            </div>
          {/each}
        </div>
      </section>
    {/if}

    <!-- all: what the viewer goes through, when that is more than this grid (a whole set). -->
    {#snippet grid(assets, kind, showCreator, badges = true, all = assets)}
      <div class="grid" style={`grid-template-columns: repeat(${mediuxColumnCount(localGrid, kind.id, viewport.phone)}, 1fr);`}>
        {#each assets as a (a.id)}
          <div class="cell-wrap">
           <div class="tile" data-image={a.id}>
            <button
              class="cell"
              class:mirrored={mirror}
              class:saved={statusOf(a) === 'saved'}
              class:failed={statusOf(a) === 'failed'}
              class:have={badges && !!diskOf(a)?.length && statusOf(a) !== 'saved'}
              disabled={busy(a)}
              onclick={(e) => saveOne(a, takeFlip(e))}
              title={cellTitle(a)}
            >
              <img
                src={mediuxImage.thumb(a)}
                alt={assetLabel(a)}
                loading="lazy"
                style={`aspect-ratio: ${kindOf(a.kind)?.ratio ?? kind.ratio}; background-image: url(${mediuxImage.placeholder(a)});`}
                onerror={(e) => thumbError(e, a)}
              />
              <span class="label">{assetLabel(a)}</span>
              {#if statusOf(a)}<StatusMark tile status={statusOf(a)} />{/if}
              {#if badges && diskOf(a)?.length && statusOf(a) !== 'saved'}
                <span class="on-disk" title={`Already on disk as ${diskOf(a)[0].name}`}><Icon name="folder" size={11} /> On disk</span>
              {/if}
            </button>
            <ZoomButton label={assetLabel(a)} onclick={() => viewLarge(all, all.indexOf(a))} />
           </div>
            {#if showCreator && a.creator}
              <div class="credit tertiary" title={a.language ? langName(a.language) : ''}>by {a.creator}{a.language ? ` · ${a.language === 'xx' ? 'textless' : a.language}` : ''}</div>
            {/if}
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
  /* The page uses viewport-fit=cover (v1.15) so the iOS home-screen app
     fills the status-bar area. A full-screen overlay must therefore pad its
     header past the notch / status bar itself, or the Back button ends up
     hidden under the clock. */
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
  .chip-sep { width: 1px; height: 18px; background: var(--border); margin: 0 4px; }
  .chips-label { font-size: 11px; text-transform: uppercase; letter-spacing: 0.04em; margin-right: 2px; }
  .sort { margin-left: auto; display: inline-flex; align-items: center; gap: 6px; font-size: 12px; }
  .sort select {
    background: var(--bg-input); border: 1px solid var(--border); color: var(--text);
    border-radius: var(--radius-sm); padding: 3px 6px; font-size: 12px;
  }

  .g-body {
    flex: 1; overflow-y: auto; padding: 20px;
    padding-bottom: max(20px, env(safe-area-inset-bottom));
    -webkit-overflow-scrolling: touch;
  }
  .center { display: flex; align-items: center; justify-content: center; height: 60vh; text-align: center; }
  .inline-load { display: flex; align-items: center; gap: 8px; padding: 12px 0 4px 22px; font-size: 13px; }

  .set {
    background: var(--bg-elevated); border: 1px solid var(--border-subtle);
    border-radius: var(--radius); padding: 14px 16px 18px; margin-bottom: 18px;
  }
  .set-head { display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap; margin-bottom: 6px; }
  .set-title { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; font-size: 13px; }
  .set-name { font-size: 15px; font-weight: 600; }
  .ext { text-decoration: none; white-space: nowrap; }
  .ext:hover { color: var(--text); }
  .arrow { font-size: 16px; line-height: 1; padding: 8px; margin: -8px; }
  .set-head .btn { gap: 6px; }
  .lang-badge {
    font-size: 11px; padding: 1px 8px; border-radius: 999px;
    border: 1px solid var(--border); color: var(--text-secondary);
  }
  .lang-badge.pref { border-color: var(--accent); color: var(--text); }

  .group-label { font-size: 12px; text-transform: uppercase; letter-spacing: 0.04em; margin: 14px 0 8px; }
  .film-note { margin-left: 8px; text-transform: none; letter-spacing: 0; opacity: 0.8; }
  .creator-row { display: flex; align-items: center; justify-content: space-between; gap: 10px; text-transform: none; letter-spacing: 0; flex-wrap: wrap; }
  .creator-actions { display: inline-flex; gap: 8px; flex-wrap: wrap; }

  /* Disclosure toggles (Set, season, title-card season) */
  .disclose {
    display: inline-flex; align-items: center; gap: 6px;
    background: transparent; border: none; color: var(--text);
    padding: 2px 0; text-align: left; cursor: pointer;
  }
  .disclose:hover .set-name, .disclose:hover .season-name, .disclose:hover .group-label-text { color: #fff; }
  .chev { display: inline-flex; color: var(--text-secondary); transform: rotate(-90deg); transition: transform 0.15s; }
  .chev.open { transform: rotate(0deg); }

  .seasons-list { border-top: 1px solid var(--border-subtle); }
  .season { border-bottom: 1px solid var(--border-subtle); }
  .season:last-child { border-bottom: none; }
  .season-head {
    display: flex; align-items: center; justify-content: space-between; gap: 12px;
    padding: 8px 0 8px 6px; flex-wrap: wrap;
  }
  .season-name { font-size: 14px; font-weight: 500; }
  .season-count { font-size: 12px; margin-left: 4px; }
  .season-body { padding: 4px 0 14px 22px; }
  .btn.compact { padding: 4px 10px; font-size: 12px; gap: 5px; }

  .group-toggle {
    margin: 14px 0 8px; font-size: 12px; text-transform: uppercase; letter-spacing: 0.04em;
    color: var(--text-tertiary);
  }
  .group-toggle .season-count { text-transform: none; opacity: 0.8; }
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
  /* Artwork keeps its own shape (Mediux: don't stretch or crop). The
     blurred placeholder fills the box until the thumbnail arrives. */
  .cell img {
    width: 100%; display: block; border-radius: 8px;
    object-fit: contain; background-color: var(--bg-input);
    background-size: contain; background-position: center; background-repeat: no-repeat;
  }
  .credit {
    font-size: 11px; margin-top: 4px; padding: 0 2px;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .label {
    position: absolute; left: 6px; right: max(20%, 34px); bottom: 8px; /* clear of the magnifying glass */
    background: rgba(0,0,0,0.72); color: #fff; font-size: 11px; font-weight: 500;
    padding: 3px 7px; border-radius: 6px; text-align: left;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    opacity: 0; transition: opacity 0.2s;
  }
  /* Hover effects only where a real pointer exists. On iOS a :hover rule
     that reveals hidden content (the label fading in) makes WebKit treat
     the first tap as a hover and swallow the click, so saving needed a
     second tap. */
  @media (hover: hover) {
    .tile:hover { transform: scale(1.03); }
    .tile:hover .cell { border-color: rgba(255,255,255,0.3); }
    .tile:hover .label { opacity: 1; }
  }
  .cell:active:not(.saved):not(.failed) { border-color: var(--accent); }

  .touch-only { display: none; }
  @media (hover: none) and (pointer: coarse) {
    .touch-only { display: inline; }
    .pointer-only { display: none; }
  }
  /* A file for this image's slot is already in the local store. */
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
  .disk-count {
    font-size: 11px; padding: 1px 8px; border-radius: 999px;
    border: 1px solid color-mix(in srgb, var(--accent) 55%, transparent); color: var(--text-secondary);
  }
  .set-actions { display: inline-flex; gap: 8px; flex-wrap: wrap; }

  /* Phones: tighter gutters, so the larger tiles get the space. */
  @media (max-width: 640px) {
    .g-body { padding: 12px max(12px, env(safe-area-inset-right)) max(16px, env(safe-area-inset-bottom)) max(12px, env(safe-area-inset-left)); }
    .grid { gap: 8px; }
    .set { padding: 12px 10px 14px; }
    .season-body { padding-left: 4px; }
    .sort { margin-left: 0; }
  }

  .empty-notice {
    max-width: 560px; margin: 48px auto; padding: 24px 20px;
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
</style>
