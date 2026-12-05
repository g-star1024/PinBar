/// 注入用 JS 片段集（PinBar 自有实现，不含 MenubarX 代码）
enum TweakJS {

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

    /// 地理位置模拟（对标 MenubarX location-override，固定坐标上海）
    static let locationOverride = """
    (() => {
      const pos = {
        coords: { latitude: 31.2304, longitude: 121.4737, accuracy: 30,
                  altitude: null, altitudeAccuracy: null, heading: null, speed: null },
        timestamp: Date.now()
      };
      navigator.geolocation.getCurrentPosition = (success, error, options) => {
        setTimeout(() => success(pos), 0);
      };
      navigator.geolocation.watchPosition = (success, error, options) => {
        setTimeout(() => success(pos), 0);
        return 1;
      };
      navigator.geolocation.clearWatch = () => {};
    })();
    """

    /// 网页深色模式（对标 MenubarX v1.6.1 Dark mode for web pages）：
    /// 经典反色方案 —— 页面整体反色 + 媒体元素反回来
    static let darkModeFilter = """
    (() => {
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
      update();
    })();
    """
}
