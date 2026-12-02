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

    // MARK: - 移动端显示优化（v0.3.0）

    /// 窄面板 / 移动 UA 下注入：修正 viewport + 禁横向溢出 + 媒体自适应，
    /// 让大量「桌面壳 + 移动内容」站点在 400–500pt 宽度内无需横向滚动。
    static let mobileFit = """
    (() => {
      if (window.__pinbarMobileFit) return; window.__pinbarMobileFit = true;
      // ① viewport 修正：缺 width 或过宽时统一为 device-width
      let vp = document.querySelector('meta[name="viewport"]');
      if (!vp) {
        vp = document.createElement('meta');
        vp.name = 'viewport';
        document.head.appendChild(vp);
      }
      vp.content = 'width=device-width, initial-scale=1, maximum-scale=5';
      // ② 消除横向溢出
      const style = document.createElement('style');
      style.textContent = `
        html, body { overflow-x: hidden !important; max-width: 100vw !important; }
        img, video, canvas, svg, iframe, embed, table { max-width: 100% !important; }
        pre, code { white-space: pre-wrap !important; word-break: break-word !important; }
        [style*="width"] { max-width: 100% !important; }
        body { -webkit-text-size-adjust: 100% !important; }
      `;
      document.addEventListener('DOMContentLoaded', () => document.head.appendChild(style));
      if (document.readyState !== 'loading') document.head.appendChild(style);
    })();
    """
}
