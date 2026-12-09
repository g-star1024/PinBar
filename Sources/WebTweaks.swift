/// 注入用 JS 片段集（PinBar 自有实现，不含 MenubarX 代码）
enum TweakJS {

    /// 标签切换时补充 WKWebView interactionState 未可靠保留的表单与滚动位置。
    /// 快照只通过 PinBar 消息桥保存在当前进程内，不写入会话文件或日志。
    static let interactionState = """
    (() => {
      if (window.__pinbarInteractionInstalled) return;
      window.__pinbarInteractionInstalled = true;
      const handler = window.webkit && window.webkit.messageHandlers
        && window.webkit.messageHandlers.pinbar;
      if (!handler) return;
      const token = (window.crypto && crypto.randomUUID)
        ? crypto.randomUUID()
        : String(Date.now()) + '-' + String(Math.random()).slice(2);
      window.__pinbarInteractionToken = token;

      const capturable = el => {
        if (el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') return true;
        if (el.tagName !== 'INPUT') return false;
        const type = (el.type || 'text').toLowerCase();
        return ['button', 'submit', 'reset', 'image', 'file'].indexOf(type) < 0;
      };
      const controls = () => Array.from(
        document.querySelectorAll('input, textarea, select')).filter(capturable);
      const signature = el => [
        el.tagName.toLowerCase(), (el.type || '').toLowerCase(), el.id || '', el.name || ''
      ].join('|');

      const snapshot = (event, trusted) => {
        const fields = controls().map((el, index) => {
          const field = { i: index, sig: signature(el) };
          const type = (el.type || '').toLowerCase();
          if (el.tagName === 'SELECT') {
            field.value = el.value;
            field.multiple = !!el.multiple;
            if (el.multiple) {
              field.values = Array.from(el.selectedOptions).map(option => option.value);
            }
          } else if (type === 'checkbox' || type === 'radio') {
            field.checked = !!el.checked;
            field.value = el.value;
          } else {
            field.value = el.value;
          }
          return field;
        });
        return {
          type: 'interaction-state', event: event, token: token,
          href: location.href, scrollX: window.scrollX || 0, scrollY: window.scrollY || 0,
          trusted: trusted === true, fields: fields
        };
      };
      const post = (event, trusted) => {
        try { handler.postMessage(snapshot(event, trusted)); } catch (_) {}
      };

      let scrollTimer = 0;
      document.addEventListener('input', event => post('input', event.isTrusted), true);
      document.addEventListener('change', event => post('change', event.isTrusted), true);
      window.addEventListener('scroll', () => {
        if (scrollTimer) return;
        scrollTimer = setTimeout(() => {
          scrollTimer = 0;
          post('scroll', true);
        }, 120);
      }, true);
      window.addEventListener('pagehide', () => post('pagehide', true), true);
      document.addEventListener('DOMContentLoaded', () => post('dom-ready', false), true);
      window.addEventListener('load', () => post('load', false), true);

      window.__pinbarCaptureInteractionState = () => snapshot('capture', false);
      window.__pinbarRestoreInteractionState = state => {
        try {
          const withoutFragment = value => String(value || '').split('#')[0];
          if (!state || withoutFragment(state.href) !== withoutFragment(location.href)) {
            return 'href-mismatch';
          }
          if (document.readyState === 'loading') return 'dom-loading';
          const current = controls();
          const changed = [];
          const radios = [];
          (state.fields || []).forEach(saved => {
            const el = current[saved.i];
            if (!el || signature(el) !== saved.sig) return;
            const type = (el.type || '').toLowerCase();
            if (el.tagName === 'SELECT') {
              if (el.multiple && Array.isArray(saved.values)) {
                const selected = new Set(saved.values.map(String));
                Array.from(el.options).forEach(option => {
                  option.selected = selected.has(option.value);
                });
                changed.push(el);
              } else if (typeof saved.value === 'string' && el.value !== saved.value) {
                el.value = saved.value;
                changed.push(el);
              }
            } else if (type === 'radio') {
              radios.push([el, !!saved.checked]);
            } else if (type === 'checkbox') {
              if (el.checked !== !!saved.checked) {
                el.checked = !!saved.checked;
                changed.push(el);
              }
            } else if (typeof saved.value === 'string' && el.value !== saved.value) {
              el.value = saved.value;
              changed.push(el);
            }
          });
          radios.forEach(pair => {
            if (!pair[1] && pair[0].checked) {
              pair[0].checked = false;
              changed.push(pair[0]);
            }
          });
          radios.forEach(pair => {
            if (pair[1] && !pair[0].checked) {
              pair[0].checked = true;
              changed.push(pair[0]);
            }
          });
          changed.forEach(el => {
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          });
          if (typeof state.scrollY === 'number') {
            window.scrollTo(state.scrollX || 0, state.scrollY);
          }
          return 'restored:' + changed.length;
        } catch (error) {
          return 'restore-error';
        }
      };
      post('document', false);
    })();
    """

