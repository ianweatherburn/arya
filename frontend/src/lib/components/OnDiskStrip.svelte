<script>
  // "On disk" strip for a gallery view whose images all save to one file
  // (a title's poster, backdrop, logo or square art). Every image there
  // would replace the same file, so instead of badging each tile, this
  // shows what is on disk now.
  //
  // files: undefined (not checked yet) | null (could not check) | [] | [files]
  import { api } from '../api.js';

  let { files, noun = 'image' } = $props();

  const shown = $derived((files ?? []).slice(0, 3));
</script>

{#if files === null}
  <div class="strip tertiary">Could not check the local store for this {noun}.</div>
{:else if files && files.length === 0}
  <div class="strip tertiary"><span class="tag none">Not on disk</span> No {noun} in the local store yet.</div>
{:else if files}
  <div class="strip">
    <span class="tag">On disk</span>
    {#each shown as f (f.path)}
      <span class="file" title={f.path}>
        <img src={api.localThumbUrl(f, 160)} alt={f.name} loading="lazy" />
        <span class="name">{f.name}</span>
      </span>
    {/each}
    {#if files.length > shown.length}<span class="tertiary">+{files.length - shown.length} more</span>{/if}
    <span class="tertiary note">Saving another {noun} replaces {files.length === 1 ? 'it' : 'them'} or saves beside {files.length === 1 ? 'it' : 'them'}.</span>
  </div>
{/if}

<style>
  .strip {
    display: flex; align-items: center; gap: 12px; flex-wrap: wrap;
    font-size: 12px; margin: 0 0 14px;
  }
  .tag {
    font-size: 11px; font-weight: 600; padding: 2px 8px; border-radius: 999px;
    background: color-mix(in srgb, var(--accent) 22%, transparent); color: var(--text);
    border: 1px solid color-mix(in srgb, var(--accent) 55%, transparent);
  }
  .tag.none { background: transparent; border-color: var(--border); color: var(--text-secondary); font-weight: 500; }
  .file { display: inline-flex; align-items: center; gap: 6px; color: var(--text-secondary); }
  .file img {
    height: 44px; width: auto; max-width: 90px; object-fit: contain;
    border-radius: 4px; background: var(--bg-input);
  }
  .name { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; }
  .note { flex-basis: 100%; }
  @media (min-width: 900px) { .note { flex-basis: auto; } }
</style>
