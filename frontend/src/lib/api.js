// api.js — thin wrapper over fetch for the JSON API.
//
// All requests include credentials so the session cookie is sent. A 401 means
// the session expired; we redirect to the login page rather than trying to
// handle it inline.

//
// Every request carries X-Requested-With. The server requires it on
// state-changing calls (POST/PUT/DELETE) so that another website open in the
// same browser cannot forge them, which matters when LAN access without a
// password is enabled.

async function send(path, options = {}) {
  const { headers = {}, ...rest } = options;
  const res = await fetch(path, {
    credentials: 'same-origin',
    ...rest,
    headers: {
      'Content-Type': 'application/json',
      'X-Requested-With': 'Arya',
      ...headers
    }
  });

  if (res.status === 401) {
    window.location.href = '/login';
    throw new Error('Session expired');
  }

  if (!res.ok) {
    let message = `Request failed (${res.status})`;
    let body = null;
    try {
      body = await res.json();
      if (body && body.reason) message = body.reason;
      else if (body && typeof body.error === 'string') message = body.error;
    } catch {
      // non-JSON error body; keep the default message
    }
    // Callers that handle specific statuses (e.g. 409 on a download that
    // would overwrite a file) read these.
    const err = new Error(message);
    err.status = res.status;
    err.body = body;
    throw err;
  }

  return res;
}

async function request(path, options) {
  const res = await send(path, options);
  if (res.status === 204) return null;
  const text = await res.text();
  return text ? JSON.parse(text) : null;
}

// Update Plex / Update Silo: the reply is one JSON object per line, sent as
// each image starts and finishes (see UploadProgress.swift). Calls onEvent
// for each and returns { results, completed, failed, overlayRemoved }. If
// the connection is cut before the last line, returns what is known so far
// with interrupted: true (the server carries on sending by itself).
async function upload(path, tasks, onEvent) {
  const res = await send(path, { method: 'POST', body: JSON.stringify({ tasks }) });
  const results = [];
  let done = null;
  const handle = (line) => {
    if (!line.trim()) return;
    const e = JSON.parse(line);
    if (e.event === 'result') results.push(e.result);
    if (e.event === 'done') done = e;
    onEvent?.(e);
  };
  try {
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let rest = '';
    for (;;) {
      const { value, done: ended } = await reader.read();
      rest += ended ? decoder.decode() : decoder.decode(value, { stream: true });
      const lines = rest.split('\n');
      rest = lines.pop();
      lines.forEach(handle);
      if (ended) { handle(rest); break; }
    }
  } catch { /* connection lost: reported through `interrupted` */ }
  return {
    results,
    completed: results.filter((r) => r.success).length,
    failed: results.filter((r) => !r.success).length,
    overlayRemoved: !!done?.overlayRemoved,
    interrupted: !done
  };
}

