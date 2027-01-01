<script>
  // The bar at the bottom of a gallery once artwork has been saved from it:
  // sends just those images to the media servers, without going back to the
  // results. The buttons follow the same settings as the results' (only the
  // servers set up, one Update Servers button when they are combined).
  // At the bottom so that its arrival does not move the images being tapped.
  import { newSaves } from '../stores/newSaves.svelte.js';
  import { downloads } from '../stores/downloads.svelte.js';
  import Icon from './Icon.svelte';

  let {
    item, mediaType, plexEnabled = true, siloEnabled = false, combineUpdates = false, onUpdate
  } = $props();

  const waiting = (servers) => newSaves.list(mediaType, item.id, servers).length;
  const plex = $derived(plexEnabled ? waiting(['plex']) : 0);
  const silo = $derived(siloEnabled ? waiting(['silo']) : 0);
  const both = $derived(plexEnabled && siloEnabled && combineUpdates);
  const total = $derived(waiting([...(plexEnabled ? ['plex'] : []), ...(siloEnabled ? ['silo'] : [])]));
  // Wait for the queue, so a set is sent whole.
  const busy = $derived(downloads.active);
  const images = (n) => `${n} new ${n === 1 ? 'image' : 'images'}`;
  const hint = (n, name) => (busy ? 'Available when the downloads finish' : `Send the ${images(n)} to ${name}`);

  // Toasts sit in the same corner: lift them above the bar while it shows.
  let height = $state(0);
  $effect(() => {
    document.documentElement.style.setProperty('--bottom-bar', total ? `${height}px` : '0px');
    return () => document.documentElement.style.removeProperty('--bottom-bar');
  });
</script>

{#if total}
  <div class="new-saves" bind:offsetHeight={height}>
    <span class="text">{images(total)} saved, not sent yet</span>
    <span class="actions">
      {#if both}
        <button class="btn servers" disabled={busy} title={hint(total, 'Plex and Silo')} onclick={() => onUpdate?.('both')}>
          <Icon name="servers" size={15} /> Update Servers
        </button>
      {:else}
        {#if plex}
          <button class="btn plex" disabled={busy} title={hint(plex, 'Plex')} onclick={() => onUpdate?.('plex')}>
            <Icon name="squareChevronRight" size={15} /> Update Plex{plex !== total ? ` (${plex})` : ''}
          </button>
        {/if}
        {#if silo}
          <button class="btn silo" disabled={busy} title={hint(silo, 'Silo')} onclick={() => onUpdate?.('silo')}>
            <Icon name="pyramid" size={15} /> Update Silo{silo !== total ? ` (${silo})` : ''}
          </button>
        {/if}
      {/if}
    </span>
  </div>
{/if}

<style>
  .new-saves {
    display: flex; align-items: center; justify-content: space-between; gap: 10px 16px; flex-wrap: wrap;
    padding: 10px max(20px, env(safe-area-inset-right)) max(10px, env(safe-area-inset-bottom)) max(20px, env(safe-area-inset-left));
    background: var(--bg-elevated); border-top: 1px solid var(--border);
  }
  .text { font-size: 13px; }
  .actions { display: flex; gap: 8px; flex-wrap: wrap; }
  /* Same colours as the results' buttons. */
  .btn { font-weight: 600; }
  .plex { background: #e5a00d; border-color: #e5a00d; color: #1f2326; }
  .silo { background: #01b4e4; border-color: #01b4e4; color: #1f2326; }
  .servers { background: var(--accent-fill); border-color: var(--accent-fill); color: #fff; }
  .btn:disabled { opacity: 0.55; }
  @media (max-width: 640px) {
    .actions { width: 100%; }
    .actions .btn { flex: 1; justify-content: center; }
  }
</style>
