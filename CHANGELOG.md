# Changelog

## v0.3.4 — 2026-12-06

### 修复 / Fixed
- 首页导航网格随面板宽度自动调整列数并铺满可用区域；拖拽缩放时保持内容位置，窄窗口自动切换为较少列数。
- The home navigation grid now reflows to fill the available width; resizing preserves content position and narrow windows automatically use fewer columns.

---

## v0.3.3 — 2026-12-06

### 新增 / Added
- 新标签页在独立菜单栏面板打开，可通过 ⇧⌘W 关闭；临时会话不会写入书签或固定站点。
- New tabs open in a separate menu-bar panel and can be closed with ⇧⌘W. Temporary sessions are not saved as bookmarks or pinned sites.

### 修复 / Fixed
- 缩放手柄与右下角热区移至面板真实右下角，并避免遮挡工具栏菜单按钮。
- The resize grip and corner hit area now follow the panel's actual bottom-right edge without blocking the toolbar menu button.
- 主菜单栏图标更新为与当前 App Icon 一致的定位针造型。
- Updated the main menu-bar icon to the location-pin design used by the current App Icon.
- 每次重新打开首页导航时自动回到顶部，不再保留上次滚动位置。
- Home navigation now returns to the top whenever reopened instead of preserving the previous scroll position.

---

## v0.2.0 — 2026-12-02

### 新增
- **用户脚本系统 v2**
  - 支持 greasyfork.org / openuserjs.org / userscript.zone 链接直接安装（自动解析为安装地址）
  - userscript 元数据解析：`@name` / `@match` / `@include` / `@run-at`
  - 应用内脚本编辑器：JS/CSS 双栏、启用开关、注入时机、站点通配匹配
  - 全部更新（按来源 URL 检查新版本）
  - 脚本错误经 `window.webkit.messageHandlers.pinbar` 桥接回 App，面板内 toast 提示
- **设备模拟矩阵**（对标 MenubarX）：桌面 5 档（macOS/Windows/Linux/Edge）+ 手机 3 档（iPhone 14 Pro Max/SE/Android）+ 平板 2 档（iPad mini/Kindle），选中即同时套用 UA 与窗口尺寸
- **弹出面板边缘拖拽改尺寸**：右/下边缘与右下角热区，缩放光标提示；上限提升至 1200×1200 并按屏幕自适应
- **按站点独立设置**：本站 UA / 本站广告拦截（跟随全局·拦截·放行），导航时自动应用
- **广告拦截升级**：已编译规则缓存优先（启动零网络）、7 天自动更新、失败回退旧规则、站点白名单（`*.example.com` 通配）
- **下载管理**：浏览器内下载转存「下载」文件夹，重名自动递增，完成/失败 toast
- **标签页拖拽排序**
- **配置导入/导出**：本站设置 + 用户脚本 + 广告白名单 打包为单个 JSON
- **FaviconCache**：真实 favicon（内存 NSCache + 磁盘缓存，Intel 档内存减半），字母徽章兜底
- **App 图标**：全新玻璃图钉 logo，macOS 全尺寸 iconset（16–1024px）

### 修复
- **设置中心打开即崩溃**（NSGenericException：分组卡片分隔线在加入层级前激活约束，无共同祖先）
- 设置控件被通用/功能两个分栏重复接线导致菜单项重复

---

## v0.1.0 — 首个内部版本

- 菜单栏常驻浏览器（NSStatusItem + NSPopover + WKWebView），⌃X 全局显隐
- 多站点多图标、悬停展开、Notch 避让、Detach 独立窗口（位置记忆）
- 多标签、起始页网格、底部工具栏、快捷搜索
- AdBlock（EasyList/EasyListChina）、脚本注入（文件夹式）、PiP、静音、位置模拟、网页深色
- 右键菜单 16 项、窗口尺寸拖拽、透明度、缩放、权限管理、开机自启、pinbar:// URL Scheme
- 中英双语、Universal Binary（arm64 + Intel）
