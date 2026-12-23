// backNavigation.js — ways back out of a full-screen overlay (the artwork
// galleries) or a page of results, besides their Back button.
//
// 1. swipeBack (Svelte action): a rightward swipe on a touch screen. The
//    overlay follows the finger, uncovering the results underneath like an
//    iOS navigation pop; let go past a third of the width, or flick, and it
//    closes, otherwise it springs back. Mostly-vertical drags are left alone
//    so the grid still scrolls.
//
// 2. bindHistoryBack: pushes a history entry while the overlay is open, so
//    the browser's own "back" closes the overlay instead of leaving the app:
//    the Safari / Android edge swipe, the Android back button, a two-finger
//    trackpad swipe in desktop Safari and Chrome, the mouse back button and
//    Alt/Cmd+←. Closing with the Back button (or Escape, or swipeBack)
//    removes the entry again, so history does not fill up with stale steps.
//    (Pages of results have their own entries: see stores/trail.svelte.js.)

const AXIS_LOCK_PX = 10;     // movement before deciding horizontal vs vertical
const CLOSE_FRACTION = 0.3;  // drag past this share of the width closes
const FLICK_PX = 50;         // a fast flick closes from this distance
const FLICK_SPEED = 0.5;     // px per ms
const ANIM_MS = 180;

/**
 * @param {HTMLElement} node
 * @param {{ onBack: () => void, enabled?: boolean }} params
 */
export function swipeBack(node, params) {
  let { onBack, enabled = true } = params;
  let start = null;        // { x, y, t }
  let mode = null;         // null (undecided) | 'swipe' | 'ignore'
  let closing = false;

  function reset(animate) {
    node.style.transition = animate ? `transform ${ANIM_MS}ms ease-out` : '';
    node.style.transform = '';
    node.style.boxShadow = '';
    start = null;
    mode = null;
  }

  function onStart(e) {
    if (!enabled || closing || e.touches.length !== 1) { start = null; return; }
    // Controls that need their own horizontal drag can opt out.
    if (e.target.closest?.('[data-no-swipe-back], input, textarea, select')) { start = null; return; }
    const t = e.touches[0];
    start = { x: t.clientX, y: t.clientY, t: e.timeStamp };
    mode = null;
  }

  function onMove(e) {
    if (!start) return;
    if (e.touches.length !== 1) { reset(true); return; }
    const t = e.touches[0];
    const dx = t.clientX - start.x;
    const dy = t.clientY - start.y;

    if (mode === null) {
      if (Math.abs(dx) < AXIS_LOCK_PX && Math.abs(dy) < AXIS_LOCK_PX) return;
      // Rightward and clearly more horizontal than vertical: ours.
      mode = dx > 0 && Math.abs(dx) > Math.abs(dy) * 1.2 ? 'swipe' : 'ignore';
    }
    if (mode !== 'swipe') return;

    e.preventDefault(); // stop the grid scrolling while we drag the overlay
    const x = Math.max(0, dx);
    node.style.transition = 'none';
    node.style.transform = `translateX(${x}px)`;
    node.style.boxShadow = '-12px 0 32px rgba(0,0,0,0.45)';
  }

  function onEnd(e) {
    if (!start) return;
    if (mode !== 'swipe') { start = null; mode = null; return; }
    const t = e.changedTouches[0];
    const dx = Math.max(0, t.clientX - start.x);
    const dt = Math.max(1, e.timeStamp - start.t);
    const width = node.clientWidth || window.innerWidth;
    const shouldClose = dx > width * CLOSE_FRACTION || (dx > FLICK_PX && dx / dt > FLICK_SPEED);

    if (!shouldClose) { reset(true); return; }

    closing = true;
    start = null;
    mode = null;
    node.style.transition = `transform ${ANIM_MS}ms ease-out`;
    node.style.transform = `translateX(${width}px)`;
    setTimeout(() => {
      onBack?.();
      // An overlay is gone by now. A page of results is only hidden, and may
      // be shown again.
      setTimeout(() => { closing = false; reset(false); }, 0);
    }, ANIM_MS);
  }

  function onCancel() {
    // e.g. Safari took over for its own edge swipe (history back, below).
    if (start) reset(true);
  }

  node.addEventListener('touchstart', onStart, { passive: true });
  node.addEventListener('touchmove', onMove, { passive: false });
  node.addEventListener('touchend', onEnd);
  node.addEventListener('touchcancel', onCancel);

  return {
    update(next) { ({ onBack, enabled = true } = next); },
    destroy() {
      node.removeEventListener('touchstart', onStart);
      node.removeEventListener('touchmove', onMove);
      node.removeEventListener('touchend', onEnd);
      node.removeEventListener('touchcancel', onCancel);
    }
  };
}

let seq = 0;

/**
 * Call from an $effect while the overlay is mounted:
 *   $effect(() => bindHistoryBack(() => onClose?.()));
 * Returns the cleanup Svelte runs on unmount.
 * @param {() => void} close
 */
export function bindHistoryBack(close) {
  const id = ++seq;
  let popped = false;
  history.pushState({ ...(history.state ?? {}), tmdbOverlay: id }, '');

  function onPop(e) {
    if (e.state?.tmdbOverlay === id) return; // still on our entry
    popped = true;
    close();
  }
  window.addEventListener('popstate', onPop);

  return () => {
    window.removeEventListener('popstate', onPop);
    // Closed from inside the app: drop the entry we added.
    if (!popped && history.state?.tmdbOverlay === id) history.back();
  };
}
