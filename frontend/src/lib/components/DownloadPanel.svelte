<script>
  // Progress for the app-wide download queue (stores/downloads.svelte.js).
  // Shown on every screen while files are pending, so it is obvious that a
  // download is still running, with a Stop button.
  import { downloads } from '../stores/downloads.svelte.js';

  const job = $derived(downloads.activeJob);
  const queued = $derived(Math.max(0, downloads.jobs.length - 1));
  const pct = $derived(downloads.total ? Math.round((downloads.done / downloads.total) * 100) : 0);
</script>

{#if job}
  <div class="dl-panel" role="status" aria-live="polite">
    <div class="dl-top">
      <span class="mini-spinner"></span>
      <span class="dl-title">
        Downloading {Math.min(downloads.done + 1, downloads.total)} of {downloads.total}
      </span>
      <button class="dl-stop" onclick={() => downloads.stopAll()} title="Stop after the current file">Stop</button>
    </div>
    <div class="dl-bar" aria-hidden="true"><div class="dl-fill" style={`width: ${pct}%`}></div></div>
    <div class="dl-detail">
      <span class="dl-file">{downloads.current}</span>
      <span class="dl-label">{job.label}{queued ? ` · ${queued} more queued` : ''}</span>
    </div>
    <div class="dl-note">You can keep browsing; keep this page open until it finishes.</div>
  </div>
{/if}

<style>
  .dl-panel {
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    border-left: 3px solid var(--accent);
    border-radius: var(--radius-sm);
    box-shadow: 0 8px 30px rgba(0, 0, 0, 0.45);
    padding: 10px 14px 10px;
    width: 360px; max-width: 100%;
    display: flex; flex-direction: column; gap: 7px;
    animation: toast-in 0.2s ease-out;
  }
  .dl-top { display: flex; align-items: center; gap: 8px; }
  .dl-title { font-weight: 600; font-size: 13px; flex: 1; }
  .dl-stop {
    background: transparent; border: 1px solid var(--border); color: var(--text-secondary);
    border-radius: var(--radius-sm); padding: 3px 10px; font-size: 12px; cursor: pointer;
  }
  .dl-stop:hover { color: var(--text); border-color: var(--danger); }
  .dl-bar { height: 6px; border-radius: 3px; background: var(--border); overflow: hidden; }
  .dl-fill { height: 100%; background: var(--accent); border-radius: 3px; transition: width 0.25s ease-out; }
  .dl-detail { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
  .dl-file { font-family: var(--mono); font-size: 12px; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .dl-label { font-size: 12px; color: var(--text-secondary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .dl-note { font-size: 11px; color: var(--text-tertiary); }
  @media (max-width: 640px) { .dl-panel { width: auto; } }
</style>
