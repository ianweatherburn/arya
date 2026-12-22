// toast.svelte.js — a tiny toast notification store.
// Success and failure feedback.

class ToastStore {
  items = $state([]);
  #seq = 0;

  push(message, kind = 'info', ttl = 4000) {
    const id = ++this.#seq;
    this.items = [...this.items, { id, message, kind }];
    if (ttl > 0) {
      setTimeout(() => this.dismiss(id), ttl);
    }
    return id;
  }

  success(message) { return this.push(message, 'success'); }
  error(message) { return this.push(message, 'error', 6000); }
  info(message) { return this.push(message, 'info'); }

  dismiss(id) {
    this.items = this.items.filter((t) => t.id !== id);
  }
}

export const toasts = new ToastStore();
