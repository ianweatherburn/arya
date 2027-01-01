<script>
  // Phones: the artwork sources of a title side by side, one chosen at a time.
  // The chosen one is filled in and gains an arrow to the title on its website.
  // sources: [{ id, name, href, title, onclick? }]
  let { sources, value, onChange } = $props();
</script>

<div class="tabs" class:two={sources.length === 2} role="group" aria-label="Artwork source">
  {#each sources as s (s.id)}
    {@const on = s.id === value}
    <span class="source-badge {s.id}" class:on>
      <button type="button" aria-pressed={on} onclick={() => onChange?.(s.id)}>{s.name}</button>
      {#if on}
        <a href={s.href} onclick={s.onclick} target="_blank" rel="noopener noreferrer" title={s.title} aria-label={s.title}>↗</a>
      {/if}
    </span>
  {/each}
</div>

<style>
  /* Left, middle and right, whatever the width of each. */
  .tabs { display: grid; grid-template-columns: 1fr auto 1fr; align-items: center; width: 100%; }
  .tabs.two { grid-template-columns: 1fr auto; }
  .tabs > :first-child { justify-self: start; }
  .tabs > :last-child:not(:first-child) { justify-self: end; }
  .source-badge { padding: 0; font-size: 11px; transition: background 0.15s; }
  button, a {
    position: relative; display: inline-flex; align-items: center; justify-content: center; min-height: 32px;
    background: none; border: none; color: inherit; font: inherit; letter-spacing: inherit; text-transform: inherit;
    text-decoration: none; touch-action: manipulation; -webkit-tap-highlight-color: transparent;
  }
  button { min-width: 74px; padding: 0 12px; }
  /* Taller to the finger than to the eye. */
  button::after, a::after { content: ''; position: absolute; inset: -6px 0; }
  a { min-width: 34px; padding-right: 4px; font-size: 16px; letter-spacing: 0; border-left: 1px solid rgba(0, 0, 0, 0.28); }
  .on button { min-width: 0; }
  /* Filled with the source's colour, dark text on top. */
  .on.tmdb { background: #01b4e4; border-color: #01b4e4; }
  .on.mediux { background: #e5a00d; border-color: #e5a00d; }
  .on.tpdb { background: #f08072; border-color: #f08072; }
  .on button, .on a { color: #14181b; }
</style>
