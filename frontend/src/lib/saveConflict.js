// saveConflict.js — shared Overwrite / Keep both / Cancel handling for
// TMDB and Mediux saves.
//
// The server replies 409 { conflict, existing, folder } when the target
// asset name already exists and "Always overwrite existing images when
// saving" is off. Nothing has been saved at that point; we ask the user and
// resend with onConflict set.
//
// `memo` lets a bulk save (a whole Mediux set) ask once: the first answer is
// stored in memo.choice and reused for the rest of the run.

import { dialog } from './stores/dialog.svelte.js';

/**
 * @param {(payload: object) => Promise<any>} send  api call, e.g. api.download
 * @param {object} payload
 * @param {{ memo?: { choice?: string } }} [opts]
 * @returns {Promise<any|null>} the save response, or null if cancelled
 */
export async function saveWithConflictPrompt(send, payload, { memo = null } = {}) {
  // Once a set save has an answer, send it up front: no 409 round trip.
  if (memo?.choice === 'cancel') return null;
  if (memo?.choice) return await send({ ...payload, onConflict: memo.choice });

  try {
    return await send(payload);
  } catch (e) {
    if (e.status !== 409 || !e.body?.conflict) throw e;

    let choice = memo?.choice;
    if (!choice) {
      const names = e.body.existing.join(', ');
      const bulkNote = memo ? '\nYour choice applies to the rest of this set; Cancel stops the set save.' : '';
      choice = await dialog.choose({
        title: 'Image already saved',
        message: `${names} already exists for this title.`,
        detail:
          `Folder: ${e.body.folder}\n` +
          'Overwrite replaces it. Keep both saves this one with a number (e.g. poster_1); ' +
          'Kometa only reads the un-numbered name.' +
          bulkNote +
          '\nTo always overwrite without asking, turn it on in Settings.',
        options: [
          { id: 'overwrite', label: 'Overwrite', primary: true },
          { id: 'duplicate', label: 'Keep both' }
        ]
      });
      if (!choice) {
        if (memo) memo.choice = 'cancel';
        return null;
      }
      if (memo) memo.choice = choice;
    }
    return await send({ ...payload, onConflict: choice });
  }
}
