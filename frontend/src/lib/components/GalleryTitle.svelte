<script>
  // The heading of an artwork gallery. In one line on a wide screen; on a
  // phone in three: source and kind of artwork, the title, then how many
  // there are and the arrow to the source's website.
  import SourceBadge from './SourceBadge.svelte';

  // short: the source's name on the narrowest phones.
  // page: whether the title has a page on the site, for the arrow.
  let { source, name, short = name, heading, item, count = '', href, linkTitle, page = true } = $props();
  const title = $derived(`${item.title}${item.year ? ` (${item.year})` : ''}`);
</script>

<div class="g-title">
  <span class="what">
    <SourceBadge {source} {href} title={linkTitle}><span class="full">{name}</span><span class="short">{short}</span></SourceBadge>
    <span class="heading">{heading}</span>
  </span>
  <span class="dot muted" aria-hidden="true">·</span>
  <span class="name muted" {title}>{title}</span>
  <span class="more tertiary">
    {#if count}<span>{count}</span>{/if}
    {#if page}<a {href} target="_blank" rel="noopener noreferrer" title={linkTitle} aria-label={linkTitle}>↗</a>{/if}
  </span>
</div>

<style>
  .g-title { flex: 1; min-width: 200px; display: flex; flex-wrap: wrap; align-items: center; gap: 2px 8px; font-size: 16px; }
  .what { display: inline-flex; align-items: center; gap: 8px; min-width: 0; }
  .heading { font-weight: 600; white-space: nowrap; }
  .short { display: none; }
  .more { display: inline-flex; align-items: center; gap: 4px; font-size: 12px; white-space: nowrap; }
  .more a { color: inherit; font-size: 15px; line-height: 1; padding: 6px; margin: -6px 0; text-decoration: none; }
  .more a:hover { color: var(--text); }

  @media (max-width: 640px) {
    .g-title { flex-direction: column; flex-wrap: nowrap; align-items: flex-start; gap: 3px; min-width: 0; }
    .what, .name { max-width: 100%; }
    .what :global(.source-badge) { flex-shrink: 0; }
    .heading, .name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .dot { display: none; }
    .more { min-height: 20px; }
    .more a { font-size: 18px; padding: 10px 14px 10px 6px; margin: -10px 0; }
  }
  @media (max-width: 360px) { .full { display: none; } .short { display: inline; } }
</style>
