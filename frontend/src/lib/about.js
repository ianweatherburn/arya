// about.js — content of the About screen (AboutContent.svelte): what changed
// in each release, newest first, and the services this app works with.
// Add an entry here whenever VERSION changes.

export const RELEASES = [
  {
    version: '1.96',
    date: 'January 2027',
    changes: [
      'The large view of a gallery image has a Save button, which does the same as tapping its thumbnail. If Flip is on, the image is shown and saved mirrored.',
      'Swipe down to close any large image.'
    ]
  },
  {
    version: '1.95',
    date: 'January 2027',
    changes: [
      'The line at the bottom of every screen is gone. How you are signed in, and Sign out, are in Settings > General; the TMDB notice is in Settings > About.'
    ]
  },
  {
    version: '1.94',
    date: 'January 2027',
    changes: [
      'Settings > General now shows how you are signed in: with the password, or from a trusted network without one.',
      'In Settings > Connections, Plex Unavailable Manager is now last and has a coloured name like the others.'
    ]
  },
  {
    version: '1.93',
    date: 'January 2027',
    changes: [
      'The row with the folder name, Select and Refresh stays at the bottom of the screen while you look through a title\'s artwork.'
    ]
  },
  {
    version: '1.92',
    date: 'January 2027',
    changes: [
      'The folder name, Select and Refresh are now at the bottom of a title\'s artwork. While you select images, Delete stays on screen.'
    ]
  },
  {
    version: '1.91',
    date: 'January 2027',
    changes: [
      'What Mediux has that you have not downloaded is now listed below the artwork on disk, not above it.',
      'On a computer, the update buttons of a title are at the bottom right, level with the last artwork source.'
    ]
  },
  {
    version: '1.90',
    date: 'January 2027',
    changes: [
      'On a phone, TMDB, Mediux and TPDb sit side by side. Tap one to see its buttons; its arrow opens the title on that website.',
      'New setting: Preferred artwork source on phones, in Settings > General. It starts as TMDB.'
    ]
  },
  {
    version: '1.89',
    date: 'January 2027',
    changes: [
      'On a phone, the heading of an artwork gallery is three tidy lines: the source and kind, the title, then how many there are.',
      'Links to TMDB, Mediux and ThePosterDB in the galleries are now just an arrow.'
    ]
  },
  {
    version: '1.88',
    date: 'January 2027',
    changes: [
      'Look before you save: the magnifying glass on each gallery image shows it large, with swipe and arrow keys to go through the rest.',
      'ThePosterDB sets show a poster, so you can see which one is worth opening.',
      'The TMDB, Mediux and TPDb logos beside a title open it on their websites.',
      'The {tmdb-ID} in a folder name opens the title on TMDB, and the TMDB and Mediux galleries link to their websites in the heading.'
    ]
  },
  {
    version: '1.87',
    date: 'January 2027',
    changes: [
      'Loading shows the shape of what is coming instead of a spinner, and posters fade in as they arrive.',
      'Every gallery and the update dialog now use the same mark for an image that is waiting, being saved, saved or failed. Failed saves are marked in the Mediux and ThePosterDB galleries too.',
      'The Shows / Movies / Collections, sort and grid size pickers have a new look, and the arrow keys work in them.',
      'Small grey text, links and blue buttons are easier to read.',
      'Keyboard: Tab stays inside an open dialog, and closing it returns to the button that opened it.',
      'On a phone, the sort button above the library stays on one line.'
    ]
  },
  {
    version: '1.86',
    date: 'January 2027',
    changes: [
      'Flip works in the Mediux and ThePosterDB galleries too, ZIP imports included: turn on Flip, or Alt-click, to save that one image mirrored.',
      'Updating Plex or Silo shows each image as it is sent: waiting, uploading, uploaded or failed (and why), with a count for every season and a progress bar for each server.',
      'Closing the update dialog during an upload no longer loses the notice at the end, and the images that arrived are no longer offered again.',
      'Images that have to be re-encoded (flipped, or converted to JPEG) are saved at JPEG quality 85. TMDB flips used 60 before.'
    ]
  },
  {
    version: '1.85',
    date: 'December 2026',
    changes: [
      'Edit tags: a new button on each movie and show adds or removes genres, collections and labels in Plex, Plex 4K and Silo. It suggests tags your servers already use and remembers the ones you added last.'
    ]
  },
  {
    version: '1.84',
    date: 'December 2026',
    changes: [
      'Esc goes back from a title or a search, as it already did in the artwork galleries.'
    ]
  },
  {
    version: '1.83',
    date: 'December 2026',
    changes: [
      'Back: a button at the top left returns from a title or a search to where you were, at the same place in the list. On a phone, swipe right. The browser\'s own back works too.',
      'The library posters refresh by themselves once they are older than the new Refresh interval in Settings > General (120 minutes to start with). It replaces the "Library list" hours under Advanced.',
      'The poster grid opens at once from the saved list and updates in the background, without moving the posters you are looking at.',
      'A title that is not found in Silo can be searched for with a different title or year, as with Plex. In Update Servers, each server has its own.',
      'Silo titles without a TMDB ID are found by their exact title and year.'
    ]
  },
  {
    version: '1.82',
    date: 'December 2026',
    changes: [
      'Update Plex, Update Silo and Update Servers on a title now go straight to the images you just saved for it, already selected. With nothing new, everything is selected as before.',
      'Images waiting to be sent are remembered when you reload the page.'
    ]
  },
  {
    version: '1.81',
    date: 'December 2026',
    changes: [
      'Update your servers from the artwork galleries: after you save images from TMDB, Mediux or ThePosterDB, a bar offers to send just those to Plex, Silo or both.'
    ]
  },
  {
    version: '1.80',
    date: 'December 2026',
    changes: [
      'Plex is no longer required: use Arya with Plex, Silo or both. At least one must be set up.',
      'The library poster grid shows titles from both servers. A title on both is one poster, and a badge marks titles that only one server has.',
      'Silo collections: they appear in the grid, and Update Silo sends their poster and backdrop.',
      'If one server cannot be reached, the grid still shows the titles of the other.'
    ]
  },
  {
    version: '1.79',
    date: 'December 2026',
    changes: [
      'Free software under the AGPL-3.0 licence. About links to the source code.',
      'Artwork previews: Update Plex, Update Silo and Update Servers show a thumbnail of each image before you send it. Tap one to view it full screen.',
      'About screen: tap the version number in the title bar, or open Settings > About.',
      'Full library scan: the Plex and Silo buttons now match Update Plex and Update Silo, and a caution explains that a scan can take a very long time.',
      'Sign-in allows 10 attempts per address every 15 minutes, to stop password guessing.',
      "Reading ThePosterDB's website is off on new installs. Existing installs keep their setting, and ZIP import stays on.",
      'Silo needs both a server address and an API key. There is no built-in address any more.'
    ]
  },
  {
    version: '1.74',
    date: 'December 2026',
    changes: [
      'Full library scan: send the artwork saved on disk for every title to Plex or Silo, with progress, history, cancel and resume.',
      'Optional Update Servers button that updates Plex and Silo together.'
    ]
  },
  {
    version: '1.70',
    date: 'December 2026',
    changes: [
      'ThePosterDB as an artwork source, by website or ZIP import.',
      'TMDB, Mediux and ThePosterDB can each be turned on or off.'
    ]
  }
];

// Where the source is. If you run a changed version for other people, the
// AGPL asks you to offer them your source: point this at it.
export const SOURCE_URL = 'https://github.com/ianweatherburn/arya';

export const SERVICES = [
  { badge: 'tmdb', name: 'TMDB', url: 'https://www.themoviedb.org', text: 'Search, titles, and posters, backdrops and logos.' },
  { badge: 'mediux', name: 'Mediux', url: 'https://mediux.io', text: 'Community artwork, credited to its creators in the gallery.' },
  { badge: 'tpdb', name: 'ThePosterDB', url: 'https://theposterdb.com', text: 'Community posters and sets.' },
  { badge: 'plex', name: 'Plex', url: 'https://www.plex.tv', text: 'Media server that artwork can be sent to.' },
  { badge: 'silo', name: 'Silo', url: 'https://siloserver.org', text: 'Media server that artwork can be sent to.' }
];
