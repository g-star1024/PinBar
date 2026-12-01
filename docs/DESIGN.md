# PinBar 产品设计文档

> 对标 MenubarX v1.7.5 的 Clean-room 学习项目。本文档定义产品身份、功能规划与内置信息。
> 铁律依据见 [DEV_RULES.md](DEV_RULES.md)。

---

## 1. 产品身份

| 项 | 定义 |
|---|---|
| **项目名** | PinBar |
| **App 显示名** | 英文 `PinBar` / 中文 `钉栏`（跟随系统语言） |
| **Slogan** | 英文 "Pin the web to your menu bar." / 中文 "把网页钉进菜单栏" |
| **Bundle ID** | `com.pinbar.app` |
| **URL Scheme** | `pinbar://`（预留：`pinbar://open?url=`、`pinbar://search/?q=`） |
| **最低系统** | macOS 11.0 Big Sur |
| **技术栈** | Swift 5.9 + AppKit 纯代码 + WebKit，XcodeGen 管理工程 |
| **许可定位** | 学习项目；发布需原创代码 + 开源协议（建议 MIT 或 GPL-3.0） |

**命名理由**：Pin（钉住）+ Bar（菜单栏），一个词说清产品本质；发音简短、无歧义、域名/商标冲突风险低。中文名「钉栏」直译且符合中文工具类 App 命名习惯（如「剪贴板」「菜单栏」）。

## 2. App 图标设计

- **概念**：白色图钉「钉」在线框地球仪上，圆角方形底，靛蓝 `#4f46e5` → 青色 `#06b6d4` 对角渐变。
- **文件**：`assets/appicon.jpg`（源图 1920×1920），已切图进 `Resources/Assets.xcassets/AppIcon.appiconset/`（16–512 @1x/2x 全尺寸）。
- **菜单栏图标**：SF Symbol `globe.desk.fill`，`isTemplate = true` 自动适配深浅色菜单栏。
- **设计语言**：扁平、玻璃高光、无文字。后续迭代可加「钉住状态」的图标变体（pin.fill 角标）。

## 3. 功能规划

### 3.1 对标 MenubarX 的功能（v1 → v2）

| 功能 | MenubarX 实现参考 | PinBar 规划 | 状态 |
|---|---|---|---|
| 菜单栏弹出浏览器 | NSStatusItem + NSPopover + WKWebView | 已实现（骨架） | ✅ v0.1 |
| 多书签切换 | TabManager/TabItem | BookmarkManager + 右键菜单 | ✅ v0.1 |
| 工具栏导航 | back/forward/reload/home | BrowserToolbar | ✅ v0.1 |
| Pin 置顶面板 | popover.behavior 切换 | 已实现 | ✅ v0.1 |
| 关闭面板 | performClose | 已实现 | ✅ v0.1 |
| 登录态持久化 | WKWebsiteDataStore.default | 已实现 | ✅ v0.1 |
| 新窗口拦截 | decidePolicyFor | 已实现（交系统浏览器） | ✅ v0.1 |
| 网页 alert/confirm | WKUIDelegate | 已实现 | ✅ v0.1 |
| 自定义主页 | homeURL | Preferences 已留 | 🔜 v0.2 |
| 快捷键开关面板 | KeyboardShortcuts + CarbonHotKey | 引入 sindresorhus/KeyboardShortcuts | 🔜 v0.2 |
| 开机自启 | ServiceManagement SMAppService | LoginItemManager | 🔜 v0.2 |
| Detach 独立窗口 | NSWindow 记忆位置尺寸 | WindowController + frameAutosaveName | 🔜 v0.3 |
| 透明度调节 | NSWindow alphaValue + 滑块 | OpacityPopover | 🔜 v0.3 |
| 网页深色模式 | DSFAppearanceManager + CSS 注入 | AppearanceManager | 🔜 v0.3 |
| User-Agent 切换 | customUserAgent 预设列表 | UA 预设（iPhone/iPad/Edge/Linux） | 🔜 v0.4 |
| AdBlock | WKContentRuleListStore + eyeo EasyList | AdBlocker 模块 | 🔜 v0.4 |
| 自定义 JS/CSS 脚本 | WKUserScript + 编辑器 | ScriptManager + 编辑器 | 🔜 v0.5 |
| 位置模拟 | location-override.js 劫持 geolocation | JS 注入 + CoreLocation | 🔜 v0.5 |
| 触摸模拟 | safari-touch-emulator.user.js | 内置 touchemulator 脚本 | 🔜 v0.5 |
| 视频画中画 | JS 监听 pip 事件 + AVKit | PiP 按钮 | 🔜 v0.6 |
| 单站缓存清除 | WKWebsiteDataStore 按域名删除 | 右键菜单项 | 🔜 v0.6 |
| iCloud 同步 | CloudKit + NSUbiquitousKeyValueStore | SyncManager | 🔜 v0.7 |
| 悬停预览 | v1.7.5 新增 | HoverPreview | 🔜 v0.7 |
| Notch 避让 | 检测图标被刘海遮挡自动 Detach | NotchGuard | 🔜 v0.8 |
| 自动更新 | Sparkle | Sparkle 集成 | 🔜 v1.0 |

