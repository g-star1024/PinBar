# Changelog

## v0.6.1 — 2026-12-09

### 优化与修复 / Improved & Fixed
- 修复部分网站（含点选/滑块验证码）登录与验证码始终不通过的问题，根因治理如下：① 隐私保护与防跟踪改为默认关闭，仅在用户显式开启时生效；② 防跟踪即使开启，也通过 unless-domain 白名单永不拦截腾讯防水墙、极验、阿里云盾、网易易盾、百度、reCAPTCHA/hCaptcha/Turnstile 等验证码与风控上报域名；③ 指纹防护重写为页面级确定性加噪（同页多次采样自洽），不再伪造 WebGL 厂商信息，并彻底移除强制 navigator.doNotTrack 注入；④ 触摸事件桥仅在实际生效 UA 为移动设备时注入，且只“追加”合成 touch 事件、不再阻断或吞掉原生 mouse/click，桌面网页与验证码 iframe 不再被污染。
- Fixed login and CAPTCHA (click/slider) failures on some websites with root-cause fixes: ① Privacy Protection and Anti-Tracking are now off by default and only apply when explicitly enabled; ② even with Anti-Tracking on, an unless-domain allowlist never blocks CAPTCHA/risk-control telemetry domains (Tencent Captcha, GeeTest, Aliyun, NetEase Yidun, Baidu, reCAPTCHA/hCaptcha/Turnstile); ③ the fingerprint shield now uses page-level deterministic noise (self-consistent across samples), no longer fakes WebGL vendor strings, and forced navigator.doNotTrack injection is removed entirely; ④ the touch-event bridge is injected only when the effective UA is a mobile device and only adds synthetic touch events without blocking or swallowing native mouse/click events, so desktop pages and CAPTCHA iframes are no longer affected.
- 为 LSUIElement 菜单栏应用补全主菜单与“编辑”菜单，输入框的复制、粘贴、剪切、全选与撤销/重做快捷键恢复可用。
- Added a main menu and an Edit menu for the LSUIElement menu-bar app so Copy, Paste, Cut, Select All, Undo and Redo shortcuts work again in text fields.
- 设置中心 AI 模型配置与 MCP 配置页修正控件错位与布局问题，长内容滚动与对齐更稳定。
- Fixed misaligned controls and layout glitches in the AI model and MCP settings panes, with more stable scrolling and alignment for long content.
- 内置导航页改为左上原点的翻转文档视图，分类展开时内容向下增长，不再把上方分类顶开；窗口变窄重排列数时保持当前滚动位置。
- The built-in navigation page now uses a top-left flipped document view so expanding a category grows downward without pushing the upper categories, and the scroll position is preserved when columns reflow on narrow windows.
- 帮助中心移除“跳到章节”下拉，头部更简洁；菜单栏定位针图标进一步放大，提升可见性。
- Removed the “Jump to section” dropdown from the Help Center for a cleaner header, and enlarged the menu-bar pin icon for better visibility.

---

## v0.6.0 — 2026-12-09

### 新增 / Added
- 新增 AI 助手窗口，包含流式对话、系统资源监测和带逐次审批的 Agent 任务三个页面，可从状态栏菜单与设置中心进入。
- Added an AI Assistant window with three tabs: streaming chat, system resource monitoring, and an Agent task runner with per-action approval, reachable from the status bar menu and Settings.
- 设置中心新增 AI 模型配置（OpenAI 兼容接口与 Anthropic Messages）、MCP 服务器接入（首期仅支持 tools）与 Skills 技能管理；API Key 与 MCP 令牌只存于 Keychain。
- Settings now includes AI model configuration (OpenAI-compatible endpoints and Anthropic Messages), MCP server integration (tools only in this release) and Skills management. API keys and MCP tokens are stored only in Keychain.
- Agent 危险操作（写入文件、运行命令等）一律逐次审批，不提供永久允许；Skills 内容仅读取展示，绝不自动执行脚本。
- Dangerous Agent actions (file writes, command execution, etc.) always require per-action approval with no permanent allow option; Skills content is read and displayed only and is never executed as a script.
- 用户脚本支持批量启动、关闭与删除；“新鲜事”替换为离线可用的帮助中心手册，覆盖本轮全部新功能。
- User scripts support batch enable, disable and delete; “News” is replaced by an offline Help Center manual documenting all new features.

### 优化与修复 / Improved & Fixed
- 首页分类默认折叠为两排（含“添加网站”），可一键展开全部或收起，并记住展开状态。
- Home categories now collapse to two rows by default (including the “add site” tile), with one-tap expand-all/collapse and persisted state.
- 修复隐藏地址栏后底部按钮变形错位的问题。
- Fixed distorted and misaligned bottom toolbar buttons after hiding the address bar.
- 网站图标升级：优先解析页面 link 与 Web App Manifest，按真实像素短边择优，缓存目录升级到 favicons-v3 并淘汰旧低清图；菜单栏网站图标略微放大。App 与 Dock 图标保持不变。
- Improved website icons: page links and Web App Manifest are parsed first, the best image is chosen by real pixel short edge, the cache is upgraded to favicons-v3 with old low-resolution images retired, and the menu bar icon is slightly larger. App and Dock icons are unchanged.

---

## v0.5.1 — 2026-12-09

