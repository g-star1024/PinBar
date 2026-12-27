import Foundation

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
    /// 经典反色方案 —— 页面整体反色 + 媒体元素反回来。
    /// SPA（x.com 等）在 document-end 之后才插入视频/图片，一次性扫描会漏掉，
    /// 因此用 MutationObserver 给后续新增媒体节点补还原滤镜。
    static let darkModeFilter = """
    (() => {
      if (window.__pinbarDarkModeInstalled) return;
      window.__pinbarDarkModeInstalled = true;
      const MEDIA = 'img, video, picture, canvas, svg, iframe';
      const RESTORE = 'invert(1) hue-rotate(180deg)';
      const root = document.documentElement;
      root.style.backgroundColor = '#111';
      root.style.filter = RESTORE;
      const restoreNode = node => {
        if (!node || node.nodeType !== 1) return;
        if (node.matches(MEDIA)) node.style.filter = RESTORE;
        if (node.querySelectorAll) {
          node.querySelectorAll(MEDIA).forEach(el => { el.style.filter = RESTORE; });
        }
      };
      // 微任务批处理，避免高频 DOM 变动下反复扫描子树。
      let pending = [];
      let scheduled = false;
      const flush = () => {
        scheduled = false;
        const batch = pending;
        pending = [];
        batch.forEach(restoreNode);
      };
      new MutationObserver(records => {
        records.forEach(record => {
          record.addedNodes.forEach(node => pending.push(node));
        });
        if (!scheduled && pending.length) {
          scheduled = true;
          queueMicrotask(flush);
        }
      }).observe(root, { childList: true, subtree: true });
      document.querySelectorAll(MEDIA).forEach(el => { el.style.filter = RESTORE; });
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

    /// 窄面板 / 移动 UA 下的纯 CSS 适配：禁止横向溢出、媒体不超宽、保留换行。
    /// v0.6.5 对齐 MenubarX：不再改写页面自带的 <meta name="viewport">，
    /// 也不再 hook history / MutationObserver 重放。MenubarX 的设备形态
    /// 完全靠原生 UA + screen/outer 尺寸表达（见 deviceEmulation），
    /// 强制 viewport 反而会让 X 等站点误判布局形态（桌面导航栏错位到底部）。
    static let mobileFit = """
    (() => {
      if (window.__pinbarMobileFit) return; window.__pinbarMobileFit = true;
      // UA 判定放在 update() 内实时读取，而非 document-start 一次性求值：
      // customUserAgent 在 document-start 极早期可能尚未反映到 navigator.userAgent，
      // 一次性缓存会读到原生 macOS UA，使移动档位下适配样式被永久禁用。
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
        const mobileUA = /iPhone|iPad|Android|Mobile/i.test(navigator.userAgent);
        style.disabled = !(mobileUA || narrowQuery.matches);
      };
      narrowQuery.addEventListener('change', update);
      document.addEventListener('DOMContentLoaded', update, { once: true });
      update();
    })();
    """

    /// 设备环境模拟（v0.6.5 对齐 MenubarX userAgentJs，v0.17.16 补齐为全 UA 注入面）。
    /// 所有 UA（含桌面）均在主帧 document-start 注入：改写「设备尺寸与可见性」
    /// 这一层环境特征、暴露 `window.mxua` 并中继画中画状态；移动档额外由原生侧
    /// 挂载 mobileTouch 触摸桥。CSS 响应式断点仍由实际视口决定；
    /// 绝不触碰 navigator.userAgent（UA 由 WKWebView.customUserAgent 原生提供）、
    /// 绝不触碰 navigator.maxTouchPoints（见 mobileTouch 的说明）、不重写 viewport meta。
    /// - Parameters:
    ///   - screenWidth/screenHeight: 所选设备档位的逻辑分辨率；0 表示回退实时视口尺寸
    ///   - userAgent: 原生侧计算出的生效 UA，暴露为 `window.mxua`；空串时页面侧回退 navigator.userAgent
    static func deviceEmulation(screenWidth: Int, screenHeight: Int,
                                userAgent: String = "") -> String {
        """
        (() => {
          if (window.__pinbarDeviceEmulation) return;
          window.__pinbarDeviceEmulation = true;
          const fixedWidth = \(max(screenWidth, 0));
          const fixedHeight = \(max(screenHeight, 0));
          const emulatedWidth = fixedWidth || window.innerWidth;
          const emulatedHeight = fixedHeight || window.innerHeight;
          const define = (obj, key, value) => {
            try {
              Object.defineProperty(obj, key, { get: () => value, configurable: true });
            } catch (_) {}
          };
          // 与 MenubarX userAgentJs 完全相同的改写面
          define(window, 'screenTop', 0);
          define(window.screen, 'width', emulatedWidth);
          define(window.screen, 'height', emulatedHeight);
          define(window, 'outerWidth', emulatedWidth);
          define(window, 'outerHeight', emulatedHeight);
          define(document, 'hidden', false);
          define(document, 'visibilityState', 'visible');
          // MenubarX userAgentJs 首段：var mxua = "<生效 UA>"。原生侧无显式 UA
          // （如站点强制原生 Safari UA）时回退页面实际读到的 navigator.userAgent。
          window.mxua = \(Self.jsStringLiteral(userAgent)) || navigator.userAgent;
          // MenubarX pipState 桥：进入/离开画中画时向原生 post Bool。
          try {
            const pipBridge = window.webkit && window.webkit.messageHandlers
              && window.webkit.messageHandlers.pipState;
            if (pipBridge) {
              addEventListener("enterpictureinpicture", () => {
                try { pipBridge.postMessage(true); } catch (_) {}
              });
              addEventListener("leavepictureinpicture", () => {
                try { pipBridge.postMessage(false); } catch (_) {}
              });
            }
          } catch (_) {}
          // 窗口拖拽只改变可用视口，由站点按自身响应式规则重排；不要随宽度
          // 修改 body zoom。否则放大窗口会同步放大文字与媒体，并使媒体查询
          // 视口与 body 布局宽度不一致（宽屏下右侧栏被挤出可视区域）。
        })();
        """
    }

    /// 把 Swift 字符串编码为可直接嵌入 JS 源码的字符串字面量（含首尾双引号），
    /// 防止 UA 等外部可控内容 breakout 成脚本。JSON 字符串是合法 JS 字面量。
    static func jsStringLiteral(_ value: String) -> String {
        let encoder = JSONEncoder()
        // 保持 UA 中大量存在的 "/" 逐字可读（JSON 默认会转义成 "\/"，虽运行时等价）
        encoder.outputFormatting = [.withoutEscapingSlashes]
        if let data = try? encoder.encode(value),
           let literal = String(data: data, encoding: .utf8) {
            return literal
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    /// 桌面档平台指纹对齐（v0.17.12）。
    /// WKWebView 运行在真实 macOS 上，navigator.platform 恒为 MacIntel；
    /// 用户选择 Chrome·Windows / Chrome·Linux 档时，「Windows UA + MacIntel」
    /// 的矛盾组合会被 Cloudflare Turnstile 等风控判为环境异常，挑战页永久转圈
    /// （移动档 v0.6.5 已通过 deviceEmulation/mobileTouch 修复并验证通过）。
    /// 仅覆写 platform 这一个属性使指纹组合自洽；不触碰 screen/outer，
    /// 避免破坏桌面站点的响应式断点。主帧与子帧都注入：Turnstile 跑在跨源 iframe 中。
    /// - Parameter platform: 与有效 UA 对应的平台标识（Win32 / Linux x86_64）
    static func desktopPlatform(_ platform: String) -> String {
        """
        (() => {
          if (window.__pinbarDesktopPlatform) return;
          window.__pinbarDesktopPlatform = true;
          try {
            Object.defineProperty(Navigator.prototype, 'platform', {
              configurable: true, get: () => '\(platform)'
            });
          } catch (_) {}
        })();
        """
    }

    /// 移动 UA 下的触摸事件桥（v0.6.5 1:1 移植 MenubarX safari-touch-emulator，
    /// 即 hammerjs/touchemulator 衍生实现）。与旧 PinBar 实现的关键差异：
    /// ① 绝不改写 navigator.maxTouchPoints——macOS WebKit 真实值为 0，
    ///    旧实现伪造为 5，与 iPhone UA 叠加后被 Cloudflare 自动挑战判为环境矛盾，
    ///    页面永久停在「正在验证…」；MenubarX 从不触碰该属性。
    /// ② 只用 document.createEvent('Event') + initEvent 造通用事件并挂 touches 等
    ///    普通属性，不使用真实 Touch/TouchEvent 构造器（构造器本身也是真机指纹）。
    /// ③ ontouch* 四件套仅在 undefined 时置 null，挂在 window 与 documentElement。
    /// ④ 监听挂 window 捕获阶段；mousedown 额外派发 tap；shiftKey 模拟双指。
    /// ⑤ 对齐 MenubarX：不含任何运行时验证页守卫，是否注入完全由原生侧按有效
    ///    UA 决定，注入后无条件启动，保持与 MenubarX 触摸模拟器同款行为。
    static let mobileTouch = """
    (() => {
      if (window.__pinbarMobileTouch) return;
      // 是否注入本脚本已由原生侧按用户选择的有效 UA 决定（仅移动 UA 才会挂载，
      // 见 BrowserViewController 配置构建处的 mobileUA 判断）。这里**不能**再用
      // document-start 时刻的 navigator.userAgent 做运行时 UA 判定：WKWebView 的
      // customUserAgent 在用户脚本执行的 document-start 极早期可能尚未反映到
      // navigator.userAgent（此时读到的是原生 macOS UA），会让触摸桥在移动档位下
      // 被误判为桌面而提前退出，导致站点自托管点选验证码无法点选。MenubarX 原版
      // 触摸模拟器同样不含任何 UA 守卫，只靠原生侧控制注入。
      window.__pinbarMobileTouch = true;

      let isMultiTouch = false;
      let multiTouchStartPos = null;
      let eventTarget = null;
      const multiTouchOffset = 75;

      // 普通对象触摸点（非 Touch 构造器实例）
      function TouchPoint(target, identifier, pos, deltaX, deltaY) {
        deltaX = deltaX || 0;
        deltaY = deltaY || 0;
        this.identifier = identifier;
        this.target = target;
        this.clientX = pos.clientX + deltaX;
        this.clientY = pos.clientY + deltaY;
        this.screenX = pos.screenX + deltaX;
        this.screenY = pos.screenY + deltaY;
        this.pageX = pos.pageX + deltaX;
        this.pageY = pos.pageY + deltaY;
      }

      // TouchList 即带 item/identifiedTouch 方法的普通数组
      function makeTouchList() {
        const list = [];
        list.item = function(index) { return this[index] || null; };
        list.identifiedTouch = function(id) { return this[id + 1] || null; };
        return list;
      }

      // 仅在属性缺失时声明触摸事件入口，值为 null（对齐 MenubarX fakeTouchSupport）
      function fakeTouchSupport() {
        const objs = [window, document.documentElement];
        const props = ['ontouchstart', 'ontouchmove', 'ontouchcancel', 'ontouchend'];
        for (let o = 0; o < objs.length; o++) {
          for (let p = 0; p < props.length; p++) {
            try {
              if (objs[o] && objs[o][props[p]] === undefined) {
                objs[o][props[p]] = null;
              }
            } catch (_) {}
          }
        }
      }

      // 真机/已有触摸环境不接管；绝不参考或改写 maxTouchPoints
      function hasTouchSupport() {
        return ('ontouchstart' in window)
          || (window.Modernizr && window.Modernizr.touch);
      }

      if (hasTouchSupport()) return;
      fakeTouchSupport();

      function createTouchList(mouseEv) {
        const list = makeTouchList();
        if (isMultiTouch) {
          const f = multiTouchOffset;
          const deltaX = multiTouchStartPos.pageX - mouseEv.pageX;
          const deltaY = multiTouchStartPos.pageY - mouseEv.pageY;
          list.push(new TouchPoint(eventTarget, 1, multiTouchStartPos,
                                   (deltaX * -1) - f, (deltaY * -1) + f));
          list.push(new TouchPoint(eventTarget, 2, multiTouchStartPos,
                                   deltaX + f, deltaY - f));
        } else {
          list.push(new TouchPoint(eventTarget, 1, mouseEv, 0, 0));
        }
        return list;
      }

      function getActiveTouches(mouseEv, eventName) {
        if (mouseEv.type === 'mouseup') return makeTouchList();
        const list = createTouchList(mouseEv);
        if (isMultiTouch && mouseEv.type !== 'mouseup' && eventName === 'touchend') {
          list.splice(1, 1);
        }
        return list;
      }

      function getChangedTouches(mouseEv, eventName) {
        const list = createTouchList(mouseEv);
        if (isMultiTouch && mouseEv.type !== 'mouseup'
            && (eventName === 'touchstart' || eventName === 'touchend')) {
          list.splice(0, 1);
        }
        return list;
      }

      // 通用 Event + 普通属性，而非 TouchEvent 构造器
      function triggerTouch(eventName, mouseEv) {
        const touchEvent = document.createEvent('Event');
        touchEvent.initEvent(eventName, true, true);
        touchEvent.altKey = mouseEv.altKey;
        touchEvent.ctrlKey = mouseEv.ctrlKey;
        touchEvent.metaKey = mouseEv.metaKey;
        touchEvent.shiftKey = mouseEv.shiftKey;
        touchEvent.touches = getActiveTouches(mouseEv, eventName);
        touchEvent.targetTouches = getActiveTouches(mouseEv, eventName);
        touchEvent.changedTouches = getChangedTouches(mouseEv, eventName);
        eventTarget.dispatchEvent(touchEvent);
      }

      function onMouse(touchType) {
        return function(ev) {
          // MenubarX 中 preventMouseEvents 调用已被注释：原生鼠标事件链保持完整，
          // 触摸只做加法，真实 click/mousedown 不会被吞。
          if (ev.which !== 1) return;
          if (ev.type === 'mousedown' || !eventTarget
              || (eventTarget && !eventTarget.dispatchEvent)) {
            eventTarget = ev.target;
          }
          if (isMultiTouch && !ev.shiftKey) {
            triggerTouch('touchend', ev);
            isMultiTouch = false;
          }
          triggerTouch(touchType, ev);
          if (ev.type === 'mousedown') {
            triggerTouch('tap', ev);
          }
          if (!isMultiTouch && ev.shiftKey) {
            isMultiTouch = true;
            multiTouchStartPos = {
              pageX: ev.pageX, pageY: ev.pageY,
              clientX: ev.clientX, clientY: ev.clientY,
              screenX: ev.screenX, screenY: ev.screenY
            };
            triggerTouch('touchstart', ev);
          }
          if (ev.type === 'mouseup') {
            multiTouchStartPos = null;
            isMultiTouch = false;
            eventTarget = null;
          }
        };
      }

      // 监听挂 window 捕获阶段（与 MenubarX 一致）
      window.addEventListener('mousedown', onMouse('touchstart'), true);
      window.addEventListener('mousemove', onMouse('touchmove'), true);
      window.addEventListener('mouseup', onMouse('touchend'), true);
      // MenubarX 对 enter/leave/out/over 做拦截；这些事件不参与验证码点击判定，
      // 保留原语义以完整复刻其触摸环境，mousedown/mouseup/click 主链不受影响。
      const halt = ev => { ev.preventDefault(); ev.stopPropagation(); };
      window.addEventListener('mouseenter', halt, true);
      window.addEventListener('mouseleave', halt, true);
      window.addEventListener('mouseout', halt, true);
      window.addEventListener('mouseover', halt, true);
    })();
    """
}
