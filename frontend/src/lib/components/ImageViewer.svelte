<script>
  // Near-full-screen viewer, inside the page (no new tab), for images on disk
  // and for the galleries' images before they are saved.
  //
  // items, one of:
  //   { file, shape, caption }   an image on disk (LocalAssets' file)
  //   { key, src, thumb, fallbacks, caption, sub, shape, costly }
  //       thumb       shown until src has loaded
  //       fallbacks   other addresses, tried in order when src fails
  //       costly      load only what is stayed on, and not the neighbours:
  //                   ThePosterDB is asked for one image a second at most
  //
  // Navigation within the section it was opened from (`items`):
  //   - touch: swipe left / right
  //   - mouse: click-drag left / right, or a two-finger trackpad swipe
  //   - the ‹ › arrow buttons, shown only when there is somewhere to go
  //   - keyboard: ← / →
  // Dismiss: the × button, a swipe down, or Escape. Without onPick also a
  // tap / click that is not a swipe.
  // onPick (the galleries): adds a Save button under the image. It closes the
  // viewer and calls onPick(index, event), which does what a tap on the
  // image's thumbnail does. A tap on the image then does nothing.
  //
  // A tap is recognised on `pointerup`, which browsers always deliver. We
  // cannot wait for `click`: after a swipe, Chrome/WebKit often send no
  // click for the next tap (the element the gesture started on was swapped
  // out), so the viewer would not close. But closing on pointerup removes
  // the viewer before the tap's own click arrives, and that "ghost" click
  // then lands on whatever is underneath, typically the full-width logo
  // tile on phones, reopening the viewer there. swallowGhostClick() blocks
  // that one click.
  import { fly } from 'svelte/transition';
  import { tick, untrack } from 'svelte';
  import { api } from '../api.js';
  import { bindHistoryBack } from '../backNavigation.js';
  import Icon from './Icon.svelte';
  import { modalFocus } from '../modalFocus.js';

  // historyBack: the browser's own back closes the viewer (over a gallery,
  // where it would otherwise close the gallery).
  // mirrored: Flip is on, so the image is shown the way it would be saved.
  let { items, index = 0, historyBack = false, mirrored = false, onIndexChange, onPick, onClose } = $props();
  $effect(() => { if (historyBack) return untrack(() => bindHistoryBack(() => onClose?.())); });

  const asItem = (it) => (!it?.file ? it : {
    key: it.file.path, src: api.localFileUrl(it.file), shape: it.shape, caption: it.caption, alt: it.file.name,
    sub: `${it.file.name}${it.file.size ? ` · ${sizeLabel(it.file.size)}` : ''}${it.file.selected ? ' · used by Update Plex' : ''}`
  });
  const current = $derived(asItem(items[index]));
  const hasPrev = $derived(index > 0);
  const hasNext = $derived(index < items.length - 1);

  // Direction of the last move, so the incoming image slides in from the
  // side the user swiped towards.
  let direction = $state(0);
  let loaded = $state({}); // key -> true once the full image has loaded
  let failed = $state({});
  let attempt = $state({}); // key -> how many addresses have failed

  const address = $derived([current.src, ...(current.fallbacks ?? [])][attempt[current.key] ?? 0]);
  function onError(it) {
    const next = (attempt[it.key] ?? 0) + 1;
    if (next <= (it.fallbacks?.length ?? 0)) attempt = { ...attempt, [it.key]: next };
    else failed = { ...failed, [it.key]: true };
  }

  // A costly image is asked for once it has been on screen for a moment.
  let stayedOn = $state(null); // key
  $effect(() => {
    const { key, costly } = current;
    const timer = setTimeout(() => (stayedOn = key), costly ? 350 : 0);
    return () => clearTimeout(timer);
  });
  const wanted = $derived(!current.costly || loaded[current.key] || stayedOn === current.key);

  // Live drag offset, so the image follows the finger / mouse: sideways to
  // browse, or down to close.
  let dragX = $state(0);
  let dragY = $state(0);
  let leaving = $state(false); // sliding out after a swipe down
  let dragging = $state(false);

  const SWIPE_PX = 50;   // horizontal travel that counts as a swipe
  const TAP_PX = 10;     // movement under this is a tap
  const CLOSE_PX = 110;  // pulled down this far closes
  const FLICK_PX = 40;   // a quick flick down closes from here
  const FLICK_SPEED = 0.5; // px per ms
  const LEAVE_MS = 160;
  const faded = $derived(Math.max(0, 1 - dragY / 420)); // the page shows through as it is pulled down

  function go(step) {
    const next = index + step;
    if (next < 0 || next >= items.length) return;
    direction = step;
    onIndexChange?.(next);
  }

  // Preload the neighbours so swiping feels instant.
  $effect(() => {
    for (const i of [index - 1, index + 1]) {
      const it = asItem(items[i]);
      if (it && !it.costly) new Image().src = it.src;
    }
  });

  // Lock page scroll while open.
  $effect(() => {
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => { document.body.style.overflow = prev; };
  });

  function onKeydown(e) {
    if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); onClose?.(); }
    else if (e.key === 'ArrowRight') { e.preventDefault(); e.stopImmediatePropagation(); go(1); }
    else if (e.key === 'ArrowLeft') { e.preventDefault(); e.stopImmediatePropagation(); go(-1); }
  }

  // Blocks the click that a tap produces just after we close, so it cannot
  // reach the page underneath. Only a click at the same spot within a short
  // window counts as the ghost: browsers sometimes send no click at all, and
  // the blocker must not then eat the user's next, real click elsewhere.
  function swallowGhostClick(x, y) {
    const block = (e) => {
      if (Math.abs(e.clientX - x) > 30 || Math.abs(e.clientY - y) > 30) return;
      e.preventDefault();
      e.stopPropagation();
      e.stopImmediatePropagation();
      cleanup();
    };
    const cleanup = () => {
      window.removeEventListener('click', block, true);
      clearTimeout(timer);
    };
    const timer = setTimeout(cleanup, 400);
    window.addEventListener('click', block, true);
  }

  function closeFromTap(x, y) {
    swallowGhostClick(x, y);
    onClose?.();
  }

  // The image's thumbnail, brought into view: after browsing it may be far
  // from the one the viewer was opened from, and it shows the save's progress.
  async function showThumbnail(key) {
    await tick();
    document.querySelector(`[data-image="${CSS.escape(String(key))}"]`)?.scrollIntoView({ block: 'nearest' });
  }

  // Save: back to the thumbnails, then what a tap on this one's would do.
  function save(e) {
    const [pick, at, key] = [onPick, index, current.key]; // gone once closed
    onClose?.();
    pick(at, e);
    showThumbnail(key);
  }

  function leaveDown() {
    leaving = true;
    dragY = window.innerHeight;
    setTimeout(() => onClose?.(), LEAVE_MS);
  }

  // --- Pointer: swipe vs tap ------------------------------------------------
  let start = null; // { x, y, id, t, axis }

  function onPointerDown(e) {
    if (e.button !== undefined && e.button !== 0) return;
    if (leaving || e.target.closest('.nav, .close, .save')) return; // buttons handle themselves
    if (!e.isPrimary) { onPointerCancel(); return; } // a second finger: neither a tap nor a swipe
    start = { x: e.clientX, y: e.clientY, id: e.pointerId, t: e.timeStamp, axis: null };
    dragging = true;
    dragX = dragY = 0;
  }

  function onPointerMove(e) {
    if (!start || e.pointerId !== start.id) return;
    const dx = e.clientX - start.x;
    const dy = e.clientY - start.y;
    // The first clear movement decides what the gesture is.
    if (!start.axis && Math.max(Math.abs(dx), Math.abs(dy)) >= TAP_PX) start.axis = Math.abs(dx) > Math.abs(dy) ? 'x' : 'y';
    if (start.axis === 'y') { dragY = Math.max(0, dy); return; }
    if (start.axis !== 'x') return;
    // Resist at the ends so it is clear there is nothing further.
    const atEdge = (dx > 0 && !hasPrev) || (dx < 0 && !hasNext);
    dragX = atEdge ? dx * 0.25 : dx;
  }

  function onPointerUp(e) {
    if (!start || e.pointerId !== start.id) return;
    const dx = e.clientX - start.x;
    const dy = e.clientY - start.y;
    onPointerMove(e); // browsers may send no move for the last stretch
    const { axis, t } = start;
    onPointerCancel();

    if (axis === 'x') {
      if (Math.abs(dx) >= SWIPE_PX) go(dx < 0 ? 1 : -1);
    } else if (axis === 'y') {
      if (dy >= CLOSE_PX || (dy >= FLICK_PX && dy / Math.max(1, e.timeStamp - t) > FLICK_SPEED)) leaveDown();
    } else if (!onPick) {
      closeFromTap(e.clientX, e.clientY);
    }
    // Short drags, and upward ones, spring back.
  }

  function onPointerCancel() {
    start = null;
    dragging = false;
    dragX = dragY = 0;
  }

  // Without this the browser also takes a quick flick for a scroll, and then
  // ignores the next tap, which by now is on the gallery underneath.
  function ownTouch(node) {
    const block = (e) => { if (e.cancelable) e.preventDefault(); };
    node.addEventListener('touchmove', block, { passive: false });
    return { destroy: () => node.removeEventListener('touchmove', block) };
  }

  // --- Trackpad: two-finger horizontal swipe arrives as wheel deltaX ------
  //
  // One physical swipe is a stream of wheel events: finger movement, then
  // (on macOS) a momentum tail of shrinking deltas that can trickle on for
  // several seconds. Two failure modes to avoid:
  //   - unlocking on a timer: the tail outlives it and counts as a second
  //     swipe (v1.18 skipped images);
  //   - unlocking only after the stream goes quiet: the tail rarely goes
  //     quiet before the next swipe starts, so quick repeated swipes were
  //     ignored (v1.19).
  // So after a swipe navigates we stay locked, but treat as a NEW gesture:
  //   - a pause in the stream (WHEEL_QUIET_MS), or
  //   - a change of direction, or
  //   - a clear rise in |deltaX| once the stream is decaying. Momentum
  //     shrinks steadily (never grows), so "decaying" means three events in
  //     a row that did not grow; uneven finger movement does not qualify,
  //     which avoids a false second swipe during one slow drag.
  const WHEEL_TRIGGER = 50;   // accumulated deltaX that counts as a swipe
  const WHEEL_QUIET_MS = 160; // gap that marks the end of a gesture
  const RISE_RATIO = 1.6;     // growth over the recent minimum = new swipe
  const RISE_MIN = 6;         // ignore jitter in the tiny tail values

  let wheelAccum = 0;
  let wheelLocked = false;
  let wheelPrev = 0;          // previous |delta|
  let wheelShrinkRun = 0;     // consecutive events that did not grow
  let wheelDecaying = false;  // momentum phase reached (sticky)
  let wheelLow = Infinity;    // lowest |delta| since decay began
  let wheelDir = 0;
  let wheelIdleTimer = null;

  function resetWheel() {
    wheelLocked = false;
    wheelAccum = 0;
    wheelPrev = 0;
    wheelShrinkRun = 0;
    wheelDecaying = false;
    wheelLow = Infinity;
  }

  function onWheel(e) {
    if (Math.abs(e.deltaX) <= Math.abs(e.deltaY)) return;
    e.preventDefault();

    const mag = Math.abs(e.deltaX);
    const dir = Math.sign(e.deltaX);

    clearTimeout(wheelIdleTimer);
    wheelIdleTimer = setTimeout(resetWheel, WHEEL_QUIET_MS);

    if (wheelLocked) {
      const reversed = dir !== 0 && dir !== wheelDir;
      // Rise is measured against the lowest point of the tail, not the
      // previous event: new finger movement ramps up gradually (10, 16,
      // 22, ...), so no single step need be a big jump.
      const risen = wheelDecaying && mag >= RISE_MIN && mag > wheelLow * RISE_RATIO;
      wheelShrinkRun = mag <= wheelPrev ? wheelShrinkRun + 1 : 0;
      if (wheelShrinkRun >= 3) wheelDecaying = true;
      if (wheelDecaying) wheelLow = Math.min(wheelLow, mag);
      wheelPrev = mag;

      if (!reversed && !risen) return; // still the same swipe or its momentum
      resetWheel();                    // a new swipe has begun
    }

    if (Math.sign(wheelAccum) !== 0 && Math.sign(wheelAccum) !== dir) wheelAccum = 0;
    wheelAccum += e.deltaX;
    if (Math.abs(wheelAccum) >= WHEEL_TRIGGER) {
      go(wheelAccum > 0 ? 1 : -1);
      wheelDir = dir;
      wheelAccum = 0;
      wheelLocked = true;
      wheelPrev = mag;
    }
  }

  // Do not leave a timer running after the viewer closes.
  $effect(() => () => clearTimeout(wheelIdleTimer));

  function sizeLabel(bytes) {
    if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }
