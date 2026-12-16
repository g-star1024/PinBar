(() => {
  'use strict';
  if (window.__pinbarPasswordDetectionInstalled) return;
  window.__pinbarPasswordDetectionInstalled = true;

  // 不采集完整 DOM，不读取验证码、支付或跨域 iframe。仅在主框架、用户提交后发送
  // 当前表单中的用户名/密码字段值。网页本身也可能调用 bridge，因此 App 必须重新
  // 校验 frameInfo、origin 和用户确认，不能把消息当作授权。
  const recentReports = new Map();
  const passwordSelector = 'input[type="password"]:not([readonly]):not([disabled])';

  function visible(el) {
    if (!el || el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
    const style = window.getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden') return false;
    const rect = el.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0;
  }

  function rootFor(field) {
    if (field.form) return field.form;
    // SPA 常用 div 模拟表单。向上最多 5 层，只在同时包含密码框的最近容器内
    // 查找用户名，避免把页面顶部搜索框误当成账号。
    let node = field.parentElement;
    for (let depth = 0; node && depth < 5; depth += 1, node = node.parentElement) {
      if (node.querySelector?.(passwordSelector)) return node;
    }
    return document;
  }

  function usernameField(root) {
    const candidates = Array.from(root.querySelectorAll(
      'input:not([type="password"]):not([type="hidden"]):not([type="checkbox"]):not([type="radio"]):not([type="submit"]):not([type="button"])'
    )).filter(el => visible(el) && !String(el.autocomplete || '').toLowerCase().includes('one-time-code'));
    if (!candidates.length) return null;
    const preferred = candidates.find(el => /user|email|login|account|name|手机|账号|邮箱/i.test(
      `${el.name || ''} ${el.id || ''} ${el.autocomplete || ''}`
    ));
    return preferred || candidates[0];
  }

  function report(field) {
    if (!field || !visible(field) || !field.value || field.value.length > 4096) return;
    const root = rootFor(field);
    const user = usernameField(root);
    if (user && user.value.length > 1024) return;
    const now = Date.now();
    const key = `${user?.value || ''}\u0000${field.value}`;
    const previous = recentReports.get(key) || 0;
    if (now - previous < 1500) return;
    recentReports.clear();
    recentReports.set(key, now);
    const requestID = crypto.randomUUID();
    window.webkit?.messageHandlers?.pinbarPasswordBridge?.postMessage({
      type: 'password-submit',
      requestID,
      username: user?.value || '',
      password: field.value
    });
  }

  function reportNear(target) {
    const root = target?.closest?.('form, [role="form"], [class*="login"], [class*="auth"]') || target;
    const scope = root?.querySelector?.(passwordSelector) ? root : document;
    const fields = Array.from(scope.querySelectorAll(passwordSelector)).filter(visible);
    if (fields.length) report(fields[fields.length - 1]);
  }

  document.addEventListener('submit', event => {
    if (!(event.target instanceof HTMLFormElement)) return;
    const fields = Array.from(event.target.querySelectorAll(passwordSelector)).filter(visible);
    if (fields.length) report(fields[fields.length - 1]);
  }, true);

  // SPA 经常没有 submit 事件。只在用户点击/按 Enter 后读取相关密码字段，
  // 不在每次 input 时记录，也不扫描或发送完整 DOM。
  document.addEventListener('click', event => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    const button = target.closest('button[type="submit"], input[type="submit"], button:not([type]), [role="button"]');
    if (!button) return;
    setTimeout(() => reportNear(button), 0);
  }, true);

  document.addEventListener('keydown', event => {
    if (event.key !== 'Enter') return;
    const input = event.target;
    if (input instanceof HTMLInputElement) {
      setTimeout(() => report(input.matches(passwordSelector) ? input : null), 0);
    }
  }, true);

  window.__pinbarFillPassword = (username, password, requestID) => {
    const passwords = Array.from(document.querySelectorAll(passwordSelector)).filter(visible);
    const field = passwords.find(el => /current-password|new-password/i.test(el.autocomplete)) || passwords[0];
    if (!field) return 'no-password-field';
    const form = field.form || document;
    const user = usernameField(form);
    if (user && username) {
      user.focus();
      user.value = username;
      user.dispatchEvent(new InputEvent('input', {bubbles: true, inputType: 'insertText', data: username}));
      user.dispatchEvent(new Event('change', {bubbles: true}));
    }
    field.focus();
    field.value = password;
    field.dispatchEvent(new InputEvent('input', {bubbles: true, inputType: 'insertText', data: password}));
    field.dispatchEvent(new Event('change', {bubbles: true}));
    field.dispatchEvent(new Event('blur', {bubbles: true}));
    return 'filled-confirmed-no-submit';
  };
})();