export const api = {
  // Search
  search: (q, type) =>
    request(`/api/search?q=${encodeURIComponent(q)}&type=${encodeURIComponent(type)}`),

  // Image metadata (tv | movie)
  images: (type, id) => request(`/api/images/${type}/${id}`),

  // Thumbnail proxy URL (used directly as an <img src>)
  thumbUrl: (path, size = 'w342') =>
    `/api/thumb?path=${encodeURIComponent(path)}&size=${encodeURIComponent(size)}`,

  // Download
  download: (payload) =>
    request('/api/download', { method: 'POST', body: JSON.stringify(payload) }),

  // Poster grid (search box empty): Plex library lists, and one TMDB title
  // mode: 'cached' = whatever the server holds, however old; 'refresh' = read
  // the media servers now; otherwise they are read if the list is too old.
  libraryList: (type, mode = '') => request(`/api/library/${type}${mode ? `?${mode}=1` : ''}`, { cache: 'no-store' }),
  tmdbTitle: (type, id) => request(`/api/tmdb/${type}/${id}`),

  // Links with Plex Unavailable Manager (both apps name a title by Plex ratingKey)
  plexItem: (ratingKey) => request(`/api/crossapp/plex-item/${encodeURIComponent(ratingKey)}`),
  plexKeys: (type, tmdbId, title, year) =>
    request(`/api/crossapp/plex-keys/${type}/${tmdbId}?title=${encodeURIComponent(title)}&year=${encodeURIComponent(year || '')}`),

  // Tag editor: genres, collections and labels of a movie or show
  tags: (type, tmdbId, { title, year, searchTitle = '', searchYear = '' }) =>
    request(`/api/tags/${type}/${tmdbId}?title=${encodeURIComponent(title)}&year=${encodeURIComponent(year || '')}`
      + `&searchTitle=${encodeURIComponent(searchTitle)}&searchYear=${encodeURIComponent(searchYear)}`, { cache: 'no-store' }),
  tagSuggestions: (type) => request(`/api/tags/suggestions/${type}`, { cache: 'no-store' }),
  tagsApply: (payload) => request('/api/tags/apply', { method: 'POST', body: JSON.stringify(payload) }),

  // Mediux (public API via the server; thumbnails load from img.mediux.io)
  mediuxStatus: () => request('/api/mediux/status'),
  mediuxLanguages: () => request('/api/mediux/languages'),
  mediuxTitle: (type, tmdbId) => request(`/api/mediux/title/${type}/${tmdbId}`),
  mediuxSet: (type, setId) => request(`/api/mediux/set/${type}/${setId}`),
  mediuxArtwork: (type, tmdbId) => request(`/api/mediux/artwork/${type}/${tmdbId}`),
  mediuxSeason: (tmdbId, seasonId, seasonNumber) =>
    request(`/api/mediux/season/${tmdbId}/${seasonId}/${seasonNumber}`),
  mediuxAvailability: (type, tmdbId) => request(`/api/mediux/availability/${type}/${tmdbId}`),
  mediuxDownload: (payload) =>
    request('/api/mediux/download', { method: 'POST', body: JSON.stringify(payload) }),

  // ThePosterDB (no API: the server reads its pages, one at a time).
  // Thumbnails load from images.theposterdb.com, with tpdbThumbUrl as the
  // server-side fallback.
  tpdbStatus: (check = false) => request(`/api/tpdb/status${check ? '?check=1' : ''}`, { cache: 'no-store' }),
  tpdbTitle: (type, tmdbId, title, year) =>
    request(`/api/tpdb/title/${type}/${tmdbId}?title=${encodeURIComponent(title)}&year=${encodeURIComponent(year || '')}`),
  tpdbLink: (payload) => request('/api/tpdb/link', { method: 'POST', body: JSON.stringify(payload) }),
  tpdbUnlink: (type, tmdbId) => request(`/api/tpdb/link/${type}/${tmdbId}`, { method: 'DELETE' }),
  tpdbMedia: (mediaId, page = 1) => request(`/api/tpdb/media/${mediaId}?page=${page}`),
  tpdbSet: (setId) => request(`/api/tpdb/set/${setId}`),
  tpdbResolve: (url) => request(`/api/tpdb/resolve?url=${encodeURIComponent(url)}`),
  tpdbThumbUrl: (url) => `/api/tpdb/thumb?url=${encodeURIComponent(url)}`,
  tpdbDownload: (payload) =>
    request('/api/tpdb/download', { method: 'POST', body: JSON.stringify(payload) }),
  // The full-size poster, to look at large. One a second at most.
  tpdbPosterUrl: (posterId) => `/api/tpdb/poster/${posterId}`,
  // ZIP import: the file is sent as the raw request body.
  tpdbZipUpload: (file) =>
    request(`/api/tpdb/zip?name=${encodeURIComponent(file.name)}`, {
      method: 'POST', body: file, headers: { 'Content-Type': 'application/zip' }
    }),
  tpdbZipPreviewUrl: (zipId, index, w = 400) => `/api/tpdb/zip/${zipId}/${index}?w=${w}`,
  tpdbZipSave: (payload) =>
    request('/api/tpdb/zip/save', { method: 'POST', body: JSON.stringify(payload) }),
  tpdbZipDiscard: (zipId) => request(`/api/tpdb/zip/${zipId}`, { method: 'DELETE' }),

  // Plex (optional when Silo is set up)
  plexStatus: () => request('/api/plex/status', { cache: 'no-store' }),
  plexLibraries: () => request('/api/plex/libraries'),
  plexScan: (payload) =>
    request('/api/plex/scan', { method: 'POST', body: JSON.stringify(payload) }),
  plexUpload: (tasks, onEvent) => upload('/api/plex/upload', tasks, onEvent),

  // Silo (optional when Plex is set up; hidden unless its server and API key are set)
  siloStatus: () => request('/api/silo/status', { cache: 'no-store' }),
  siloScan: (payload) =>
    request('/api/silo/scan', { method: 'POST', body: JSON.stringify(payload) }),
  siloUpload: (tasks, onEvent) => upload('/api/silo/upload', tasks, onEvent),
  testSilo: () => request('/api/settings/test/silo', { method: 'POST', body: '{}' }),

  // Full library scan (server = 'plex' | 'silo'). Runs on the server.
  scanOverview: () => request('/api/library-scan', { cache: 'no-store' }),
  scanStatus: (server) => request(`/api/library-scan/${server}`, { cache: 'no-store' }),
  scanLibraries: (server) => request(`/api/library-scan/${server}/libraries`, { cache: 'no-store' }),
  scanHistory: (server, { library = '', status = '', q = '', offset = 0, limit = 100 } = {}) =>
    request(`/api/library-scan/${server}/history?library=${encodeURIComponent(library)}&status=${status}`
      + `&q=${encodeURIComponent(q)}&offset=${offset}&limit=${limit}`, { cache: 'no-store' }),
  scanStart: (server, payload) =>
    request(`/api/library-scan/${server}/start`, { method: 'POST', body: JSON.stringify(payload) }),
  scanResume: (server, payload = {}) =>
    request(`/api/library-scan/${server}/resume`, { method: 'POST', body: JSON.stringify(payload) }),
  scanStop: (server) => request(`/api/library-scan/${server}/stop`, { method: 'POST', body: '{}' }),

  // Local assets (Show Local panel). Read-only.
  localAssets: ({ tmdbId, title, year, mediaType, collectionKind }) => {
    // encodeURIComponent rather than URLSearchParams: the latter writes
    // spaces as '+', which is ambiguous for titles that contain a real '+'.
    const params = { tmdbId: String(tmdbId), title, year: year || '', mediaType };
    if (collectionKind) params.collectionKind = collectionKind;
    const qs = Object.entries(params)
      .map(([k, v]) => `${k}=${encodeURIComponent(v)}`)
      .join('&');
    return request(`/api/local/assets?${qs}`, { cache: 'no-store' });
  },
  // The v= cache-buster changes whenever the file is replaced on disk.
  localThumbUrl: (file, width = 320) =>
    `/api/local/thumb?path=${encodeURIComponent(file.path)}&w=${width}&v=${file.modified}-${file.size}`,
  // Which artwork slots already have a file on disk (gallery badges).
  localSlots: (payload) =>
    request('/api/local/slots', { method: 'POST', body: JSON.stringify(payload) }),
  localDelete: (paths) =>
    request('/api/local/delete', { method: 'POST', body: JSON.stringify({ paths }) }),
  localFileUrl: (file) =>
    `/api/local/file?path=${encodeURIComponent(file.path)}&v=${file.modified}-${file.size}`,

  // Settings
  getSettings: () => request('/api/settings'),
  putSettings: (payload) =>
    request('/api/settings', { method: 'PUT', body: JSON.stringify(payload) }),
  getLibraries: () => request('/api/settings/libraries'),
  // Connections (TMDB / Plex / Silo) and log level: .env values that can
  // be overridden here. Secrets come back masked, never in full.
  getConnection: () => request('/api/settings/connection', { cache: 'no-store' }),
  putConnection: (changes) =>
    request('/api/settings/connection', { method: 'PUT', body: JSON.stringify(changes) }),
  testTmdb: () => request('/api/settings/test/tmdb', { method: 'POST', body: '{}' }),
  putLibraries: (payload) =>
    request('/api/settings/libraries', { method: 'PUT', body: JSON.stringify(payload) }),

  // Session (how this browser is signed in)
  session: () => request('/api/session'),

  // History
  getHistory: () => request('/api/history'),
  clearHistory: () => request('/api/history', { method: 'DELETE' }),
  removeHistory: (id) => request(`/api/history/${id}`, { method: 'DELETE' })
};