</script>

<svelte:window onkeydowncapture={onKeydown} />

<div
  class="viewer"
  class:tap-closes={!onPick}
  data-no-swipe-back
  role="dialog"
  use:modalFocus
  use:ownTouch
  aria-modal="true"
  aria-label="Image viewer"
  tabindex="-1"
  onpointerdown={onPointerDown}
  onpointermove={onPointerMove}
  onpointerup={onPointerUp}
  onpointercancel={onPointerCancel}
  onwheel={onWheel}
  style:background={dragY ? `rgba(12, 14, 16, ${0.92 * faded})` : null}
>
  <button
    type="button"
    class="close"
    onclick={(e) => { e.stopPropagation(); onClose?.(); /* click is the tap's last event: no ghost */ }}
    aria-label="Close viewer"
    title="Close (Esc)"
  >
    <Icon name="close" size={20} />
  </button>

  <div class="stage">
    {#key current.key}
      {@const it = current}
      <div
        class="slide"
        class:logo={it.shape === 'logo'}
        class:dragging
        class:mirrored
        style:transform={`translate(${dragX}px, ${dragY}px)`}
        in:fly={{ x: direction * 60, duration: 180 }}
      >
        {#if !loaded[it.key]}
          {#if it.thumb}<img class="thumb" src={it.thumb} alt="" draggable="false" />{/if}
          {#if !failed[it.key]}<div class="spinner"></div>
          {:else}<span class="problem" class:over={it.thumb}>Could not load {it.thumb ? 'the large version of ' : ''}this image.</span>{/if}
        {/if}
        {#if !failed[it.key] && wanted}
          <img
            src={address}
            alt={it.alt ?? it.caption}
            draggable="false"
            class:hidden={!loaded[it.key]}
            onload={() => (loaded = { ...loaded, [it.key]: true })}
            onerror={() => onError(it)}
          />
        {/if}
      </div>
    {/key}

    {#if hasPrev}
      <button type="button" class="nav prev" onclick={() => go(-1)} aria-label="Previous image">
        <Icon name="back" size={22} />
      </button>
    {/if}
    {#if hasNext}
      <button type="button" class="nav next" onclick={() => go(1)} aria-label="Next image">
        <Icon name="back" size={22} />
      </button>
    {/if}
  </div>

  {#if onPick}
    <button type="button" class="btn btn-primary save" style:opacity={faded} onclick={save}
      title={mirrored ? 'Save this image mirrored' : 'Save this image (Alt-click to flip and save)'}>
      <Icon name="download" size={16} /> {mirrored ? 'Flip and save' : 'Save'}
    </button>
  {/if}

  <div class="caption" style:opacity={faded}>
    <span class="cap-main">
      {current.caption}
      {#if items.length > 1}<span class="counter">{index + 1} / {items.length}</span>{/if}
    </span>
    <span class="cap-sub">
      {current.sub ?? ''}
    </span>
    <span class="cap-hint">
      <span class="touch-only">{items.length > 1 ? 'Swipe to browse · swipe' : 'Swipe'} down to close</span>
      <span class="pointer-only">{items.length > 1 ? 'Arrows to browse · ' : ''}Esc to close</span>
    </span>
  </div>
</div>

<style>
  .viewer {
    position: fixed; inset: 0; z-index: 950;
    display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 12px;
    background: rgba(12, 14, 16, 0.92);
    color: var(--text); text-align: center;
    padding:
      max(60px, calc(env(safe-area-inset-top) + 52px)) max(16px, env(safe-area-inset-right))
      max(16px, env(safe-area-inset-bottom)) max(16px, env(safe-area-inset-left));
    animation: fade 0.15s ease-out;
    /* We handle the gestures ourselves; no browser pan or zoom. */
    touch-action: none;
    user-select: none; -webkit-user-select: none;
    outline: none;
  }
  .stage {
    position: relative;
    flex: 1; min-height: 0; width: 100%;
    display: flex; align-items: center; justify-content: center;
  }
  .slide {
    position: absolute; inset: 0;
    display: flex; align-items: center; justify-content: center;
    transition: transform 0.18s ease-out;
  }
  .slide.dragging { transition: none; cursor: grabbing; }
  .slide img {
    max-width: 100%; max-height: 100%; object-fit: contain; display: block;
    border-radius: 6px; box-shadow: 0 20px 60px rgba(0,0,0,.6);
    pointer-events: none;
  }
  .slide.mirrored img { transform: scaleX(-1); }
  /* Logos are often white or black on transparency: show them on a checkerboard. */
  .slide.logo img {
    padding: 16px;
    background-color: #20252a;
    background-image:
      linear-gradient(45deg, #2a3036 25%, transparent 25%),
      linear-gradient(-45deg, #2a3036 25%, transparent 25%),
      linear-gradient(45deg, transparent 75%, #2a3036 75%),
      linear-gradient(-45deg, transparent 75%, #2a3036 75%);
    background-size: 20px 20px;
    background-position: 0 0, 0 10px, 10px -10px, -10px 0;
  }
  .hidden { visibility: hidden; position: absolute; }
  /* The gallery's small version, enlarged, until the large one is there. */
  .slide .thumb { width: 100%; height: 100%; box-shadow: none; opacity: 0.55; }
  .slide .spinner { position: absolute; width: 32px; height: 32px; }
  .problem { color: var(--text-secondary); }
  .problem.over { position: absolute; padding: 6px 12px; border-radius: 6px; background: rgba(0,0,0,0.78); color: #fff; }

  .close {
    position: absolute; z-index: 3;
    top: max(12px, env(safe-area-inset-top)); right: max(12px, env(safe-area-inset-right));
    width: 40px; height: 40px; border-radius: 50%;
    display: inline-flex; align-items: center; justify-content: center;
    background: rgba(30, 35, 39, 0.72); color: #fff;
    border: 1px solid rgba(255,255,255,0.18);
    cursor: pointer;
    backdrop-filter: blur(6px); -webkit-backdrop-filter: blur(6px);
  }
  .close:hover { background: rgba(224, 82, 82, 0.9); border-color: transparent; }
  .nav {
    position: absolute; top: 50%; transform: translateY(-50%); z-index: 2;
    width: 44px; height: 44px; border-radius: 50%;
    display: inline-flex; align-items: center; justify-content: center;
    background: rgba(30, 35, 39, 0.72); color: #fff;
    border: 1px solid rgba(255,255,255,0.18);
    cursor: pointer;
    backdrop-filter: blur(6px); -webkit-backdrop-filter: blur(6px);
  }
  .nav:hover { background: rgba(59, 130, 246, 0.85); border-color: transparent; }
  .nav.prev { left: 4px; }
  .nav.next { right: 4px; }
  .nav.next :global(svg) { transform: scaleX(-1); }

  .viewer.tap-closes { cursor: zoom-out; }
  .save { position: relative; z-index: 1; /* above the image's shadow */
    flex-shrink: 0; min-width: 150px; min-height: 42px; justify-content: center; font-weight: 600; }
  .caption { display: flex; flex-direction: column; gap: 2px; flex-shrink: 0; }
  .cap-main { font-weight: 600; font-size: 14px; }
  .counter { font-weight: 400; color: var(--text-tertiary); margin-left: 8px; font-size: 12px; }
  .cap-sub { font-size: 12px; color: var(--text-secondary); }
  .cap-hint { font-size: 11px; color: var(--text-tertiary); margin-top: 2px; }
  .pointer-only { display: none; }
  @media (hover: hover) and (pointer: fine) {
    .pointer-only { display: inline; }
    .touch-only { display: none; }
  }
  @keyframes fade { from { opacity: 0; } to { opacity: 1; } }
</style>
