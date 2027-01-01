<script>
  // Segmented control: pick one of a few options, with a highlight that
  // slides to the choice. To the keyboard and screen readers it is a radio
  // group: one Tab stop, arrow keys to move.
  import Icon from './Icon.svelte';

  // items: [{ id, title, icon?, hint? }]
  let { items, value, onChange, label, small = false, fill = false } = $props();

  let track = $state(null);
  let buttons = $state([]);
  let box = $state(null); // the highlight: { x, w }
  let moving = $state(false); // slide only after the first placement
  const index = $derived(Math.max(0, items.findIndex((i) => i.id === value)));

  function measure() {
    const el = buttons[index];
    if (el?.offsetWidth) box = { x: el.offsetLeft, w: el.offsetWidth };
  }
  $effect(() => { measure(); });
  $effect(() => {
    const ro = new ResizeObserver(measure);
    ro.observe(track);
    const frame = requestAnimationFrame(() => (moving = true));
    return () => { ro.disconnect(); cancelAnimationFrame(frame); };
  });

  function onKeydown(e) {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    const next = {
      ArrowRight: index + 1, ArrowDown: index + 1, ArrowLeft: index - 1, ArrowUp: index - 1,
      Home: 0, End: items.length - 1
    }[e.key];
    if (next === undefined) return;
    e.preventDefault();
    const to = (next + items.length) % items.length;
    if (to === index) return;
    buttons[to]?.focus();
    onChange?.(items[to].id);
  }
</script>

<div class="segment" class:small class:fill class:moving role="radiogroup" aria-label={label} bind:this={track}>
  {#if box}<span class="highlight" style:width={`${box.w}px`} style:transform={`translateX(${box.x}px)`}></span>{/if}
  {#each items as it, i (it.id)}
    <button type="button" role="radio" aria-checked={i === index} tabindex={i === index ? 0 : -1}
      bind:this={buttons[i]} title={it.hint} onclick={() => onChange?.(it.id)} onkeydown={onKeydown}>
      {#if it.icon}<Icon name={it.icon} size={15} />{/if}
      <span>{it.title}</span>
    </button>
  {/each}
</div>

<style>
  .segment {
    position: relative; display: inline-flex; flex-shrink: 0; height: fit-content; padding: 3px;
    background: var(--bg-input); border-radius: 10px; box-shadow: inset 0 0 0 1px var(--border);
  }
  .highlight {
    position: absolute; left: 0; top: 3px; bottom: 3px; border-radius: 7px;
    background: var(--accent-fill); box-shadow: 0 1px 4px rgba(0, 0, 0, 0.4);
  }
  .moving .highlight { transition: transform 0.25s cubic-bezier(0.3, 1.2, 0.5, 1), width 0.25s ease-out; }
  button {
    position: relative; display: inline-flex; align-items: center; justify-content: center; gap: 6px;
    background: none; border: none; border-radius: 7px; color: var(--text-secondary);
    padding: 6px 14px; white-space: nowrap; transition: color 0.15s;
    touch-action: manipulation;
  }
  .small button { padding: 4px 11px; font-size: 12px; }
  button[aria-checked='true'] { color: #fff; }
  @media (hover: hover) { button[aria-checked='false']:hover { color: var(--text); } }

  @media (max-width: 640px) {
    .fill { display: flex; width: 100%; }
    .fill button { flex: 1; padding: 8px 6px; }
  }
</style>
