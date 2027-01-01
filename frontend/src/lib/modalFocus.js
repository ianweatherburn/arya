// modalFocus.js — keyboard focus for dialogs: <div role="dialog" use:modalFocus>
//
//   - opening moves focus into the dialog: to the element marked
//     data-autofocus, else to the dialog itself. Not to its first button,
//     because Enter must stay the dialog's default action (see dialogKeys.js);
//   - Tab and Shift+Tab go round inside the dialog on top, and never reach
//     the page underneath;
//   - closing gives focus back to the button that opened it.

const open = []; // dialogs on screen, the top one last

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), '
  + 'textarea:not([disabled]), summary, [tabindex]:not([tabindex="-1"])';

// Only what Tab can reach now: not hidden, and not an unselected radio of a
// Segment (tabindex -1).
function tabStops(node) {
  return [...node.querySelectorAll(FOCUSABLE)].filter((el) => el.tabIndex >= 0
    && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden');
}

function onKeydown(e) {
  const node = open.at(-1);
  if (e.key !== 'Tab' || !node || e.altKey || e.ctrlKey || e.metaKey) return;
  const stops = tabStops(node);
  if (!stops.length) { e.preventDefault(); node.focus({ preventScroll: true }); return; }
  const at = document.activeElement;
  const inside = node.contains(at) && at !== node;
  const edge = e.shiftKey ? stops[0] : stops.at(-1);
  if (inside && at !== edge) return; // the browser's own Tab stays inside
  e.preventDefault();
  (e.shiftKey ? stops.at(-1) : stops[0]).focus();
}

const isTextField = (el) => el.matches('input, textarea, [contenteditable="true"]');

export function modalFocus(node) {
  const opener = document.activeElement;
  if (!node.hasAttribute('tabindex')) node.tabIndex = -1;
  if (!open.length) window.addEventListener('keydown', onKeydown, true);
  open.push(node);
  (node.querySelector('[data-autofocus]') ?? node).focus({ preventScroll: true });

  return {
    destroy() {
      open.splice(open.indexOf(node), 1);
      if (!open.length) window.removeEventListener('keydown', onKeydown, true);
      // After the key that closed the dialog has been dealt with: given the
      // focus at once, the opener would be pressed by that same Enter. Text
      // fields are left alone, as they would bring up a phone's keyboard.
      setTimeout(() => {
        const at = document.activeElement;
        if (at && at !== document.body) return; // something else has it by now
        if (!(opener instanceof HTMLElement) || !opener.isConnected || isTextField(opener)) return;
        if (open.length && !open.at(-1).contains(opener)) return;
        opener.focus({ preventScroll: true });
      });
    }
  };
}
