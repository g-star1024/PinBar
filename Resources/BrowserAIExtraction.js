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

  function sensitiveControl(element) {
    const identity = [element.type, element.name, element.id, element.autocomplete,
      element.getAttribute('aria-label')].join(' ');
    return /password|passwd|otp|verification|credit|card|cvv|ssn|tax|identity|secret|token/i.test(identity)
      || ['password', 'hidden'].includes((element.getAttribute('type') || '').toLowerCase());
  }

  // WKWebView may include the focused control's current value in innerText.
  // Temporarily clear sensitive values only for the synchronous read, then restore
  // them without dispatching input/change events or modifying the page model.
  function visibleText(root) {
    const controls = Array.from((root || document).querySelectorAll('input, textarea'))
      .filter(sensitiveControl);
    const saved = controls.map(element => ({
      element,
      value: element.value,
      textContent: element.tagName === 'TEXTAREA' ? element.textContent : null
    }));
    try {
      controls.forEach(element => {
        element.value = '';
        if (element.tagName === 'TEXTAREA') element.textContent = '';
      });
      return clean(root ? root.innerText : document.body.innerText);
    } finally {
      saved.forEach(item => {
        item.element.value = item.value;
        if (item.textContent !== null) item.element.textContent = item.textContent;
      });
    }
  }

  function tableData(table) {
    const headerRow = table.querySelector('thead tr') || table.querySelector('tr');
    const headers = headerRow ? Array.from(headerRow.querySelectorAll('th, td'))
      .map(cell => clean(cell.innerText)) : [];
    const rows = Array.from(table.querySelectorAll('tr'))
      .filter(row => row !== headerRow)
      .slice(0, MAX_ROWS)
      .map(row => Array.from(row.querySelectorAll('th, td')).map(cell => clean(cell.innerText)));
    return { headers, rows };
  }

  function extract() {
    const root = extractionRoot();
    const selected = window.getSelection ? clean(window.getSelection().toString()) : '';
    const text = visibleText(root).slice(0, MAX_TEXT);
    const links = Array.from((root || document).querySelectorAll('a[href]'))
      .filter(visible).slice(0, MAX_LINKS).map(anchor => ({
        text: clean(anchor.innerText || anchor.getAttribute('aria-label')),
        url: anchor.href
      })).filter(link => link.text && /^https?:/i.test(link.url));
    const tables = Array.from(document.querySelectorAll('table')).filter(visible)
      .slice(0, MAX_TABLES).map(tableData)
      .filter(table => table.headers.length > 0 || table.rows.length > 0);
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

  function safeElement(element, index) {
    if (!visible(element) || element.disabled) return null;
    const tag = element.tagName.toLowerCase();
    const type = (element.getAttribute('type') || '').toLowerCase();
    const identity = [type, element.name, element.id, element.autocomplete,
      element.getAttribute('aria-label'), element.innerText].join(' ');
    const sensitive = /password|passwd|otp|verification|credit|card|cvv|ssn|tax|identity|secret|token/i.test(identity)
      || ['password', 'hidden'].includes(type);
    const label = clean(element.getAttribute('aria-label') || element.innerText ||
      element.value || element.placeholder || element.name || element.id).slice(0, 180);
    const highRisk = /pay|purchase|checkout|order|send|submit|delete|remove|transfer|authorize|approve|login|sign\s*in|password|verification|captcha|支付|付款|购买|下单|发送|提交|删除|移除|转账|授权|登录|验证码/i.test(identity + ' ' + label);
    return {
      handle: `e${index}`, tag, kind: type || tag, label,
      sensitive, highRisk, enabled: !element.disabled,
      rect: (() => { const r = element.getBoundingClientRect(); return {x:r.x,y:r.y,width:r.width,height:r.height}; })()
    };
  }

  function snapshotElements() {
    const nodes = Array.from(document.querySelectorAll(
      'a[href], button, input:not([type="hidden"]), textarea, select, [role="button"], [role="link"]'))
      .filter((element, index) => index < 250);
    const elements = nodes.map(safeElement).filter(Boolean);
    const registry = new Map();
    nodes.forEach((node, index) => {
      const item = safeElement(node, index);
      if (item) registry.set(item.handle, node);
    });
    window.__pinbarAIRegistry = registry;
    return {
      url: location.href,
      navigationVersion: window.__pinbarAINavigationVersion || 0,
      elements
    };
  }

  function resolveHandle(handle, expectedURL, navigationVersion) {
    if (expectedURL && location.href !== expectedURL) {
      return { error: 'page_changed', message: 'The page URL changed. Take a new snapshot before acting.' };
    }
    if (navigationVersion !== undefined &&
        (window.__pinbarAINavigationVersion || 0) !== navigationVersion) {
      return { error: 'page_changed', message: 'The page changed. Take a new snapshot before acting.' };
    }
    const node = window.__pinbarAIRegistry && window.__pinbarAIRegistry.get(handle);
    if (!node || !node.isConnected || !visible(node) || node.disabled) {
      return { error: 'stale_element', message: 'Element handle is stale or no longer visible. Take a new snapshot.' };
    }
    return { node };
  }

  function act(request) {
    const resolved = resolveHandle(request.handle, request.expectedURL, request.navigationVersion);
    if (resolved.error) return resolved;
    const node = resolved.node;
    const identity = [node.type, node.name, node.id, node.autocomplete,
      node.getAttribute('aria-label'), node.innerText].join(' ');
    if (/password|otp|verification|credit|card|cvv|ssn|secret|token/i.test(identity)) {
      return { error: 'sensitive_field', message: 'PinBar does not automate secrets or payment fields.' };
    }
    node.scrollIntoView({block: 'center', inline: 'nearest'});
    if (request.action === 'click') {
      if (/captcha|challenge|recaptcha|hcaptcha/i.test(identity + ' ' + location.href)) {
        return { error: 'user_takeover', message: 'Human verification requires user takeover.' };
      }
      node.click();
    } else if (request.action === 'fill') {
      if (node.tagName === 'SELECT') return { error: 'invalid_action', message: 'Use select for SELECT elements.' };
      node.focus();
      node.value = request.value || '';
      node.dispatchEvent(new Event('input', {bubbles: true}));
      node.dispatchEvent(new Event('change', {bubbles: true}));
    } else if (request.action === 'select') {
      if (node.tagName !== 'SELECT') return { error: 'invalid_action', message: 'Select requires a SELECT element.' };
      const option = Array.from(node.options).find(o => o.value === request.value || o.text === request.value);
      if (!option) return { error: 'option_not_found', message: 'The requested option does not exist.' };
      node.value = option.value;
      node.dispatchEvent(new Event('input', {bubbles: true}));
      node.dispatchEvent(new Event('change', {bubbles: true}));
    } else {
      return { error: 'invalid_action', message: 'Unsupported element action.' };
    }
    return { ok: true, action: request.action, url: location.href };
  }

  window.__pinbarAIExtract = extract;
  window.__pinbarAISnapshot = snapshotElements;
  window.__pinbarAIAct = act;
  window.__pinbarAIScroll = (direction, amount) => {
    const delta = Math.max(100, Math.min(3000, Number(amount) || 700));
    window.scrollBy({top: direction === 'up' ? -delta : delta, behavior: 'instant'});
    return {ok: true, url: location.href};
  };

  // No arbitrary JavaScript evaluation endpoint is exposed to the model.
})();
