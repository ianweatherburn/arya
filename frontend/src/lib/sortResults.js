// sortResults.js — ordering for the search results list.
//
// 'newest' (default): titles that match the search exactly come first, then
// everything else; within each group newest first by release / first-air
// date. Pinning exact matches stops a plain date sort from burying the title
// you typed under newer partial matches (searching "Dune" would otherwise
// list "Dune: Part Two" above both "Dune" films). Undated items (unreleased,
// or collections, which TMDB gives no date) go last in their group.
//
// 'relevance': TMDB's own order, untouched.
//
// Ties keep TMDB's order, so equal dates stay in relevance order.

export const SORT_MODES = [
  { id: 'newest', label: 'Newest' },
  { id: 'relevance', label: 'Best match' }
];

/** Lower-case, accents and punctuation removed, "&" as "and", no leading article. */
export function normaliseTitle(s) {
  return (s ?? '')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim()
    .replace(/^(the|a|an) /, '');
}

/**
 * @param {Array<{title: string, date?: string, year?: string}>} results  in TMDB order
 * @param {string} query
 * @param {'newest'|'relevance'} mode
 */
export function sortResults(results, query, mode = 'newest') {
  if (mode !== 'newest') return results;
  const q = normaliseTitle(query);
  // "YYYY-MM-DD" compares correctly as a string; fall back to the year.
  const dateKey = (r) => r.date || r.year || '';

  return results
    .map((r, i) => ({ r, i, exact: q !== '' && normaliseTitle(r.title) === q, d: dateKey(r) }))
    .sort((a, b) => {
      if (a.exact !== b.exact) return a.exact ? -1 : 1;
      if (!a.d !== !b.d) return a.d ? -1 : 1;          // dated before undated
      if (a.d !== b.d) return a.d < b.d ? 1 : -1;      // newest first
      return a.i - b.i;                                // stable: TMDB order
    })
    .map((x) => x.r);
}
