<script>
  // Renders the active dialog from the dialog store. Mounted once in App.
  import { dialog } from '../stores/dialog.svelte.js';
  import { isDefaultEnter } from '../dialogKeys.js';
  import { modalFocus } from '../modalFocus.js';

  // Enter presses the default choice (the primary option, else the first);
  // Escape presses Cancel. The default button also gets focus, so it is
  // visibly the one Enter will press. Tabbing to another button and
  // pressing Enter presses that button instead.
  function defaultOption(d) {
    return d.options.find((o) => o.primary) ?? d.options[0] ?? null;
  }

  function onKeydown(e) {
    if (!dialog.current) return;
    if (e.key === 'Escape') {
      // Swallow it so the gallery underneath does not close as well.
      e.preventDefault();
      e.stopImmediatePropagation();
      dialog.answer(null);
    } else if (e.key === 'Enter') {
      // Always swallow Enter while the dialog is up, so nothing underneath
      // (a search box, the Update Plex dialog) acts on it too.
      e.stopImmediatePropagation();
      if (!isDefaultEnter(e)) return; // focused button handles it natively
      e.preventDefault();
      const o = defaultOption(dialog.current);
      dialog.answer(o ? o.id : null);
    }
  }
</script>

<svelte:window onkeydowncapture={onKeydown} />

{#if dialog.current}
  {#key dialog.current}
  {@const d = dialog.current}
  {@const def = defaultOption(d)}
  <div
    class="backdrop"
    role="presentation"
    onclick={(e) => { if (e.target === e.currentTarget) dialog.answer(null); }}
  >
    <div class="box" role="alertdialog" aria-modal="true" use:modalFocus aria-labelledby="dlg-title">
      <div class="title" id="dlg-title">{d.title}</div>
      <p class="msg">{d.message}</p>
      {#if d.detail}<p class="detail tertiary">{d.detail}</p>{/if}
      <div class="actions">
        <button class="btn" onclick={() => dialog.answer(null)}>Cancel <kbd>Esc</kbd></button>
        {#each d.options as o (o.id)}
          {#if o === def}
            <button data-autofocus class="btn" class:btn-primary={o.primary} class:danger={o.danger} onclick={() => dialog.answer(o.id)}>{o.label} <kbd>↵</kbd></button>
          {:else}
            <button class="btn" class:btn-primary={o.primary} class:danger={o.danger} onclick={() => dialog.answer(o.id)}>{o.label}</button>
          {/if}
        {/each}
      </div>
    </div>
  </div>
  {/key}
{/if}

<style>
  .backdrop {
    position: fixed; inset: 0; z-index: 900;
    background: rgba(0,0,0,0.55);
    display: flex; align-items: center; justify-content: center; padding: 20px;
  }
  .box {
    background: var(--bg-elevated); border: 1px solid var(--border); border-radius: 12px;
    width: 440px; max-width: 100%; padding: 18px 20px 16px;
    box-shadow: 0 20px 60px rgba(0,0,0,.5);
  }
  .title { font-weight: 600; font-size: 15px; margin-bottom: 8px; }
  .msg { margin: 0 0 6px; white-space: pre-line; }
  .detail { margin: 0; font-size: 12px; white-space: pre-line; }
  .actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 18px; flex-wrap: wrap; }
  kbd {
    font: inherit; font-size: 10px; opacity: 0.65; margin-left: 4px;
    border: 1px solid currentColor; border-radius: 4px; padding: 0 4px;
  }
  @media (hover: none) and (pointer: coarse) { kbd { display: none; } }
  .btn.danger { background: var(--danger-fill); border-color: var(--danger-fill); color: #fff; }
  .btn.danger:hover { background: #b53333; border-color: #b53333; }
</style>
