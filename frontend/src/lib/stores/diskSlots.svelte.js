// Which artwork slots of a title already have a file on disk, for the
// galleries' "On disk" badges and "Save missing" buttons.
//
// A slot is { kind, season, episode, movieMediuxId }: one file name in the
// title's folder (poster, Season12, Season 12/S12E01, ...), or in a film's
// own folder for a Collection Set's film artwork. Every image from TMDB or
// Mediux that would be saved under the same name shares its slot.
//
// check(slots) asks the server about slots not seen yet, batched over a
// short delay, and resolves once they are known. files(slot) is then:
//   undefined  not checked yet
//   null       could not be checked
//   []         nothing on disk
//   [files]    on disk, newest first (Show Local's file shape)
import { api } from '../api.js';
import { newSaves } from './newSaves.svelte.js';

const KINDS_WITH_SEASON = new Set(['seasonPoster', 'seasonBackdrop', 'titlecard']);

/** The slot an image would be saved into. */
export function slotOf({ kind, season, episode, movieMediuxId }) {
  return {
    kind,
    season: KINDS_WITH_SEASON.has(kind) ? (season ?? null) : null,
    episode: kind === 'titlecard' ? (episode ?? null) : null,
    movieMediuxId: movieMediuxId ?? null
  };
}

export const slotKey = (s) => `${s.kind}|${s.season ?? ''}|${s.episode ?? ''}|${s.movieMediuxId ?? ''}`;

export function diskSlots({ mediaType, tmdbId, title, year, collectionKind = null }) {
  const known = $state({});
  const waiting = new Map(); // key -> promise of the batch that will answer it
  let batch = null;

  async function flush() {
    const b = batch;
    batch = null;
    const list = [...b.slots.entries()];
    try {
      for (let i = 0; i < list.length; i += 1000) {
        const chunk = list.slice(i, i + 1000);
        const res = await api.localSlots({
          mediaType, tmdbId, title,
          year: year == null || year === '' ? null : String(year),
          collectionKind,
          slots: chunk.map(([, s]) => s)
        });
        res.slots.forEach((r, j) => { known[chunk[j][0]] = r.known ? r.files : null; });
      }
    } catch (e) {
      console.warn('On-disk check failed:', e);
      for (const [k] of list) if (!(k in known)) known[k] = null;
    } finally {
      for (const [k] of list) waiting.delete(k);
      b.resolve();
    }
  }

  function check(items) {
    const promises = [];
    for (const item of items) {
      const s = slotOf(item);
      const k = slotKey(s);
      if (k in known) continue;
      if (waiting.has(k)) { promises.push(waiting.get(k)); continue; }
      if (!batch) {
        let resolve;
        const promise = new Promise((r) => { resolve = r; });
        batch = { slots: new Map(), promise, resolve };
        setTimeout(flush, 30);
      }
      batch.slots.set(k, s);
      waiting.set(k, batch.promise);
      promises.push(batch.promise);
    }
    return Promise.all(promises);
  }

  return {
    check,
    files: (item) => known[slotKey(slotOf(item))],
    /** After a save: the slot now holds this file, and it is new to the servers. */
    saved(item, res) {
      if (!res?.relativePath) return;
      const slot = slotOf(item);
      const k = slotKey(slot);
      // Not a film's own artwork: that is another title's.
      if (slot.movieMediuxId === null) {
        newSaves.add({ mediaType, tmdbId, slotKey: k, kind: slot.kind, path: res.savedPath });
      }
      const prev = known[k] ?? [];
      const file = {
        name: res.fileName ?? res.relativePath.split('/').pop(),
        path: res.relativePath,
        size: 0,
        modified: Math.floor(Date.now() / 1000),
        selected: false
      };
      known[k] = [file, ...prev.filter((f) => f.path !== file.path && !(res.replaced ?? []).includes(f.name))];
    }
  };
}
