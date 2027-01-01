<script>
  import { downloads } from '../stores/downloads.svelte.js';
  import { api } from '../api.js';
  import { fadeIn } from '../fadeIn.js';
  import { toasts } from '../stores/toast.svelte.js';
  import { dialog } from '../stores/dialog.svelte.js';
  import { saveWithConflictPrompt } from '../saveConflict.js';
  import { GRID_SIZES, columnCount, ASPECT_RATIO } from '../constants.js';
  import Icon from './Icon.svelte';
  import Segment from './Segment.svelte';
  import StatusMark from './StatusMark.svelte';
  import SourceBadge from './SourceBadge.svelte';
  import ZoomButton from './ZoomButton.svelte';
  import ImageViewer from './ImageViewer.svelte';
  import GridSkeleton from './GridSkeleton.svelte';
  import FlipButton from './FlipButton.svelte';
  import OnDiskStrip from './OnDiskStrip.svelte';
  import NewSavesBar from './NewSavesBar.svelte';
  import { diskSlots } from '../stores/diskSlots.svelte.js';
  import { tmdbUrl } from '../links.js';
  import { swipeBack, bindHistoryBack } from '../backNavigation.js';
  import { untrack } from 'svelte';
  import { viewport } from '../stores/viewport.svelte.js';

  let { item, mediaType, imageType, gridSize = 'medium', onClose, onGridSizeChange,
    // Update buttons for artwork just saved. `covered`: the update dialog is
    // open on top, and owns the keyboard and swipes.
    servers = {}, covered = false, onUpdate } = $props();

  // Browser back (edge swipe, Android back, trackpad swipe, mouse back
  // button) returns to the results instead of leaving the app.
  $effect(() => untrack(() => bindHistoryBack(() => onClose?.())));

  let images = $state([]);
  let loading = $state(true);
  let error = $state(null);
  let localGrid = $state(gridSize);

  // What is in the local store for this image type. All of a title's
  // posters (or backdrops, or logos) save to one file, so the strip above
  // the grid shows that file rather than a badge on every tile.
  const disk = untrack(() => diskSlots({ mediaType, tmdbId: item.id, title: item.title, year: item.year }));
  $effect(() => { disk.check([{ kind: imageType }]); });
  // For collections, the destination is ambiguous; ask once, then remember.

  const columns = $derived(columnCount(localGrid, imageType, viewport.phone));

  // Thumbnail size from the rendered tile width: w342 was fine for desktop
  // tiles, but the larger phone tiles (a full-width backdrop is ~370 CSS px,
  // ~1100 device px on a 3x iPhone) came out soft. Density is capped at 2x
  // to keep the grid light; the server caches each size separately.
  let innerWidth = $state(typeof window === 'undefined' ? 1200 : window.innerWidth);
  // A thumbnail shown up to ~30% larger than its pixel width still looks
  // fine, so only step up when a tile clearly needs it.
  const UPSCALE_OK = 1.3;
  const thumbSize = $derived.by(() => {
    const gutter = viewport.phone ? 24 : 40;  // .g-body side padding
    const gap = viewport.phone ? 8 : 16;      // .grid gap
    const tile = (innerWidth - gutter - gap * (columns - 1)) / columns;
    const px = tile * Math.min(2, (typeof window !== 'undefined' && window.devicePixelRatio) || 1);
    return px <= 342 * UPSCALE_OK ? 'w342' : px <= 500 * UPSCALE_OK ? 'w500' : 'w780';
  });
  const ratio = $derived(ASPECT_RATIO[imageType]);

  const siteUrl = $derived(tmdbUrl(mediaType, item.id, imageType));
  const siteTitle = $derived(`This title's ${tabTitle.toLowerCase()} on TMDB`);

  const tabTitle = $derived(
    imageType === 'poster' ? 'Posters' : imageType === 'backdrop' ? 'Backdrops' : 'Logos'
  );

  $effect(() => {
    load();
  });

  async function load() {
    loading = true;
    error = null;
    try {
      // Collections have their own TMDB endpoint (/collection/{id}/images);
      // asking for them as a movie looked up an unrelated (or no) movie.
      const res = await api.images(mediaType, item.id);
      images =
        imageType === 'poster' ? res.posters
        : imageType === 'backdrop' ? res.backdrops
        : res.logos;
    } catch (e) {
      error = e.message;
    } finally {
      loading = false;
    }
  }

  function setGrid(id) {
    localGrid = id;
    onGridSizeChange?.(id);
  }

  function onWindowKeydown(e) {
    if (covered || viewing) return;
    if (dialog.open) return; // the choice dialog owns the keyboard
    if (e.key === 'Escape') { onClose?.(); return; }
    // Control + 1..4 sets grid size (faithful to desktop).
    if (e.ctrlKey && !e.metaKey && !e.altKey) {
      const gs = GRID_SIZES.find((g) => g.shortcut === e.key);
      if (gs) { e.preventDefault(); setGrid(gs.id); }
    }
  }

  // Mirror toggle: arms a one-off flip for touch devices (no Option key).
  // While on, thumbnails show mirrored so the result is visible before
  // saving; the next save flips and then the toggle turns itself off. A
  // cancelled or failed save leaves it on so the user can try again.
  let mirror = $state(false);

  // The image shown large over the gallery: { items, index } or null.
  let viewing = $state(null);
  function view(index) {
    viewing = {
      index,
      items: images.map((im) => ({
        key: im.filePath, shape: imageType,
        // Logos are drawn as PNGs of any size; w500 is TMDB's own largest.
        src: api.thumbUrl(im.filePath, imageType === 'backdrop' ? 'w1280' : imageType === 'logo' ? 'w500' : 'w780'),
        fallbacks: [api.thumbUrl(im.filePath, 'original')],
        thumb: api.thumbUrl(im.filePath, thumbSize),
        caption: tabTitle.slice(0, -1), sub: `${im.width}×${im.height}`
      }))
    };
  }

  // Saves run in the app-wide download queue, so a run of taps is saved in
  // order, the progress panel shows it, and it carries on after this
  // gallery is closed. Per-image state ('queued' | 'saving' | 'saved' |
  // 'failed') lives there too.
  const statusKey = (image) => `tmdb:${imageType}:${image.filePath}`;
  const statusOf = (image) => downloads.status[statusKey(image)];

  function handleTap(image, flip) {
    const payload = {
      imagePath: image.filePath,
      imageType,
      mediaType,
      // Collections: the server reuses the collection's existing folder
      // wherever it is, else movies/<Collection Name> (TMDB collections are
      // movie collections), so there is nothing to ask.
      collectionKind: null,
      title: item.title,
      year: item.year,
      tmdbId: item.id,
      flip
    };
    // The Flip toggle is one-off: it is used up by this tap, and comes back
    // on if the save is cancelled or fails so the user can try again.
    if (flip && mirror) mirror = false;
    const rearm = () => { if (flip) mirror = true; };

    downloads.enqueue({
      label: `TMDB · ${item.title}`,
      onFinish: () => {},
      items: [{
        key: statusKey(image),
        name: `${imageType}${flip ? ' (flipped)' : ''} · ${image.filePath.replace(/^\//, '')}`,
        run: async () => {
          try {
            const res = await saveWithConflictPrompt(api.download, payload);
            if (!res) { rearm(); return 'cancelled'; } // cancelled at the overwrite prompt
            disk.saved({ kind: imageType }, res);
            const verb = res.replaced?.length ? 'Replaced' : 'Saved';
            toasts.success(`${verb} ${res.fileName} in ${res.folder}${flip ? ' (flipped)' : ''}`);
            return 'saved';
          } catch (e) {
            rearm();
            toasts.error(`Download failed: ${e.message}`);
            return 'failed';
          }
        }
      }]
    });
  }

  // Tap saves; Alt/Option-tap flips then saves (faithful to desktop), as
  // does a tap while the Mirror toggle is on.
  function onImageClick(e, image) {
    handleTap(image, mirror || e.altKey);
  }
