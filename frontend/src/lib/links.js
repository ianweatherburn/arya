// links.js — addresses of a title on the artwork sources' own websites.
import { api } from './api.js';

// TMDB: the title's page, or its images of one kind when `kind` is given.
const TMDB_PATH = { tv: 'tv', movie: 'movie', collection: 'collection' };
const TMDB_IMAGES = { poster: 'posters', backdrop: 'backdrops', logo: 'logos' };
export function tmdbUrl(mediaType, id, kind = null) {
  // TMDB has no logos for collections.
  const images = mediaType === 'collection' && kind === 'logo' ? null : TMDB_IMAGES[kind];
  return `https://www.themoviedb.org/${TMDB_PATH[mediaType] ?? 'movie'}/${id}${images ? `/images/${images}` : ''}`;
}

// Mediux numbers its titles as TMDB does, and adds the name to the address itself.
const MEDIUX_PATH = { tv: 'shows', movie: 'movies', collection: 'collections' };
export const mediuxUrl = (mediaType, id) => `https://mediux.io/${MEDIUX_PATH[mediaType] ?? 'movies'}/${id}`;

// ThePosterDB has its own numbers, so without looking the title up all there
// is to link to is a search for it.
const TPDB_SECTION = { tv: 'shows', movie: 'movies', collection: 'collections' };
export const tpdbSearchUrl = (mediaType, title) =>
  `https://theposterdb.com/search?term=${encodeURIComponent(title)}&section=${TPDB_SECTION[mediaType] ?? 'movies'}`;

// A click on the ThePosterDB logo: opens the title's own page. The server
// remembers titles it has found; a new one takes it a few seconds. Modified
// clicks (new window, save link...) are left to the browser and the search.
export async function openOnTpdb(e, mediaType, item) {
  if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
  e.preventDefault();
  // As a home-screen app there are no tabs: the site opens over the app, with
  // Done to come back. Elsewhere the tab has to be opened before the lookup,
  // or the browser blocks it as a pop-up.
  const installed = navigator.standalone === true || window.matchMedia('(display-mode: standalone)').matches;
  const tab = installed ? null : window.open('', '_blank');
  if (tab) {
    tab.opener = null;
    tab.document.title = 'ThePosterDB';
    tab.document.body.style.cssText = 'margin:0;padding:24px;background:#1e2327;color:#b0b8bf;font:15px system-ui,sans-serif';
    tab.document.body.textContent = `Finding “${item.title}” on ThePosterDB…`;
  }
  let url = tpdbSearchUrl(mediaType, item.title);
  try {
    const match = await api.tpdbTitle(mediaType, item.id, item.title, item.year);
    url = (match.found && match.media?.url) || match.searchURL || url;
  } catch { /* ThePosterDB cannot be read now: its search page will do */ }
  if (tab) { if (!tab.closed) tab.location.replace(url); } else window.location.assign(url);
}
