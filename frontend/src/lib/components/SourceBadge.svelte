<script>
  // An artwork source's logo, as a link to its website. Looks the same as the
  // plain .source-badge (app.css).
  let { source, href, title, onclick = undefined, children } = $props();
</script>

<a class="source-badge {source}" {href} {title} {onclick} target="_blank" rel="noopener noreferrer">{@render children()}</a>

<style>
  a { position: relative; text-decoration: none; cursor: pointer; }
  a:hover { text-decoration: none; }
  /* A larger area to tap, without changing the size. */
  a::after { content: ''; position: absolute; inset: -9px -6px; }
  @media (hover: hover) { a:hover { background: color-mix(in srgb, currentColor 16%, transparent); } }
</style>
