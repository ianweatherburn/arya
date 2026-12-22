<script>
  import { toasts } from '../stores/toast.svelte.js';
  import DownloadPanel from './DownloadPanel.svelte';
</script>

<div class="toast-host">
  {#each toasts.items as t (t.id)}
    <button class="toast {t.kind}" onclick={() => toasts.dismiss(t.id)} aria-label="Dismiss notification">
      {t.message}
    </button>
  {/each}
  <DownloadPanel />
</div>
