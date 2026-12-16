<div align="center">

# PinBar · 钉栏

**Menu-bar browser for macOS — 常驻菜单栏的轻量浏览器窗口**

一个图标，一个常驻窗口：任何网页钉在菜单栏里，随手可见、随手可关。

`Swift 5.9` · `AppKit + WebKit` · `Universal (Apple Silicon + Intel)` · `macOS 11+` · `中英双语`

[下载最新版](https://github.com/g-star1024/PinBar/releases/latest) · [官网](https://g-star1024.github.io/PinBar/) · [更新日志](CHANGELOG.md)

<img src="Resources/branding/icon-master.jpg" width="128" alt="PinBar icon" />

</div>

---

## 功能

| 分类 | 能力 |
|---|---|
| 窗口 | 菜单栏弹出面板、右/下边缘拖拽改尺寸、Detach 独立窗口（位置记忆）、钉住、透明度、缩放 |
| 多站点 | 每个书签独立菜单栏图标、悬停展开、Notch 避让、Favicon 真实图标 |
| 设备模拟 | iPhone / iPad / Android / Kindle / macOS·Windows·Linux·Edge 桌面档 —— UA + 窗口尺寸一键切换 |
| 按站点设置 | 本站 UA、本站广告拦截（跟随全局 / 拦截 / 放行），导航自动应用 |
| 标签 | 多标签、拖拽排序、会话恢复、自动销毁释放内存 |
| 脚本 | greasyfork / openuserjs 链接直接安装、元数据解析（@match/@run-at）、应用内编辑器、JS 错误桥接、按站点匹配、全部更新 |
| 广告拦截 | EasyList + EasyListChina、编译缓存优先、7 天自动更新、站点白名单 |
| 下载 | 自动转存「下载」文件夹、重名递增、完成提示 |
| AI 助手 | 独立助手与浏览器侧会话、多模型配置、流式回复、技能、MCP 工具、失败重试与草稿保留 |
| 空间与备份 | 多空间隔离、工作区切换、本地加密快照、WebDAV 备份、恢复前安全快照 |
| 其它 | AdBlock、PiP、静音、位置模拟、网页深色、快捷搜索、错误兜底页、本地文件拖放预览、pinbar:// Scheme、开机自启、⌃X 全局显隐 |
| 设置 | 分类设置中心、开发者检查器、配置导入导出、缓存清理、登录态保留 |

## 构建

```bash
brew install xcodegen        # 或使用项目内置的 ~/bin/xcodegen
cd PinBar
xcodegen generate
xcodebuild -project PinBar.xcodeproj -scheme PinBar \
  -configuration Release -derivedDataPath build \
  -destination 'generic/platform=macOS' build
```

产物：`build/Build/Products/Release/PinBar.app`（Universal：`lipo -info` 应显示 `x86_64 arm64`）。

## 开发铁律（摘要）

0. **Clean-room**：只依据行为观察与公开 API 实现，第三方资源与二进制一律不入库、不搬运
1. `*.xcodeproj` 由 XcodeGen 生成，不入库
2. 业务代码禁止直连 `UserDefaults`，统一走 `Preferences`
3. `WKWebView` 只创建一次常驻复用；重建走 `rebuildWebView()`
4. 双语文案一律经 `L("key")`，新增 key 需同时补 en / zh-Hans
5. 界面动画 / 间距 / 圆角 / 材质引用 `DesignTokens`，禁止裸数字
6. 交付前门禁：`xcodegen generate` → Debug build → Release `-destination 'generic/platform=macOS'` → `lipo -info` 验证双架构
7. 所有参与 Auto Layout 的子视图必须 `translatesAutoresizingMaskIntoConstraints = false`（历史白屏根因）

完整版本见 [docs/DEV_RULES.md](docs/DEV_RULES.md)。

## 目录结构

```
PinBar/
├── Sources/            # 全部 Swift 源码（纯代码 AppKit，无 Storyboard）
├── Resources/          # Info.plist / 双语 strings / Assets（含 App 图标）
├── docs/               # 开发铁律、GitHub Pages 官网
├── preview/            # 设计原型与蓝图 HTML
├── project.yml         # XcodeGen 工程定义
└── CHANGELOG.md
```

## 鸣谢

感谢 [MenubarX](https://menubarx.app) 带来的菜单栏浏览器交互启发。

## 许可

PinBar 自有代码按 MIT 许可。`Resources/CLIAnything/` 中的第三方 CLI-Anything harness、上游模板、清单与依赖不适用该概括声明；它们保留各自许可与来源边界，当前仅作为固定审计/开发资源，不代表已完成再分发授权或法务 clearance。6 项商业/专有 CLI 未收录，完整审计证据与发布阻塞见 `Tools/cli-audit/`。
