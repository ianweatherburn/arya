<script>
  // Where one file is: queued, saving, saved or failed. One shape that
  // changes from state to state, the same in every gallery and in the
  // update dialog.
  //   tile    in the corner of an artwork tile, sized with the tile
  //   (else)  in a line of text
  let { status, tile = false, label = null } = $props();

  const LABELS = { queued: 'Queued', saving: 'Saving', saved: 'Saved', failed: 'Save failed' };
  const text = $derived(label ?? LABELS[status]);
</script>

<span class="status {status}" class:tile role="img" aria-label={text} title={text}>
  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <circle class="ring" cx="12" cy="12" r="9" pathLength="100" />
    <path class="check" d="M7.5 12.5l3 3 6-6.5" pathLength="1" />
    <path class="cross" d="M8.75 8.75l6.5 6.5M15.25 8.75l-6.5 6.5" pathLength="1" />
  </svg>
</span>

<style>
  .status { display: inline-flex; flex-shrink: 0; width: 18px; height: 18px; color: var(--text-secondary); }
  svg { display: block; width: 100%; height: 100%; }
  .ring { stroke-width: 2.2; transform-origin: center; transition: stroke-dasharray 0.3s, opacity 0.2s; }
  .queued .ring { stroke-dasharray: 5 7.5; }
  .saving .ring { stroke-dasharray: 65 35; animation: spin 0.9s linear infinite; }
  .saved .ring, .failed .ring { stroke-dasharray: 100 0; }
  path { stroke-width: 2.4; stroke-dasharray: 1; stroke-dashoffset: 1; opacity: 0; transition: stroke-dashoffset 0.25s ease-out 0.08s; }
  .saved .check, .failed .cross { stroke-dashoffset: 0; opacity: 1; }
  .saving { color: var(--accent-text); }
  .saved { color: var(--success); }
  .failed { color: var(--danger-text); }

  /* On artwork: a filled disc, 14% of the tile's width within limits, so it
     does not cover a small poster. */
  .tile {
    position: absolute; top: 6px; right: 6px;
    width: clamp(18px, 14%, 30px); height: auto; aspect-ratio: 1; padding: 2px;
    border-radius: 50%; color: #fff; background: rgba(15, 18, 21, 0.86);
    box-shadow: 0 1px 5px rgba(0, 0, 0, 0.45); transition: background 0.25s;
  }
  .tile.saved { background: #1b8a4b; }
  .tile.failed { background: var(--danger-fill); }
  .tile.saved .ring, .tile.failed .ring { opacity: 0; }
  .tile path { stroke-width: 3; }
</style>