    /// X 登录页 React onInput 会在拼音组词期间压缩空格并回写 value，
    /// 打断 WebKit 的 marked text。仅拦截该账号框组词中的 input，并在提交后补一次 input。
    static let xUsernameCompositionGuard = """
    (() => {
      if (window.__pinbarXUsernameCompositionGuardInstalled) return;
      window.__pinbarXUsernameCompositionGuardInstalled = true;
      if (location.hostname !== 'x.com' && !location.hostname.endsWith('.x.com')) return;
      const matches = target => target && target.matches && target.matches(
        'input[name="username_or_email"], input[autocomplete~="username"]');
      document.addEventListener('input', event => {
        if (event.isComposing && matches(event.target)) event.stopPropagation();
      }, true);
      document.addEventListener('compositionend', event => {
        if (!matches(event.target)) return;
        const target = event.target;
        setTimeout(() => {
          target.dispatchEvent(new InputEvent('input', {
            bubbles: true, composed: true, inputType: 'insertCompositionText',
            data: target.value, isComposing: false
          }));
        }, 30);
      }, true);
    })();
    """

    /// 视频画中画切换（对标 MenubarX PiP 按钮）
    static let pip = """
    (() => {
      const v = document.getElementsByTagName('video')[0];
      if (!v) return;
      if (v.webkitSetPresentationMode) {
        v.webkitSetPresentationMode(
          v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
      } else if (v.requestPictureInPicture) {
        v.requestPictureInPicture();
      }
    })();
    """

    /// 全页面媒体静音 / 取消静音
    static let muteAll = """
    (() => {
      const list = document.querySelectorAll('video, audio');
      let nowMuted = false;
      list.forEach(m => { m.muted = !m.muted; nowMuted = m.muted; });
      return nowMuted;
    })();
    """

    /// 站点授权后的固定坐标模拟；不提供真实定位或完整系统地理定位授权。
    static let locationOverride = """
    (() => {
      if (!navigator.geolocation) return;
      // 机器人验证页不伪造地理位置：固定坐标与 IP 地理信息矛盾会被风控判负。
      if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) return;
      let nextWatchID = 0;
      const activeWatches = new Set();
      const position = () => ({
        coords: { latitude: 31.2304, longitude: 121.4737, accuracy: 30,
                  altitude: null, altitudeAccuracy: null, heading: null, speed: null },
        timestamp: Date.now()
      });
      const denied = error => {
        if (typeof error !== 'function') return;
        setTimeout(() => error({
          code: 1, message: 'User denied Geolocation',
          PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3
        }), 0);
      };
      const locate = (success, error, isActive) => {
        const deliver = allowed => {
          if (!allowed) { denied(error); return; }
          setTimeout(() => {
            if (isActive && !isActive()) return;
            if (typeof success === 'function') success(position());
          }, 0);
        };
        if (typeof window.__pinbarWebsitePermissionRequest === 'function') {
          window.__pinbarWebsitePermissionRequest('location', decision => {
            deliver(decision === 'granted');
          });
        } else {
          deliver(true);
        }
      };
      navigator.geolocation.getCurrentPosition = (success, error) => {
        locate(success, error, null);
      };
      navigator.geolocation.watchPosition = (success, error) => {
        const id = ++nextWatchID;
        activeWatches.add(id);
        locate(success, error, () => activeWatches.has(id));
        return id;
      };
      navigator.geolocation.clearWatch = id => { activeWatches.delete(id); };
    })();
    """

    /// 网页深色模式（对标 MenubarX v1.6.1 Dark mode for web pages）：
    /// 经典反色方案 —— 页面整体反色 + 媒体元素反回来
    static let darkModeFilter = """
    (() => {
      // 机器人验证页不做反色：给 canvas/iframe 加滤镜会破坏挑战渲染与特征采集。
      if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) return;
      const root = document.documentElement;
      root.style.backgroundColor = '#111';
      root.style.filter = 'invert(1) hue-rotate(180deg)';
      document.querySelectorAll('img, video, picture, canvas, svg, iframe')
        .forEach(el => { el.style.filter = 'invert(1) hue-rotate(180deg)'; });
    })();
    """

