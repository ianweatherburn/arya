<script>
  // Minimal inline-SVG icon set.
  // Each icon is a 24x24 path drawn with currentColor.
  let { name, size = 16 } = $props();

  // Icons drawn as outlines rather than filled shapes.
  const stroked = new Set(['bolt', 'alert', 'flip', 'download', 'back', 'copy', 'refresh', 'folder', 'folderOpen', 'squareChevronRight', 'pyramid', 'libraryScan', 'servers', 'tag', 'zoomIn']);

  const paths = {
    bolt: 'M13 2L4 14h7l-1 8 9-12h-7z',
    search: 'M11 4a7 7 0 1 0 4.9 12l4.3 4.3 1.4-1.4-4.3-4.3A7 7 0 0 0 11 4zm0 2a5 5 0 1 1 0 10 5 5 0 0 1 0-10z',
    close: 'M6.4 5L5 6.4 10.6 12 5 17.6 6.4 19 12 13.4 17.6 19 19 17.6 13.4 12 19 6.4 17.6 5 12 10.6z',
    clock: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zm0 2a7 7 0 1 1 0 14 7 7 0 0 1 0-14zm-1 2v6l5 3 .9-1.6L13 12V7z',
    tv: 'M3 5h18a1 1 0 0 1 1 1v11a1 1 0 0 1-1 1h-7v2h3v2H7v-2h3v-2H3a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1zm1 2v9h16V7z',
    film: 'M4 3h16a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1zm1 2v2h2V5zm0 4v2h2V9zm0 4v2h2v-2zm0 4v2h2v-2zm12 0v2h2v-2zm0-4v2h2v-2zm0-4v2h2V9zm0-4v2h2V5zM9 5v14h6V5z',
    stack: 'M12 2l9 5-9 5-9-5zm0 2.3L7.2 7 12 9.7 16.8 7zM3 12l9 5 9-5-1.9-1.1L12 14.9 4.9 10.9zm0 5l9 5 9-5-1.9-1.1L12 19.9 4.9 15.9z',
    settings: 'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zm0 2a2 2 0 1 1 0 4 2 2 0 0 1 0-4zm7.4 2c0-.5 0-.9-.1-1.4l2-1.6-2-3.4-2.4 1a7.3 7.3 0 0 0-2.4-1.4L14 2h-4l-.5 2.8c-.9.3-1.7.8-2.4 1.4l-2.4-1-2 3.4 2 1.6a7.7 7.7 0 0 0 0 2.8l-2 1.6 2 3.4 2.4-1c.7.6 1.5 1.1 2.4 1.4L10 22h4l.5-2.8c.9-.3 1.7-.8 2.4-1.4l2.4 1 2-3.4-2-1.6c.1-.5.1-.9.1-1.4z',
    flip: 'M12 3v18M7 7l-4 5 4 5zm10 0l4 5-4 5z',
    download: 'M12 3v10m0 0l4-4m-4 4L8 9M5 19h14',
    chevron: 'M7 10l5 5 5-5z',
    check: 'M9 16.2l-3.5-3.5L4 14.2 9 19.2 20 8.2l-1.5-1.5z',
    trash: 'M9 3h6l1 2h4v2H4V5h4zm-3 4h12l-1 13a1 1 0 0 1-1 1H8a1 1 0 0 1-1-1z',
    back: 'M15 6l-6 6 6 6',
    refresh: 'M20 12a8 8 0 1 1-2.34-5.66M20 4v5h-5',
    folder: 'M3 6.5A1.5 1.5 0 0 1 4.5 5H9l2 2.5h8.5A1.5 1.5 0 0 1 21 9v9.5a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5z',
    // Open folder: the local-artwork panel is showing.
    folderOpen: 'M3 18.5v-12A1.5 1.5 0 0 1 4.5 5H9l2 2.5h6.5A1.5 1.5 0 0 1 19 9v1.5 M3 18.5l2.4-6.8A1.5 1.5 0 0 1 6.8 10.7h13.4a1 1 0 0 1 .95 1.3l-2.1 6.9a1.5 1.5 0 0 1-1.45 1.1H4.5A1.5 1.5 0 0 1 3 18.5z',
    // From Lucide (lucide.dev, ISC licence, v1.73.0); <rect> rewritten as a path.
    squareChevronRight: 'M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z M10 8l4 4-4 4',
    // Two stacked servers with an upload arrow: Update Servers.
    servers: 'M4 3h11a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z M4 14h11a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2z M6 6.5h.01 M6 17.5h.01 M21 10v11 M18 13l3-3 3 3',
    pyramid: 'M2.5 16.88a1 1 0 0 1-.32-1.43l9-13.02a1 1 0 0 1 1.64 0l9 13.01a1 1 0 0 1-.32 1.44l-8.51 4.86a2 2 0 0 1-1.98 0Z M12 2v20',
    // Scan corners around a shelf: full library scan.
    libraryScan: 'M3 7V5a2 2 0 0 1 2-2h2 M17 3h2a2 2 0 0 1 2 2v2 M21 17v2a2 2 0 0 1-2 2h-2 M7 21H5a2 2 0 0 1-2-2v-2 M8 8v8 M12 8v8 M15 8.3l2.2 7.6',
    // Luggage tag (Lucide): genres, collections and labels.
    tag: 'M12.586 2.586A2 2 0 0 0 11.172 2H4a2 2 0 0 0-2 2v7.172a2 2 0 0 0 .586 1.414l8.704 8.704a2.426 2.426 0 0 0 3.42 0l6.58-6.58a2.426 2.426 0 0 0 0-3.42z M7.5 7.5h.01',
    // Magnifying glass with a plus (Lucide): view an image large.
    zoomIn: 'M11 3a8 8 0 1 0 0 16 8 8 0 0 0 0-16z M21 21l-4.35-4.35 M11 8v6 M8 11h6',
    // Circle with an exclamation mark (error notices).
    alert: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z M12 7.5v5.5 M12 16.2v.3',
    copy: 'M10 8h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H10a2 2 0 0 1-2-2V10a2 2 0 0 1 2-2z M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2'
  };

  const d = $derived(paths[name] ?? '');
</script>

<svg
  width={size}
  height={size}
  viewBox="0 0 24 24"
  fill={stroked.has(name) ? 'none' : 'currentColor'}
  stroke={stroked.has(name) ? 'currentColor' : 'none'}
  stroke-width={stroked.has(name) ? 2 : 0}
  stroke-linecap="round"
  stroke-linejoin="round"
  aria-hidden="true"
>
  <path d={d} />
</svg>
