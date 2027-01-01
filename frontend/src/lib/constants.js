// constants.js — shared UI values: media types, grid sizes with their keyboard shortcuts,
// per-image-type column counts, and aspect ratios.

export const MEDIA_TYPES = [
  { id: 'tv', title: 'Shows', icon: 'tv' },
  { id: 'movie', title: 'Movies', icon: 'film' },
  { id: 'collection', title: 'Collections', icon: 'stack' }
];

// Default search type (desktop defaulted plain Return to TV/Shows).
export const DEFAULT_MEDIA_TYPE = 'tv';

export const IMAGE_TABS = [
  { id: 'poster', title: 'Posters' },
  { id: 'backdrop', title: 'Backdrops' },
  { id: 'logo', title: 'Logos' }
];

// Grid sizes with Control+number shortcuts.
export const GRID_SIZES = [
  { id: 'tiny', name: 'Tiny', shortcut: '1' },
  { id: 'small', name: 'Small', shortcut: '2' },
  { id: 'medium', name: 'Medium', shortcut: '3' },
  { id: 'large', name: 'Large', shortcut: '4' }
];

// Column counts per grid size, differing by image type.
// Posters are narrower so more fit per row than backdrops/logos.
const POSTER_COLUMNS = { tiny: 8, small: 6, medium: 5, large: 4 };
const WIDE_COLUMNS = { tiny: 5, small: 4, medium: 3, large: 2 };

// Phones: the desktop counts are tuned for a ~1200px window; on a ~390px
// phone Tiny (8 posters across) gives ~35px thumbnails. So on phones the
// scale starts where desktop Medium is and goes up from there: Tiny = the
// desktop Medium column count, Small = desktop Large, then larger still.
// Wide images (backdrops, logos, title cards) bottom out at one per row, so
// Medium and Large are both full width.
const PHONE_POSTER_COLUMNS = { tiny: 5, small: 4, medium: 3, large: 2 };
const PHONE_WIDE_COLUMNS = { tiny: 3, small: 2, medium: 1, large: 1 };

/**
 * @param {string} gridSizeId  'tiny' | 'small' | 'medium' | 'large'
 * @param {string} imageType   'poster' or anything wide
 * @param {boolean} [phone]    use the phone scale (see stores/viewport)
 */
export function columnCount(gridSizeId, imageType, phone = false) {
  const narrow = imageType === 'poster';
  const map = phone
    ? (narrow ? PHONE_POSTER_COLUMNS : PHONE_WIDE_COLUMNS)
    : (narrow ? POSTER_COLUMNS : WIDE_COLUMNS);
  return map[gridSizeId] ?? map.medium;
}

// Mediux asset kinds, in display order, with the file each one saves as.
export const MEDIUX_KINDS = [
  { id: 'poster', title: 'Posters', single: 'Poster', ratio: 2 / 3, file: 'poster.jpg' },
  { id: 'backdrop', title: 'Backdrops', single: 'Backdrop', ratio: 16 / 9, file: 'backdrop.jpg' },
  { id: 'logo', title: 'Logos', single: 'Logo', ratio: 16 / 9, file: 'logo.png' },
  { id: 'squareArt', title: 'Square art', single: 'Square art', ratio: 1, file: 'squareArt.jpg' },
  { id: 'seasonPoster', title: 'Season posters', single: 'Season poster', ratio: 2 / 3, file: 'SeasonNN.jpg', seasonal: true },
  { id: 'seasonBackdrop', title: 'Season backdrops', single: 'Season backdrop', ratio: 16 / 9, file: 'SeasonNN_background.jpg', seasonal: true },
  { id: 'titlecard', title: 'Title cards', single: 'Title card', ratio: 16 / 9, file: 'Season NN/SNNENN.jpg', seasonal: true }
];

// Kinds that belong to a whole title (as opposed to one season).
export const MEDIUX_TITLE_KINDS = ['poster', 'backdrop', 'logo', 'squareArt'];

export function mediuxColumnCount(gridSizeId, kindId, phone = false) {
  const narrow = kindId === 'poster' || kindId === 'seasonPoster' || kindId === 'squareArt';
  return columnCount(gridSizeId, narrow ? 'poster' : 'backdrop', phone);
}

// Mediux image URLs (https://docs.mediux.io/api/guides/image-urls). Responses
// give { id, ext }; thumbnails are AVIF on img.mediux.io. Every community
// slot has 'placeholder' and 'w300'; backdrops also have 'w1920'.
const MEDIUX_IMG = 'https://img.mediux.io';
export const mediuxImage = {
  thumb: (a) => `${MEDIUX_IMG}/assets/w300/${a.id}.avif`,
  placeholder: (a) => `${MEDIUX_IMG}/assets/placeholder/${a.id}.avif`,
  original: (a) => `${MEDIUX_IMG}/assets/original/${a.id}.${a.ext}`,
  // To look at an image large, best first. Mediux's resized copies stop at
  // w300 (backdrops: w1920); its JPG copies are 1000x1500 for a poster, and
  // are only to be used while /config offers them (jpg). Logos have neither,
  // so they use the original, which is also Mediux's own last fallback.
  large: (a, jpg) => [
    ...(a.kind === 'backdrop' || a.kind === 'seasonBackdrop' ? [`${MEDIUX_IMG}/assets/w1920/${a.id}.avif`] : []),
    ...(jpg && a.kind !== 'logo' ? [`${MEDIUX_IMG}/assets/jpg/${a.id}.jpg`] : []),
    `${MEDIUX_IMG}/assets/original/${a.id}.${a.ext}`
  ]
};

// Mediux language codes: 'xx' means textless.
export function mediuxLanguageName(code, names = {}) {
  if (!code) return 'Unknown language';
  if (code === 'xx') return 'Textless';
  if (names[code]) return names[code];
  try {
    return new Intl.DisplayNames(['en'], { type: 'language' }).of(code) ?? code.toUpperCase();
  } catch {
    return code.toUpperCase();
  }
}

// Aspect ratios (width / height) for placeholder sizing.
export const ASPECT_RATIO = {
  poster: 2 / 3,
  backdrop: 16 / 9,
  logo: 16 / 9
};