    /// YouTube Shorts 窄窗口适配：画面铺满，操作栏覆盖在视频右侧，避免独立黑条。
    static let youtubeShortsFit = """
    (() => {
      if (location.hostname !== 'm.youtube.com' || window.__pinbarShortsFit) return;
      window.__pinbarShortsFit = true;
      const style = document.createElement('style');
      style.id = 'pinbar-shorts-fit';
      style.textContent = `
        ytd-shorts #shorts-container,
        ytd-shorts #shorts-inner-container,
        ytd-shorts ytd-reel-video-renderer,
        ytd-shorts #player-container,
        ytd-shorts .html5-video-player,
        ytd-shorts .html5-video-container,
        #shorts-moveable-container,
        #shorts-video,
        #shorts-video .video-wrapper,
        #shorts-video .layer.video-playback,
        #shorts-video .html5-video-player,
        #shorts-video .html5-video-container {
          width: 100% !important;
          max-width: 100% !important;
          height: 100% !important;
        }
        #shorts-moveable-container {
          position: relative !important;
        }
        #shorts-video {
          position: absolute !important;
          inset: 0 !important;
          display: block !important;
        }
        #shorts-video .video-wrapper,
        #shorts-video .layer.video-playback {
          position: absolute !important;
          inset: 0 !important;
          display: block !important;
        }
        ytd-shorts .html5-video-container video,
        #shorts-video video {
          width: 100% !important;
          height: 100% !important;
          object-fit: cover !important;
        }
        ytd-shorts #actions {
          position: absolute !important;
          right: 6px !important;
          top: 50% !important;
          transform: translateY(-50%) !important;
          z-index: 30 !important;
        }
      `;
      const update = () => { style.disabled = !location.pathname.startsWith('/shorts/'); };
      (document.head || document.documentElement).appendChild(style);
      document.addEventListener('yt-navigate-finish', update);
      update();
    })();
    """

    // MARK: - 移动端显示优化（v0.3.0）

    /// 窄面板 / 移动 UA 下注入：首屏前修正 viewport，避免宽泛选择器造成滚动时样式重算。
    static let mobileFit = """
    (() => {
      if (window.__pinbarMobileFit) return; window.__pinbarMobileFit = true;
      const mobileUA = /iPhone|iPad|Android|Mobile/i.test(navigator.userAgent);
      const narrowQuery = matchMedia('(max-width: 639px)');
      const style = document.createElement('style');
      style.textContent = `
        html, body { overflow-x: clip !important; max-width: 100vw !important; }
        img, video, canvas, svg, iframe, embed, table { max-width: 100% !important; }
        pre, code { white-space: pre-wrap !important; word-break: break-word !important; }
        body { -webkit-text-size-adjust: 100% !important; }
      `;
      (document.head || document.documentElement).appendChild(style);
      const update = () => {
        const active = mobileUA || narrowQuery.matches;
        style.disabled = !active;
        if (!active) return;
        let viewports = document.querySelectorAll('meta[name="viewport"]');
        if (!viewports.length) {
          const vp = document.createElement('meta');
          vp.name = 'viewport';
          (document.head || document.documentElement).appendChild(vp);
          viewports = document.querySelectorAll('meta[name="viewport"]');
        }
        viewports.forEach(vp => {
          vp.content = 'width=device-width, initial-scale=1, maximum-scale=5';
        });
      };
      narrowQuery.addEventListener('change', update);
      document.addEventListener('DOMContentLoaded', update, { once: true });
      // v0.6.2：SPA（如 x.com）客户端路由会重建 <head>，把修正后的 viewport 丢掉，
      // 导致移动 UA 下仍渲染桌面布局。hook history 变化并监听 head 变动后重放。
      // rAF 合帧去抖：MutationObserver 在高频 DOM 变动下每帧最多重放一次。
      let frameQueued = false;
      const fireUpdate = () => {
        if (frameQueued) return;
        frameQueued = true;
        requestAnimationFrame(() => { frameQueued = false; update(); });
      };
      const wrapHistory = (name) => {
        const original = history[name];
        if (typeof original !== 'function') return;
        history[name] = function() {
          const result = original.apply(this, arguments);
          fireUpdate();
          return result;
        };
      };
      wrapHistory('pushState');
      wrapHistory('replaceState');
      window.addEventListener('popstate', fireUpdate);
      window.addEventListener('hashchange', fireUpdate);
      new MutationObserver(fireUpdate)
        .observe(document.documentElement, { childList: true, subtree: true });
      update();
    })();
    """

