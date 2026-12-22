// dialog.svelte.js — a promise-based choice dialog, for questions with more
// than OK/Cancel (window.confirm only offers two buttons).
//
//   const choice = await dialog.choose({
//     title: 'File exists',
//     message: 'poster.jpg is already saved.',
//     options: [
//       { id: 'overwrite', label: 'Overwrite', primary: true },
//       { id: 'duplicate', label: 'Keep both' }
//     ]
//   });
//   // choice is the option id, or null when cancelled (Cancel, Escape, backdrop)

class DialogStore {
  current = $state(null); // { title, message, detail, options, resolve }

  get open() { return this.current !== null; }

  choose({ title, message, detail = null, options }) {
    // Only one dialog at a time; a new one cancels the old.
    this.current?.resolve(null);
    return new Promise((resolve) => {
      this.current = { title, message, detail, options, resolve };
    });
  }

  answer(id) {
    const c = this.current;
    this.current = null;
    c?.resolve(id);
  }
}

export const dialog = new DialogStore();