</script>

<svelte:window onkeydown={onWindowKeydown} bind:innerWidth />

<div class="gallery" use:swipeBack={{ onBack: () => onClose?.(), enabled: !dialog.open && !covered && !viewing }}>
  <header class="g-head">
    <button class="btn btn-ghost back" onclick={() => onClose?.()}>
      <Icon name="back" size={16} /> Back
    </button>

    <div class="g-title">
      <SourceBadge source="tmdb" href={siteUrl} title={siteTitle}>TMDB</SourceBadge>
      <span class="g-title-main">{tabTitle}</span>
      <span class="muted"> · {item.title}{item.year ? ` (${item.year})` : ''}</span>
      {#if !loading && images.length > 0}
        <span class="tertiary g-count">{images.length} {images.length === 1 ? 'image' : 'images'}</span>
      {/if}
      <a class="tertiary g-count ext" href={siteUrl} target="_blank" rel="noopener noreferrer" title={siteTitle}>View on TMDB ↗</a>
    </div>

    <div class="g-controls">
      {#if mirror}
        <span class="save-hint mirror-hint pointer-only">Click an image to flip and save it</span>
        <span class="save-hint mirror-hint touch-only">Tap an image to flip and save it</span>
      {:else}
        <span class="tertiary save-hint pointer-only">Click to save · Alt-click to flip and save</span>
        <span class="tertiary save-hint touch-only">Tap to save · swipe right to go back</span>
      {/if}
      <FlipButton bind:active={mirror} />
      <Segment small label="Image size" value={localGrid} onChange={setGrid}
        items={GRID_SIZES.map((g) => ({ id: g.id, title: g.name, hint: `${g.name} (Ctrl+${g.shortcut})` }))} />
    </div>
  </header>

  <div class="g-body">
    {#if loading}
      <GridSkeleton {columns} {ratio} label="Loading images" />
    {:else if error}
      <div class="center tertiary">{error}</div>
    {:else if images.length === 0}
      <div class="center tertiary">No {tabTitle.toLowerCase()} available for this title.</div>
    {:else}
      <OnDiskStrip files={disk.files({ kind: imageType })} noun={imageType} />
      <div class="grid" style={`grid-template-columns: repeat(${columns}, 1fr);`}>
        {#each images as image, i (image.filePath)}
        <div class="tile">
          <button
            class="cell"
            class:mirrored={mirror}
            onclick={(e) => onImageClick(e, image)}
            title={mirror ? 'Click to flip and save' : 'Click to save · Alt-click to flip and save'}
          >
            <img
              src={api.thumbUrl(image.filePath, thumbSize)}
              alt=""
              loading="lazy"
              use:fadeIn
              style={`aspect-ratio: ${ratio};`}
            />
            <span class="badge">{image.width}×{image.height}</span>
            {#if statusOf(image)}<StatusMark tile status={statusOf(image)} />{/if}
          </button>
          <ZoomButton label={`${tabTitle.slice(0, -1).toLowerCase()} ${i + 1}`} onclick={() => view(i)} />
        </div>
        {/each}
      </div>
    {/if}
  </div>

  <NewSavesBar {item} {mediaType} {...servers} {onUpdate} />
</div>

{#if viewing}
  <ImageViewer items={viewing.items} index={viewing.index} historyBack
    onIndexChange={(i) => (viewing = { ...viewing, index: i })}
    onClose={() => (viewing = null)} />
{/if}

<style>
  .gallery {
    position: fixed;
    inset: 0;
    background: var(--bg);
    display: flex;
    flex-direction: column;
    z-index: 100;
  }
  /* The page uses viewport-fit=cover (v1.15) so the iOS home-screen app
     fills the status-bar area. A full-screen overlay must therefore pad its
     header past the notch / status bar itself, or the Back button ends up
     hidden under the clock. */
  .g-head {
    display: flex;
    align-items: center;
    gap: 16px;
    padding: 14px max(20px, env(safe-area-inset-right)) 14px max(20px, env(safe-area-inset-left));
    padding-top: max(14px, calc(env(safe-area-inset-top) + 8px));
    border-bottom: 1px solid var(--border);
    background: var(--bg-elevated);
    flex-wrap: wrap;
  }
  .back { gap: 4px; }
  .g-title { flex: 1; min-width: 200px; font-size: 16px; }
  .g-title-main { font-weight: 600; }
  .g-title :global(.source-badge) { margin-right: 8px; vertical-align: 2px; }
  .g-count { margin-left: 8px; font-size: 12px; }
  .ext { text-decoration: none; white-space: nowrap; }
  .ext:hover { color: var(--text); }
  .g-controls { display: flex; align-items: center; gap: 16px; flex-wrap: wrap; }
  .save-hint { font-size: 12px; }
  .mirror-hint { color: var(--accent-text); }
  /* Preview of the flip: only the image is mirrored, not the size badge. */
  .cell.mirrored img { transform: scaleX(-1); }
  .cell.mirrored { border-color: color-mix(in srgb, var(--accent) 60%, transparent); }

  .g-body {
    flex: 1; overflow-y: auto; padding: 20px;
    padding-bottom: max(20px, env(safe-area-inset-bottom));
    -webkit-overflow-scrolling: touch;
  }
  .center { display: flex; align-items: center; justify-content: center; height: 60vh; }

  .grid { display: grid; gap: 16px; }
  .tile { position: relative; min-width: 0; transition: transform 0.2s; }
  .cell {
    position: relative;
    width: 100%;
    touch-action: manipulation;
    background: transparent;
    border: 2px solid transparent;
    border-radius: 10px;
    padding: 0;
    cursor: pointer;
    transition: border-color 0.2s;
    overflow: hidden;
  }
  .cell img {
    width: 100%;
    display: block;
    border-radius: 8px;
    object-fit: contain;
    background: var(--bg-input);
  }
  .badge {
    position: absolute;
    bottom: 8px;
    left: 8px;
    background: rgba(0,0,0,0.72);
    color: #fff;
    font-size: 11px;
    font-weight: 500;
    padding: 3px 7px;
    border-radius: 6px;
    opacity: 0;
    transition: opacity 0.2s;
  }
  /* Hover effects only where a real pointer exists. On iOS a :hover rule
     that reveals hidden content (the size badge fading in) makes WebKit
     treat the first tap as a hover and swallow the click, so saving needed
     a second tap. */
  @media (hover: hover) {
    .tile:hover { transform: scale(1.03); }
    .tile:hover .cell { border-color: rgba(255,255,255,0.3); }
    .tile:hover .badge { opacity: 1; }
  }
  .cell:active { border-color: var(--accent); }

  .touch-only { display: none; }
  @media (hover: none) and (pointer: coarse) {
    .touch-only { display: inline; }
    .pointer-only { display: none; }
  }

  /* Phones: tighter gutters, so the larger tiles get the space. */
  @media (max-width: 640px) {
    .g-body { padding: 12px max(12px, env(safe-area-inset-right)) max(16px, env(safe-area-inset-bottom)) max(12px, env(safe-area-inset-left)); }
    .grid { gap: 8px; }
  }
</style>