    /// 移动 UA 下的基础触摸事件桥：把鼠标按下/拖动/抬起「追加」转成 touchstart/move/end。
    /// 注意：JS 合成事件不能驱动系统级惯性滚动或多点触控，这里只覆盖常见单击/滑动监听。
    /// 关键原则（对齐 MenubarX safari-touch-emulator）——触摸只做加法：
    /// 绝不 preventDefault / stopPropagation 原生 mouse 与 click 事件，也不吞掉真实 click。
    /// 点选验证码既可能监听 touch 也可能监听 mouse/click，阻断原生事件链会让其收不到点击。
    static let mobileTouch = """
    (() => {
      if (window.__pinbarMobileTouch) return;
      if (!/iPhone|iPad|Android|Mobile/i.test(navigator.userAgent)) return;
      // 机器人验证页不伪造触摸能力：maxTouchPoints/ontouchstart 与合成 touch 事件
      // 会和真实 macOS 环境特征冲突，干扰 Cloudflare/Turnstile 等验证。
      if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) return;
      window.__pinbarMobileTouch = true;
      try {
        Object.defineProperty(Navigator.prototype, 'maxTouchPoints', {
          configurable: true, get: () => 5
        });
      } catch (_) {}
      try {
        if (!('ontouchstart' in window)) {
          Object.defineProperty(window, 'ontouchstart', {
            configurable: true, writable: true, value: null
          });
        }
      } catch (_) {}

      // 站点自托管验证码可能在 document-start 之后才渲染，检测器靠 DOM 启发式识别。
      // 一旦确认处于验证上下文：停止派发合成 touch，并删除伪造的触摸能力标识，
      // 让页面回到真实的 macOS 鼠标事件链（isTrusted 的 mousedown/click），
      // 与其他桌面浏览器行为一致，避免不可信触摸信号被风控判负。
      let disabled = false;
      const shouldHalt = () => {
        if (disabled) return true;
        if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) {
          disabled = true;
          try { delete Navigator.prototype.maxTouchPoints; } catch (_) {}
          try { delete window.ontouchstart; } catch (_) {}
          active = null;
          return true;
        }
        return false;
      };

      let active = null;

      const makeTouch = (target, event) => {
        const init = {
          identifier: 1, target: target,
          clientX: event.clientX, clientY: event.clientY,
          screenX: event.screenX, screenY: event.screenY,
          pageX: event.clientX + window.scrollX,
          pageY: event.clientY + window.scrollY,
          radiusX: 1, radiusY: 1, force: 1
        };
        if (window.Touch) {
          try { return new Touch(init); } catch (_) {}
        }
        return init;
      };

      const dispatchTouch = (type, target, touch, touching) => {
        const list = touching ? [touch] : [];
        let event;
        try {
          event = new TouchEvent(type, {
            bubbles: true, cancelable: true, composed: true,
            touches: list, targetTouches: list, changedTouches: [touch]
          });
        } catch (_) {
          event = new Event(type, { bubbles: true, cancelable: true });
        }
        if (!('touches' in event)) {
          try {
            Object.defineProperties(event, {
              touches: { value: list },
              targetTouches: { value: list },
              changedTouches: { value: [touch] }
            });
          } catch (_) {}
        }
        target.dispatchEvent(event);
        return event;
      };

      // 仅合成并派发触摸事件，不读取 defaultPrevented、不阻断对应的鼠标事件。
      document.addEventListener('mousedown', event => {
        if (event.button !== 0 || active || shouldHalt()) return;
        active = { target: event.target };
        dispatchTouch('touchstart', event.target,
                      makeTouch(event.target, event), true);
      }, true);

      document.addEventListener('mousemove', event => {
        if (!active || shouldHalt()) return;
        dispatchTouch('touchmove', active.target,
                      makeTouch(active.target, event), true);
      }, true);

      const finish = (event, cancelled) => {
        if (!active || shouldHalt()) return;
        dispatchTouch(cancelled ? 'touchcancel' : 'touchend',
                      active.target, makeTouch(active.target, event), false);
        active = null;
      };
      document.addEventListener('mouseup', event => finish(event, false), true);
      window.addEventListener('blur', event => finish(event, true), true);
    })();
    """
}
