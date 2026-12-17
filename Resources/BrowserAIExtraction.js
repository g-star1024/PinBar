(() => {
  'use strict';
  if (window.__pinbarAIExtractionInstalled) return;
  window.__pinbarAIExtractionInstalled = true;

  const MAX_TEXT = 60000;
  const MAX_LINKS = 100;
  const MAX_TABLES = 10;
  const MAX_ROWS = 250;

  function clean(value) {
    return String(value || '').replace(/\u0000/g, '').replace(/[ \t\f\v]+/g, ' ')
      .replace(/\n{3,}/g, '\n\n').trim();
  }

  function visible(element) {
    if (!element || element.closest('[hidden], [aria-hidden="true"]')) return false;
    const style = window.getComputedStyle(element);
    return style.display !== 'none' && style.visibility !== 'hidden' && style.opacity !== '0';
  }

  function extractionRoot() {
    const candidates = Array.from(document.querySelectorAll('main, article, [role="main"]'))
      .filter(visible).map(element => ({ element, length: clean(element.innerText).length }))
      .sort((a, b) => b.length - a.length);
    if (candidates.length && candidates[0].length > 300) return candidates[0].element;
    return document.body;
  }

  function tableData(table) {
    const rows = Array.from(table.querySelectorAll('tr')).slice(0, MAX_ROWS).map(row =>
      Array.from(row.querySelectorAll('th, td')).map(cell => clean(cell.innerText)));
    const headerRow = table.querySelector('thead tr') || table.querySelector('tr');
    const headers = headerRow ? Array.from(headerRow.querySelectorAll('th, td'))
      .map(cell => clean(cell.innerText)) : [];
    return { headers, rows };
  }

  function extract() {
    const root = extractionRoot();
    const selected = window.getSelection ? clean(window.getSelection().toString()) : '';
    const text = clean(root ? root.innerText : document.body.innerText).slice(0, MAX_TEXT);
    const links = Array.from((root || document).querySelectorAll('a[href]'))
      .filter(visible).slice(0, MAX_LINKS).map(anchor => ({
        text: clean(anchor.innerText || anchor.getAttribute('aria-label')),
        url: anchor.href
      })).filter(link => link.text && /^https?:/i.test(link.url));
    const tables = Array.from(document.querySelectorAll('table')).filter(visible)
      .slice(0, MAX_TABLES).map(tableData).filter(table => table.rows.length);
    const active = document.activeElement;
    const fields = active && /^(INPUT|TEXTAREA|SELECT)$/.test(active.tagName) ? [{
      label: active.getAttribute('aria-label') || active.name || active.id || '',
      kind: active.type || active.tagName.toLowerCase(),
      sensitive: /password|credit|card|cvv|ssn|otp|token|secret/i.test(
        [active.type, active.name, active.id, active.autocomplete].join(' ')),
      value: /password|credit|card|cvv|ssn|otp|token|secret/i.test(
        [active.type, active.name, active.id, active.autocomplete].join(' ')) ? '' : active.value
    }] : [];
    return {
      title: document.title,
      url: location.href,
      selection: selected.slice(0, 12000),
      text,
      links,
      tables,
      fields,
      readyState: document.readyState,
      capturedAt: Date.now()
    };
  }

  window.__pinbarAIExtract = extract;

  // Action primitives are added in the controlled-action phase. Keeping extraction
  // in a namespaced function avoids persistent message handlers and page callbacks.
})();