### 优化与修复 / Improved & Fixed
- 修复 ⌥⌘N 新建内部标签及 ⌃Tab、⇧⌃Tab 切换标签的键盘事件处理。
- Fixed keyboard handling for ⌥⌘N new internal tabs and ⌃Tab / ⇧⌃Tab tab switching.
- 同一会话内切换标签时，现在会补充恢复表单输入、选择状态和滚动位置；用户开始输入后会取消延迟回填，关闭标签、清空页面或恢复会话时同步清理快照。
- Tab switching now additionally restores form values, selection state and scroll position within the same session. Delayed restoration is cancelled when the user starts typing, and snapshots are cleared when tabs close, pages are cleared or sessions are restored.
- 修复 X 登录账号框在中文输入法组词期间因页面回写导致的拼音重复问题。
- Fixed duplicated Pinyin composition in the X login username field caused by the page rewriting its value during IME composition.
- 设置与脚本编辑器的未保存确认、ZIP 导入前确认和嵌套弹窗关闭更加可靠；取消导入确认时，ZIP 复核窗口会保持打开。
- Improved unsaved-change confirmation and nested-dialog closing in Settings and the script editor; cancelling the confirmation before ZIP import now leaves the import review window open.
- manifest ZIP 导入支持按顺序合并多个 JS 引用，并兼容无名称的 Chrome `content_scripts` 条目及下划线形式的 `run_at`。
- Manifest ZIP imports now combine multiple JS references in order and support unnamed Chrome `content_scripts` entries plus underscore-form `run_at` values.

---

## v0.5.0 — 2026-12-08

### 新增 / Added
- 扩充内置导航的分类与站点收录，覆盖搜索、AI、社交、媒体、效率、阅读、游戏、开发和设计等常用服务；新增“AI 图片生成”和“AI 视频生成”分类。
- Expanded the built-in navigation with more categories and sites across search, AI, social, media, productivity, reading, games, development and design, including new AI image and AI video categories.
- 用户脚本支持按更新源在线检查并安装新版本；设置中心新增脚本管理页，ScriptCat 备份和 manifest ZIP 的导入兼容性得到改进。
- User scripts can now check and install updates from their update sources; Settings adds a script manager, while ScriptCat backups and manifest-based ZIP imports are more compatible.

### 优化与修复 / Improved & Fixed
- 支持按协议全局始终允许外部应用，并改进新标签、主页返回、窗口居中、透明度和标签会话状态。
- Added per-scheme “always allow” external-app handling and improved tabs, Home navigation, window centering, opacity and tab session state.
- 修复空主页标签可能继承共享 WebView 旧页面、错误状态或异步导航回调的问题；manifest 引用的普通 JS 文件现在会按需解压。
- Fixed empty Home tabs inheriting stale pages, error state or asynchronous navigation callbacks from the shared WebView; plain JS files referenced by manifests are now extracted on demand.
- ZIP 导入不再把未引用的脚本缓存计入解压配额，同时保留路径安全、条目数和实际解压文件大小检查；显式设置的 Google 主页不再被强制替换。
- ZIP import no longer counts unreferenced script caches toward extraction quotas while retaining path-safety, entry-count and extracted-size checks; an explicitly configured Google Home URL is no longer replaced.
- 标签栏“+”现在与 ⌘N 一致，默认新建独立菜单栏面板；ZIP 导入错误详情使用固定高度的可滚动区域，超长信息不再把确认按钮挤出屏幕。
- The tab-bar “+” now matches ⌘N and opens an independent menu-bar panel by default; ZIP import errors use a fixed-height scrollable detail view so long messages no longer push confirmation buttons offscreen.
- 主页分类支持折叠/展开并记住状态；恢复旧的多标签会话时不再自动显示内部标签栏，只有显式新建内部标签才显示。
- Home categories can now be collapsed or expanded with persisted state; restoring an old multi-tab session no longer automatically shows the internal tab bar, which appears only when explicitly creating an internal tab.
- ZIP 解包改为进程内解析，兼容 ScriptCat 备份中的中文文件名和 deflate 条目，并继续校验路径、大小、数量和 CRC。
- ZIP extraction now runs in-process for compatibility with Chinese filenames and deflate entries in ScriptCat backups, while retaining path, size, entry-count and CRC validation.

---

## v0.4.0 — 2026-12-07

### 新增 / Added
- 下载管理器接入真实 WKDownload 流程，支持进度、历史、取消与重试；新增外部链接、网站权限、隐私数据清理和本地备份恢复。
- Added a download manager with real WKDownload handling, progress, history, cancellation and retry, plus external-link policies, website permissions, privacy cleanup and local backup/restore.
- 用户脚本支持 GM API、元数据编辑、站点匹配和 ZIP 导入；广告拦截新增规则订阅与页面元素选择；快捷键中心集中管理常用操作。
- User scripts now support GM APIs, metadata editing, site matching and ZIP import; ad blocking adds rule subscriptions and element picking, while the shortcut center centralizes common actions.

### 优化与修复 / Improved & Fixed
- 透明度入口移至面板右上角并使用竖向滑块；改进深色底栏、图标、边距、主题适配、右下角缩放和实时尺寸提示。
- Moved opacity controls to the top-right corner with a vertical slider; improved the dark toolbar, icons, margins, themes, bottom-right resizing and live size feedback.
- 修复下载回调、错误页地址、主页地址同步、导航状态、设备模拟、代理设置和多项偏好持久化问题。
- Fixed download callbacks, error-page URLs, home URL synchronization, navigation state, device simulation, proxy settings and multiple preference persistence issues.

---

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
