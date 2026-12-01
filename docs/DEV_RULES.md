# PinBar 开发铁律（DEV RULES）

> 违反任意一条 = 任务未完成。每条附理由，评审时逐条核验。

## 0. 合规底线

**铁律 0：Clean-room 实现。** MenubarX 是闭源商业软件。本项目只允许借鉴其**公开功能与产品思路**，禁止复制其任何代码、二进制、资源文件（图标/JS/nib）、字符串文案。逆向分析产物（PRD）仅作学习参考，不得进入产品仓库。

**铁律 0.1：第三方依赖必须核对许可证。** 引入任何库前先确认 License（MIT/Apache/BSD 可用；GPL/AGPL 需评估传染性；eyeo 过滤规则注意 CC 条款）。在 `docs/THIRD_PARTY.md` 登记每个依赖的名称、版本、License、用途。

## 1. 架构与工程

**铁律 1：纯代码 UI，禁止 Storyboard/XIB。** 工程由 `project.yml`（XcodeGen）生成，`.xcodeproj` 不入库（加入 .gitignore）。修改工程结构只改 project.yml。

**铁律 1.1：菜单栏应用三件套不可省。** `LSUIElement=true` + `NSApp.setActivationPolicy(.accessory)` + 状态栏图标 `isTemplate=true`。任何新窗口都必须确认不会让 App 出现在 Dock。

**铁律 1.2：模块边界。** `Sources/` 按职责分文件，单文件 ≤ 300 行。新增能力先建独立文件，禁止往 AppDelegate 堆逻辑。依赖方向：UI → Core → System，禁止反向依赖。

## 2. 双语（i18n）

**铁律 2：所有用户可见字符串必须走 `L("key")`。** 新增 key 必须同时补 `en.lproj` 与 `zh-Hans.lproj` 两份文件，缺一不得合并。禁止硬编码中英文文案、禁止在代码里 if 语言拼字符串。

**铁律 2.1：Key 命名 `模块.用途` 小写下划线。** 带参数用 `%d`/`%@` 占位，禁止字符串拼接翻译（中英文语序不同）。

## 3. WKWebView 与内存

**铁律 3：WKWebView 常驻复用。** 进程内只创建一个 WebView 实例，面板开/关只切换可见性，禁止反复重建（内存抖动 + 登录态丢失）。

**铁律 3.1：导航安全。** `decidePolicyFor` 必须处理 `targetFrame == nil`（新窗口）交还系统浏览器；`_blank`、`mailto:`、自定义 scheme 不得在面板内失控加载。

**铁律 3.2：JS 桥接防泄漏。** `WKScriptMessageHandler` 必须 weak 持有或用中间代理类，防止 WebView↔Swift 循环引用。

**铁律 3.3：禁止私有 API 进入 Release。** 任何 `setValue(_:forKey:)` 式私有键（如 developerExtrasEnabled）必须包在 `#if DEBUG` 内。上架审核被拒 = 事故。

## 4. 数据与隐私

**铁律 4：用户数据存 Application Support，不塞 UserDefaults。** UserDefaults 只存轻量偏好（≤ 1KB 的开关/字符串）。书签列表等结构化数据 v0.2 起迁移到 JSON 文件。

**铁律 4.1：不收集浏览内容。** 埋点（若引入）默认关闭且可一键关；禁止上报 URL、页面内容、Cookie。崩溃日志不含用户数据。

**铁律 4.2：权限最小化。** Info.plist 里每条 UsageDescription 必须对应真实功能；不申请用不到的权限（相机/麦克风/定位按需才加）。

## 5. 性能与体验

**铁律 5：主线程零阻塞。** 网络、磁盘、JS 编译（AdBlock 规则）一律后台队列；UI 更新回主线程。面板呼出到可交互 ≤ 100ms。

**铁律 5.1：面板行为一致性。** Pin 状态 = `.applicationDefined`，非 Pin = `.transient`；切换必须即时生效并持久化到 Preferences。

**铁律 5.2：深浅色 + 刘海适配。** 所有自绘 UI 必须用系统语义色（`controlAccentColor` 等），禁止写死颜色值；涉及菜单栏图标位置的功能必须测试 notch 机型。

**铁律 5.3：设计 Token 强制（蓝图 v2.1）。**
- 动画时长一律引用 `Motion.fast/.base/.slow/.spring`（`DesignTokens.swift`），禁止裸数字；
- 同屏同时活动的动画 ≤ 2 个；
- 圆角/间距引用 `Radius` / `Spacing` / `Metrics`，禁止魔法数；
- 材质引用 `Material.toolbar/.hud/.overlay`，Intel 稳定档由 `Perf.tier` 自动降级；
- 图标统一 SF Symbols 13pt medium，经 `makeSymbol(fallback:)` 模式兜底 macOS 11 可用性；禁止 emoji 充当界面图标；
- 新界面交付前与 `preview/interactive-prototype.html` 对照验收。

## 6. 质量门禁

**铁律 6：每次合并前必须过编译门禁。**
```bash
xcodegen generate
# 日常开发（Debug，活动架构）
xcodebuild -project PinBar.xcodeproj -scheme PinBar -configuration Debug build CODE_SIGNING_ALLOWED=NO
# 发布产物（必须带 destination 才出双架构 fat binary）
xcodebuild -project PinBar.xcodeproj -scheme PinBar -configuration Release \
  -destination 'generic/platform=macOS' build CODE_SIGNING_ALLOWED=NO
lipo -info <产物>/PinBar.app/Contents/MacOS/PinBar   # 必须显示 x86_64 + arm64
```
编译失败/新增 warning 不得合并（存量 warning 逐步清零）。

**铁律 6.1：Web UI 相关改动先查 modern-web-guidance。** 涉及 HTML/CSS/JS（注入脚本、错误页、内置页面）实现前，先用已安装的 `modern-web-guidance` 技能检索现代 Web 平台最佳实践，禁止凭记忆写过时方案。

**铁律 6.2：提交规范。** Conventional Commits（`feat:`/`fix:`/`docs:`…），一个提交只做一件事。禁止 `--no-verify` 绕过检查。

**铁律 6.3：功能开关。** 未完成的实验性功能放 `FeatureFlags`，默认关闭；禁止半成品直接暴露给用户。

## 7. 版本与发布

**铁律 7：语义化版本。** `主.次.修订`，每个 release 更新 `docs/CHANGELOG.md`（双语）。

**铁律 7.1：更新通道。** v1.0 前用手动 Sparkle appcast 测试通道，正式发布前必须换独立 feed URL，禁止让用户收到测试版。

---

### 交付前自检清单

- [ ] 新字符串是否双语齐全（en + zh-Hans）？
- [ ] 是否引入新依赖？License 是否登记？
- [ ] WKWebView 是否仍是单实例？
- [ ] 是否有私有 API 未包 `#if DEBUG`？
- [ ] xcodegen + xcodebuild 是否通过、无新增 warning？
- [ ] 菜单栏/深浅色/notch 是否实测截图确认？
