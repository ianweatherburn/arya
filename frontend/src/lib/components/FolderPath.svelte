<script>
  // A title's folder, with its {tmdb-ID} linked to the title on TMDB. In a
  // narrow space the path is shortened and the link stays.
  import { tmdbUrl } from '../links.js';
  let { path, mediaType } = $props();
  const parts = $derived(path?.match(/^(.*?)(\{tmdb-(\d+)\})(.*)$/));
</script>

{#if parts}
  <span class="path"><span class="text">{parts[1]}</span><a href={tmdbUrl(mediaType, parts[3])} target="_blank"
    rel="noopener noreferrer" title="Open this title on TMDB">{parts[2]}</a><span>{parts[4]}</span></span>
{:else}{path}{/if}

<style>
  .path { display: inline-flex; max-width: 100%; vertical-align: bottom; white-space: pre; }
  .text { overflow: hidden; text-overflow: ellipsis; min-width: 0; }
  a { flex-shrink: 0; }
</style>
