// newSaves.svelte.js: artwork saved from a gallery and not yet sent to the
// media servers, so a gallery can offer to send just that (NewSavesBar) and
// the update dialog knows what to select.
//
// Kept per title and per server, for as long as the page is open:
//   - one entry per artwork slot (poster, Season02, S02E07 ...). Saving
//     another image for the same slot replaces the entry;
//   - an entry leaves a server's list when that server has it, or when the
//     dialog has reported that it cannot be sent there.
//
// Films saved from a collection's set are left out: they belong to the
// films, not to the collection being viewed. Season backdrops are left out
// because no server takes them.

const SERVERS = ['plex', 'silo'];
const titleKey = (mediaType, tmdbId) => `${mediaType}:${tmdbId}`;

/** Whether a server has a place for this kind of artwork. */
function accepts(server, mediaType, kind) {
  if (kind === 'seasonBackdrop') return false;
  if (server === 'silo') return kind !== 'squareArt' && !(mediaType === 'collection' && kind === 'logo');
  return true;
}

/** Same file, however the asset folder was written. */
export const samePath = (a, b) => a.replace(/\/{2,}/g, '/') === b.replace(/\/{2,}/g, '/');

class NewSaves {
  /** { titleKey: { slotKey: { path, seq, waiting: { plex, silo } } } } */
  #titles = $state({});
  #seq = 0;

  add({ mediaType, tmdbId, slotKey, kind, path }) {
    const waiting = Object.fromEntries(SERVERS.map((s) => [s, accepts(s, mediaType, kind)]));
    if (!path || !SERVERS.some((s) => waiting[s])) return;
    const key = titleKey(mediaType, tmdbId);
    this.#titles[key] = { ...(this.#titles[key] ?? {}), [slotKey]: { path, seq: ++this.#seq, waiting } };
  }

  /** Entries still to send to any of `servers`: [{ slotKey, path, seq, waiting }]. */
  list(mediaType, tmdbId, servers = SERVERS) {
    return Object.entries(this.#titles[titleKey(mediaType, tmdbId)] ?? {})
      .map(([slotKey, e]) => ({ slotKey, ...e }))
      .filter((e) => servers.some((s) => e.waiting[s]));
  }

  /** `entries` (from list) are done with on `server`. One saved again since is kept. */
  settle(mediaType, tmdbId, server, entries) {
    const key = titleKey(mediaType, tmdbId);
    const next = { ...(this.#titles[key] ?? {}) };
    for (const e of entries) {
      const cur = next[e.slotKey];
      if (!cur || cur.seq !== e.seq) continue;
      const waiting = { ...cur.waiting, [server]: false };
      if (SERVERS.some((s) => waiting[s])) next[e.slotKey] = { ...cur, waiting };
      else delete next[e.slotKey];
    }
    this.#titles[key] = next;
  }
}

export const newSaves = new NewSaves();
