// trail.svelte.js — the pages behind Back.
//
// Page 0 is the start screen (the library poster grid). Each search, or
// poster picked in the grid, adds a page of results on top of it. App.svelte
// keeps every page mounted and shows only the current one, so Back finds a
// page exactly as it was left: posters loaded, panels open, scroll position.
//
// Every page also has a browser history entry, so the browser's own back and
// forward (edge swipe, Android back button, mouse button, Alt/Cmd+arrow) move
// through the same pages. Gallery entries (bindHistoryBack) sit on top of a
// page's entry and copy its state, so closing a gallery is no move here.

import { tick } from 'svelte';

const run = Math.random().toString(36).slice(2); // entries of an earlier page load are not ours
let seq = 0;

class Trail {
  pages = $state([]);  // results pages; pages[0] is depth 1
  depth = $state(0);
  page = $derived(this.depth ? this.pages[this.depth - 1] : null);

  #scroll = [0];       // per depth
  #base = 0;           // depth of the oldest entry in the browser history

  constructor() {
    history.scrollRestoration = 'manual';
    history.replaceState(this.#state(0), '');
  }

  #state(depth) { return { ...(history.state ?? {}), tmdbOverlay: undefined, trailRun: run, trailDepth: depth }; }

  /** Adds a page after the current one and shows it, scrolled to the top.
   *  replaceEntry: take over the browser history entry instead of adding one. */
  push(page, { replaceEntry = false } = {}) {
    this.#scroll[this.depth] = window.scrollY;
    this.pages = [...this.pages.slice(0, this.depth), { ...page, id: ++seq }];
    this.depth++;
    this.#scroll[this.depth] = 0;
    if (replaceEntry) {
      this.#base = this.depth;
      history.replaceState(this.#state(this.depth), '');
    } else {
      history.pushState(this.#state(this.depth), '');
    }
    window.scrollTo({ top: 0, behavior: 'instant' });
    return this.page;
  }

  /** One page back, from the app's own button or a swipe. */
  back() {
    if (!this.depth) return;
    const inHistory = this.depth > this.#base;
    this.#show(this.depth - 1);
    if (inHistory) {
      history.back(); // arrives in onPop at the depth already shown
    } else {
      this.#base = this.depth;
      history.replaceState(this.#state(this.depth), '');
    }
  }

  /** Forget every page: the start screen is shown afresh. */
  reset() {
    const steps = this.depth - this.#base;
    this.depth = 0;
    this.pages = [];
    this.#scroll = [0];
    if (steps > 0) history.go(-steps);
    else if (this.#base) history.replaceState(this.#state(0), '');
    this.#base = 0;
  }

  /** The browser moved to another entry. Returns true when the page changed.
   *  blocked: a dialog is open over the page, so stay on it. */
  onPop(state, blocked) {
    let to = state?.trailRun === run ? state.trailDepth : 0;
    if (to > this.pages.length) {
      // An entry whose page was forgotten by reset(): the start screen now.
      to = 0;
      if (!blocked) history.replaceState(this.#state(0), '');
    }
    if (to === this.depth) return false;
    if (blocked) {
      history.pushState(this.#state(this.depth), '');
      return false;
    }
    this.#show(to);
    return true;
  }

  async #show(depth) {
    this.#scroll[this.depth] = window.scrollY;
    this.depth = depth;
    await tick();
    window.scrollTo({ top: this.#scroll[depth] ?? 0, behavior: 'instant' });
  }
}

export const trail = new Trail();
