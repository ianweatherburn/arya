// viewport.svelte.js — whether the app is on a phone-sized screen, kept live
// as the device rotates or the window is resized.
//
// "Phone" means the same <= 640px breakpoint the layout uses, plus a phone
// held in landscape (wider than 640 but short, with a touch screen), so the
// gallery grids do not jump back to desktop column counts on rotation.

const PHONE_QUERY = '(max-width: 640px), (max-height: 500px) and (pointer: coarse)';

// The layout's own phone breakpoint, without phones held in landscape.
const NARROW_QUERY = '(max-width: 640px)';

class Viewport {
  phone = $state(false);
  narrow = $state(false);

  constructor() {
    if (typeof window === 'undefined' || !window.matchMedia) return;
    const mq = window.matchMedia(PHONE_QUERY);
    this.phone = mq.matches;
    mq.addEventListener('change', (e) => (this.phone = e.matches));
    const narrow = window.matchMedia(NARROW_QUERY);
    this.narrow = narrow.matches;
    narrow.addEventListener('change', (e) => (this.narrow = e.matches));
  }
}

export const viewport = new Viewport();
