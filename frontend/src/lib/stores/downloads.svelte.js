// downloads.svelte.js — app-wide artwork download queue.
//
// Saves used to run inside the gallery that started them, so their progress
// disappeared from view when the user went Back or searched again. They now
// run here, at app level, one file at a time:
//   - closing a gallery, searching again or opening another title does not
//     interrupt them, and the progress panel stays on screen everywhere;
//   - per-file state ('queued' | 'saving' | 'saved' | 'failed') is kept by a
//     key, so a reopened gallery still shows its spinners and ticks;
//   - the browser asks before a reload or tab close while files are pending;
//   - the screen is kept awake (Wake Lock API, where supported) so a phone
//     does not lock and pause the page mid-download.
// Only leaving the page itself (reload, closing the tab, a long time in the
// background on a phone) still stops a run; that would need server-side jobs.

import { toasts } from './toast.svelte.js';

/**
 * A job is a list of files saved in order, e.g. one Mediux season or one
 * TMDB image.
 * @typedef {{ key: string, name: string, run: (memo: object) => Promise<'saved'|'failed'|'cancelled'> }} DownloadItem
 * @typedef {{ saved: number, failed: number, stopped: boolean, total: number }} JobResult
 * @typedef {{
 *   label: string,                  // e.g. "Mediux · McQuown · Season 2"
 *   groupKey?: string,              // lets a gallery show this job's progress on its button
 *   items: DownloadItem[],
 *   onFinish?: (r: JobResult) => void   // toasts; default summary otherwise
 * }} JobSpec
 */

class DownloadQueue {
  /** Jobs waiting or running, in order. The first one is running. */
  jobs = $state([]);
  /** Per-file state by item key. */
  status = $state({});
  /** Name of the file being saved right now. */
  current = $state('');
  /** Files finished / total since the queue last went idle (for the bar). */
  done = $state(0);
  total = $state(0);

  #seq = 0;
  #running = false;
  #stop = false;
  #wakeLock = null;

  get active() { return this.jobs.length > 0; }
  get activeJob() { return this.jobs[0] ?? null; }

  /** Progress of a job by groupKey: { done, total, queued } or null. */
  jobFor(groupKey) {
    const i = this.jobs.findIndex((j) => j.groupKey === groupKey);
    if (i === -1) return null;
    const j = this.jobs[i];
    return { done: j.done, total: j.items.length, queued: i > 0 };
  }

  /** @param {JobSpec} spec */
  enqueue(spec) {
    const items = spec.items.filter((it) => this.status[it.key] !== 'queued' && this.status[it.key] !== 'saving');
    if (items.length === 0) return;
    const job = { ...spec, items, id: ++this.#seq, done: 0 };
    const next = { ...this.status };
    for (const it of items) next[it.key] = 'queued';
    this.status = next;
    this.jobs = [...this.jobs, job];
    this.total += items.length;
    this.#pump();
  }

  /** Stops after the file in flight, and drops everything still queued. */
  stopAll() {
    if (!this.active) return;
    this.#stop = true;
  }

  #set(key, value) {
    const next = { ...this.status };
    if (value === null) delete next[key]; else next[key] = value;
    this.status = next;
  }

  async #pump() {
    if (this.#running) return;
    this.#running = true;
    this.#acquireWakeLock();
    try {
      while (this.jobs.length > 0) {
        const job = this.jobs[0];
        const memo = {}; // overwrite / keep-both answer, asked once per job
        let saved = 0, failed = 0, stopped = false;
        for (const it of job.items) {
          if (this.#stop) { stopped = true; break; }
          this.current = it.name;
          this.#set(it.key, 'saving');
          let outcome;
          try { outcome = await it.run(memo); } catch { outcome = 'failed'; }
          if (outcome === 'cancelled') {
            // Cancelled at the overwrite prompt: that stops this job only.
            this.#set(it.key, null);
            stopped = true;
            break;
          }
          this.#set(it.key, outcome);
          if (outcome === 'failed') failed++; else saved++;
          job.done++;
          this.done++;
          this.jobs = [...this.jobs]; // publish job.done
        }
        // Items never reached lose their 'queued' mark.
        for (const it of job.items) if (this.status[it.key] === 'queued') this.#set(it.key, null);
        this.jobs = this.jobs.slice(1);
        const result = { saved, failed, stopped, total: job.items.length };
        (job.onFinish ?? ((r) => defaultSummary(job.label, r)))(result);

        if (this.#stop) {
          for (const j of this.jobs) {
            for (const it of j.items) if (this.status[it.key] === 'queued') this.#set(it.key, null);
          }
          const dropped = this.jobs.length;
          this.jobs = [];
          if (dropped) toasts.info(`Stopped. ${dropped} queued ${dropped === 1 ? 'download was' : 'downloads were'} cancelled.`);
        }
      }
    } finally {
      this.#running = false;
      this.#stop = false;
      this.current = '';
      this.done = 0;
      this.total = 0;
      this.#releaseWakeLock();
    }
  }

  async #acquireWakeLock() {
    try {
      if (!this.#wakeLock && typeof navigator !== 'undefined' && navigator.wakeLock) {
        this.#wakeLock = await navigator.wakeLock.request('screen');
        this.#wakeLock.addEventListener?.('release', () => { this.#wakeLock = null; });
      }
    } catch { /* not allowed (e.g. page hidden): carry on without it */ }
  }

  #releaseWakeLock() {
    try { this.#wakeLock?.release(); } catch {}
    this.#wakeLock = null;
  }

  // A wake lock is dropped whenever the page is hidden; take it again when
  // the user comes back while files are still pending.
  onVisible() {
    if (this.active) this.#acquireWakeLock();
  }
}

function defaultSummary(label, { saved, failed, stopped, total }) {
  if (stopped) toasts.info(`Stopped. Saved ${saved} of ${total} files from ${label}.`);
  else if (failed === 0) toasts.success(`Saved ${total} ${total === 1 ? 'file' : 'files'} from ${label}.`);
  else toasts.error(`${failed} of ${total} files failed to save from ${label}.`);
}

export const downloads = new DownloadQueue();

if (typeof window !== 'undefined') {
  // Ask before a reload or tab close would cut a download short. Browsers
  // show their own generic wording; iOS Safari ignores this event.
  window.addEventListener('beforeunload', (e) => {
    if (!downloads.active) return;
    e.preventDefault();
    e.returnValue = '';
  });
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') downloads.onVisible();
  });
}
