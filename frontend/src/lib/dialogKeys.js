// dialogKeys.js — shared keyboard rule for dialogs: Enter presses the
// dialog's default button, Escape its secondary (Cancel / Back / Close).
//
// Enter is left to the browser when focus is on something that already
// gives Enter its own meaning: a button or link (Enter presses that one,
// e.g. Cancel after tabbing to it), a select, a textarea or an editable
// region. IME composition and auto-repeat are ignored, so holding Enter
// does not fire the action twice.
export function isDefaultEnter(e) {
  if (e.key !== 'Enter' || e.isComposing || e.repeat) return false;
  if (e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return false;
  const t = e.target;
  if (t instanceof Element && t.closest('button, a[href], select, textarea, [contenteditable="true"]')) {
    return false;
  }
  return true;
}