### 3.2 超越对标的未来功能（PinBar 差异化）

| 功能 | 说明 | 版本 |
|---|---|---|
| **命令面板** | `Cmd+K` 呼出，模糊搜索书签 + 输入 URL + 执行动作，对标 Raycast 体验 | v2.0 |
| **工作区分组** | 书签分组（工作/生活/开发），一键切换整套面板 | v2.0 |
| **AI 侧边栏** | 内置 AI 对话面板，可「总结本页」/「翻译本页」，支持自定义 OpenAI 兼容端点 | v2.1 |
| **阅读模式** | 一键剥离页面噪音（依赖 Readability.js 思路），字号/行宽可调 | v2.1 |
| **整页截图 + 标注** | 滚动截图、即时标注、复制到剪贴板 | v2.2 |
| **Cookie 隔离 Profile** | 同一站点多账号（工作号/私人号）独立 dataStore | v2.3 |
| **Shortcuts.app 支持** | App Intents：「打开 XX 书签」可被快捷指令调用 | v2.3 |
| **内置翻译** | 选中文字 → 系统翻译框架（macOS 15+ Translation API） | v2.4 |
| **定时刷新** | 按书签设置自动重载间隔（监控类网页） | v2.4 |
| **导入/导出** | Netscape bookmarks.html 兼容，迁移 Chrome/Safari | v2.5 |

### 3.3 商业化规划（学习项目定位：先免费开源）

- 不做 Paddle 订阅；若未来发布，采用「免费核心 + 一次性 Pro 解锁」而非订阅制，与对标形成差异。
- Pro 候选：iCloud 同步、AI 侧边栏、多 Profile、整页截图。

## 4. 内置信息

### 4.1 内置书签（首次启动种入，用户可删）

GitHub、ChatGPT、Gemini、YouTube、X、Hacker News、哔哩哔哩、知乎、Notion、Figma
（中英双语用户画像各占一半，见 `BookmarkManager.builtins`）

### 4.2 内置 User-Agent 预设（v0.4）

| 名称 | UA 摘要 |
|---|---|
| macOS Safari | 默认，不伪装 |
| iPhone 15 | 移动端布局触发 |
| iPad | 平板布局 |
| Windows Edge | 兼容性测试 |
| Linux Firefox | 兼容性测试 |

### 4.3 内置脚本（v0.5+）

- `touchemulator.js`：鼠标→触摸事件模拟（来源：hammerjs/touchemulator，MIT）
- `location-override.js`：geolocation 劫持桥（自研实现，思路同 MenubarX）
- `dark-reader.css`：深色模式注入（自研简化版）

### 4.4 内置过滤规则（v0.4 AdBlock）

- eyeo EasyList + EasyListChina（GitLab 公开源，注意其 CC 许可与再分发条款）

## 5. 双语设定

- **策略**：`en.lproj` + `zh-Hans.lproj` 双资源目录，开发语言 en。
- **铁律**：所有用户可见字符串走 `L("key")`，禁止硬编码（见 DEV_RULES #2）。
- **语言跟随**：默认跟随系统 `preferredLocalizations`；v0.2 提供应用内强制切换（写 `AppleLanguages` 域）。
- **覆盖范围**：菜单、工具栏 tooltip、对话框、设置页、右键菜单、关于页。书签标题保留品牌原名不翻译。
- **Key 命名**：`模块.用途`，如 `toolbar.reload`、`menu.open_home`、`dialog.ok`。

## 6. 信息架构（设置窗口，v0.2）

```
设置 (PinBar 钉栏)
├── 通用：开机自启 / 语言 / 快捷键 / 恢复上次会话
├── 书签：列表增删 / 排序 / 默认主页
├── 浏览器：UA 预设 / AdBlock 开关 / 深色模式
├── 脚本：自定义 JS/CSS 列表（Pro 数量限制取消）
└── 关于：版本 / 更新日志 / 反馈 / 开源协议
```
