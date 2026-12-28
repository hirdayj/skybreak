// Whether something typed on this page would be lost by leaving it. Loaded with content.js, and alone into tabs that were never read.
// `least`: 1 for anything at all, 2 for more than one short line, such as the name in a sign-in form.
globalThis.__skybreakTyped = (least = 1) => {
  let found = 0;
  const rootOf = (el) => {
    if (el.shadowRoot || !el.localName.includes('-')) return el.shadowRoot;
    try { return chrome.dom.openOrClosedShadowRoot(el); } catch (_) { return null; }
  };
  const lost = (el) => {
    if (el.isContentEditable) {
      // An editor that saves by itself keeps its text; one with only a draft in it does not say so.
      return !(el.parentElement && el.parentElement.isContentEditable) && el.closest('form, [role="dialog"], [role="form"]') && el.textContent.trim();
    }
    if (el.localName === 'input' && !['text', 'email', 'url', 'tel', 'number', ''].includes((el.getAttribute('type') || '').toLowerCase())) return false;
    if (el.localName !== 'input' && el.localName !== 'textarea') return false;
    if (el.readOnly || el.disabled || !el.value.trim() || el.value === el.defaultValue) return false;
    // A search that was typed is not work.
    if (/search|query|^q$/i.test(`${el.type} ${el.name} ${el.id} ${el.getAttribute('role') || ''} ${el.getAttribute('aria-label') || ''}`)) return false;
    const box = el.getBoundingClientRect();
    return box.width > 0 && box.height > 0;
  };
  const look = (root, depth) => {
    for (const el of root.querySelectorAll('*')) {
      if (lost(el)) {
        found += el.localName !== 'input' || el.value.trim().length >= 20 ? 2 : 1;
        if (found >= least) return true;
      }
      const inner = depth < 8 ? rootOf(el) : null;
      if (inner && look(inner, depth + 1)) return true;
    }
    return false;
  };
  return look(document, 0);
};
