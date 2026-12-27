# Changelog

## v0.17.18 — 2026-12-27

### 新增 / Added
- **触控板双指捏合缩放页面（Chrome/Edge 同款手势）**：面板根视图挂 `NSMagnificationGestureRecognizer`，捏合过程连续调整 `WKWebView.pageZoom`（实时预览、不落盘），手势结束吸附到最近 Chrome 档位后按 v0.17.17 语义持久化（有站点写本站覆盖、首页/错误页写全局默认）。边界钳制 25%–500%。

### 验证 / Verification
- 最终候选源码全量 **467 项 XCTest、0 failures，TEST SUCCEEDED**（Debug x86_64，`CODE_SIGNING_ALLOWED=NO`）；`ZoomFeatureTests` 新增 2 例：捏合吸附（1.07→1.1、1.04→1.0、2.6→2.5、边界 0.2→0.25、5.4→5.0）与连续值钳制（base×magnification）、snap 后档位按站点落盘。
- 中英文 Localizable strings `plutil -lint` 通过（本次无新增文案）。

### 限制 / Notes
- 捏合手势依赖真实触控板多指事件，无法脚本合成；真机闭环需真人双指捏合复验，自动化边界见本版本 ROADMAP 发布记录。

## v0.17.17 — 2026-12-27

### 新增 / Added
- **Chrome/Edge 风格页面缩放**：⌘+/⌘−/⌘0 与齿轮菜单新增「− 百分比 +」缩放行，按 Chrome 标准档位表（25/33/50/67/75/80/90/100/110/125/150/175/200/250/300/400/500%）步进；当前值不在档位上时取方向上最近档位，边界自动钳制。缩放**按站点自动记忆**（复用本站覆盖 `SiteOverrides.zoom`，www 归一同键）；首页/错误页等无站点页面写入全局默认缩放。⌘0/点按百分比 = 本站回到 100%（清除本站覆盖），与 Chrome 语义一致。
- **顶部「显示(View)」主菜单**：新增放大 ⌘=、缩小 ⌘−、实际大小 ⌘0 三项，action 经 `PanelManager.activeBrowser` 转发当前 key 面板（无 key 面板回退主面板）；面板为 key 窗口时本地键盘监听先消费事件，与菜单快捷键不双重触发。

### 修复 / Fixed
- **切换缓存标签页缩放串台**：`restoreCurrentTab` 走 WKWebView interactionState 缓存恢复时不经过 load() 链路，此前沿用上一个标签的缩放档位；现恢复后按目标 host 重放 `applySiteZoom`。WebView 重建（`setupWebView`）初值同步改为按目标站点的有效缩放（本站覆盖 > 全局档位），不再只看全局。
- **重复键盘监听泄漏**：`viewDidLoad` 与 `setupToolbar` 各安装一次 local monitor（旧 monitor 被覆盖后永不移除）；`installKeyboardShortcuts` 现幂等，仅安装一次。
- **⇧⌘= / ⇧⌘− 不再漏响应**：键盘缩放进位从仅 `⌘=`/`⌘-` 扩展到带 Shift 的同键（对齐 Chrome ⌘+ 写法）。

### 改进 / Changed
- 全局默认缩放 `pinbar.zoomLevel` 有效范围从 0.5–3.0 扩到 0.25–5.0，与新档位表一致（存量值不受影响）。
- 缩放仅使用 `WKWebView.pageZoom` 原生 API，不复活 body `style.zoom` 注入（保持既有守护测试红线）。

### 验证 / Verification
- 最终候选源码全量 **465 项 XCTest、0 failures，TEST SUCCEEDED**（Debug x86_64，`CODE_SIGNING_ALLOWED=NO`）；新增 `ZoomFeatureTests` 8 例：档位表步进/最近档位吸附/边界钳制、全局 clamp、本站覆盖优先、`applySiteZoom` 重放、菜单放大写站点覆盖且 ⌘0 清覆盖归一、无站点页写全局、重建 WebView 尊重站点覆盖、齿轮菜单含缩放行。
- 中英文 Localizable strings `plutil -lint` 通过。

### 限制 / Notes
- 单元与视图级验证不等于安装版真机 E2E；真机缩放（面板唤出、快捷键、菜单百分比行）验收见本版本 ROADMAP 发布记录。

## v0.17.16 — 2026-12-27

### 改进 / Changed
- **PC/桌面端环境指纹层 1:1 补齐 MenubarX 1.7.5 `userAgentJs`**：此前 `screen/outerWidth/outerHeight/screenTop/document.hidden/visibilityState` 伪装仅在移动 UA 注入，桌面档完全缺失；现按逆向结论对**所有 UA（含桌面）**在 document-start、仅主帧无条件注入同一环境脚本，与 MenubarX「每个 Tab、所有 UA 无条件注入」一致。移动档继续使用所选设备预设的固定逻辑分辨率；桌面档传 0 并回退到 document-start 时刻的 `window.innerWidth/innerHeight`（等价 MenubarX 用实时 view 宽与内容区高度插值），桌面站点响应式断点仍由真实视口驱动，不注入 body zoom。
- **新增 `window.mxua` 全局变量**：对齐 MenubarX 模板首段的同名全局，值为原生侧计算出的生效 UA；UA 串经 JSON 字符串字面量编码（`/` 不转义、引号与反斜杠安全转义），防止外部可控 UA 内容 breakout 成脚本。站点强制原生 Safari UA 等无显式 UA 场景下，页面侧回退到实际 `navigator.userAgent`，保证 `mxua` 始终非空。
- **新增画中画状态中继 `pipState`**：环境脚本监听 `enterpictureinpicture` / `leavepictureinpicture` 事件，向 `window.webkit.messageHandlers.pipState` 按 MenubarX 同名消息 post `true`/`false`；原生侧以独立弱引用 `WKScriptMessageHandler` 注册（消息体是 Bool，无法走原有 `[String: Any]` 字典分发），在字典 guard 之前截留并记录 `pagePictureInPictureActive` 状态。本次只落状态，不新增菜单/UI。
- 移动触摸桥 `mobileTouch` 维持仅移动 UA 注入；桌面档不挂载触摸模拟，避免干扰桌面网页与跨源点选验证码 iframe。

### 修复 / Fixed
- **悬停 AI 按钮可能崩溃（既有缺陷，全量测试中被物理鼠标悬停偶然暴露）**：`AIAssistantButtonState` 是普通 `NSObject`（非 `NSResponder`），其 `@objc func mouseEntered(with:)` / `mouseExited(with:)` 被 Swift 导出为 `mouseEnteredWith:` / `mouseExitedWith:`，而 `NSTrackingArea` 派发的选择子是 `mouseEntered:` / `mouseExited:`；鼠标进入/离开使用该状态对象作为 tracking owner 的 AI 按钮时会触发 `unrecognized selector` 崩溃。现以 `@objc(mouseEntered:)` / `@objc(mouseExited:)` 显式对齐 AppKit 选择子（运行时反射验证修复前后差异）。

### 说明 / Notes
- **Notification 有意保留 PinBar 现有更严格实现，不照搬 MenubarX 旧消息名**：MenubarX 的 `NotificationOverride` 静态 `permission` 恒返回 `"granted"` 并 post `notifyRequest`，构造器无条件 post `notify {title,body}`；PinBar 现有 `WebsitePermissionBridge` 按站点授权态返回 `granted`/`default`、`requestPermission` 同时支持 Promise 与回调并走原生授权弹窗、通知经 `UNUserNotificationCenter` 投递且点击可回面板，是原版的功能超集且隐私模型更严格。重复注册 `notify`/`notifyRequest` 只会造成双重通知与权限倒退，故本次明确不做 1:1 消息名复制。
- 注入时机沿用 v0.17.15 收敛原则：承担首帧环境/API shim 的脚本（本环境层、权限桥、触摸桥、桌面 platform、地理覆盖）保持 document-start；仅做 DOM 事件委托/快照的脚本默认 document-end，用户脚本默认时机由 v0.17.15 的一次性迁移统一为 document-end。

### 验证 / Verification
- 最终候选源码全量 **457 项 XCTest、0 failures，TEST SUCCEEDED**（Debug x86_64，`CODE_SIGNING_ALLOWED=NO`）；`DeviceEmulationJavaScriptTests` 新增 3 个用例：①环境脚本包含 MenubarX 完整表面（screenTop/screen/outer/visibility/`mxua`/pipState 双事件/幂等标记与数值）；②真实 WKWebView 执行验证尺寸与可见性覆写、含引号/反斜杠/`</script>` 的 UA 经转义后 `window.mxua` 原样可读、`pipState` 按进入→离开顺序中继 `[true, false]`；③桌面档 0 尺寸回退实时视口且空 UA 时 `mxua` 回退 `navigator.userAgent`。
- 既有设备切换回归测试按新契约更新为「切桌面后重建 WebView：移动触摸桥 `__pinbarMobileTouch` 必须移除，环境层 `__pinbarDeviceEmulation` 保留恰好一条且为桌面实时视口参数（fixedWidth/Height=0），并含 `mxua`/`pipState`」；另修复并经定向复测确认 AI 按钮悬停选择子崩溃。
- 中英文 Localizable strings `plutil -lint` 通过。

### 限制 / Notes
- 单元与 WKWebView fixture 验证不等于 PinBar 安装版真机 E2E；sis001.com 真机复验结果、出口 IP 与「IP 漂移后全新挑战闭环」边界见本版本 ROADMAP 发布记录。
- 真实云端模型、真实账号、Excel/Numbers 实际打开、第三方 MCP、人工审批及其他既有待验收范围不因此次发布自动关闭。

## v0.17.15 — 2026-12-27

### 修复 / Fixed
- **Cloudflare 验证页无限刷新循环的兜底自愈**：新增 `ChallengeLoopDetector` 纯逻辑检测器——45 秒滚动窗口内同一 host 出现 ≥3 次挑战信号（典型为代理出口 IP 漂移导致 `cf_clearance` 失效后的连续 meta-refresh/复选框挑战）即判定死循环，每个 host 在每次 App 运行内最多自动重建 WebView 一次并提示「检测到验证页循环，已自动重新加载一次」，从状态机层面保证不会反复自动 reload；与 v0.17.14 每 host 一次的单向 Safari-UA 持久自愈状态机解耦。
- **用户脚本注入默认全部后移到页面加载完成后（document-end）**：新增按 `scripts.json` 文件维度的一次性迁移（`pinbar.scripts.endTimingMigration.v1.<路径哈希>` 标记），升级后首次启动把全部用户脚本的 `runAtStart` 统一置为 `false` 并落盘；迁移只执行一次，之后用户在脚本编辑器手动改回 document-start 不会被再次覆盖。新脚本的默认时机本就是 document-end。
- **Cloudflare 验证页/挑战帧豁免用户脚本**：每个用户脚本与 CSS 注入前增加只读守卫——`challenges.cloudflare.com` / `*.cloudflare.com` 的挑战路径在 document-start 即豁免；document-end 再用「Just a moment / 请验证您是真人 / 正在进行安全验证」等标题与 `#challenge-form`、`.cf-turnstile`、`#cf-challenge-running`、挑战 iframe 等 DOM 信号兜底，避免全站匹配脚本（含跨源挑战子帧）在验证刷新循环中反复执行、与页面自身刷新叠加。
- **内部注入时机收敛**：交互状态快照（`TweakJS.interactionState`）与用户名输入组合保护（`xUsernameCompositionGuard`）仅做 DOM 事件委托，由 document-start 调整到 document-end，在用户首次输入前完成监听即可；承担首帧 API shim 的权限桥、地理覆盖、移动端 touch/viewport 等脚本保持原早期时机，避免功能回退。
- **PC 端 UA 与 MenubarX 1.7.5 逐字对齐**：桌面/移动预设从 Chrome/143 系回调为 MenubarX 逆向提取的精确串——macOS/Windows/Linux `Chrome/129.0.0.0`、Edge `Edg/129.0.2792.79`、Android `Chrome/129.0.6668.100 Mobile`（iPhone/iPad 18_1 串不变）；站点 `forcesSafariUA` 与自定义 UA 优先级不变。
- **补齐 `window.open` / `target=_blank` 弹窗承接**：实现 `WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:)`（对齐 MenubarX），使用 WebKit 传入的同一 `WKWebViewConfiguration`（共享进程、数据存储与脚本注册）创建页内覆盖弹窗（带关闭条与进度条，支持 `window.close()` 自动移除）；`window.open` 类脚本导航（`.other`）不再被主框架策略直接取消，链接点击（⌘/⌥/target=_blank）仍走原有外部浏览器/新标签分流。验证/OAuth 类弹窗不再静默失败。
- 删除密码表单检测脚本的重复注册（`PasswordAutofillCoordinator.install` 已注册同名 document-end 脚本，旧代码又显式添加一次）。

### 验证 / Verification
- 最终候选源码全量 **454 项 XCTest、0 failures，TEST SUCCEEDED**（Debug x86_64，`CODE_SIGNING_ALLOWED=NO`）；新增 9 个用例：循环检测器阈值/窗口滑出/host 隔离/重置（5 例）、CF 守卫 start/end 两版内容与时机分支（2 例）、脚本迁移纯变换与文件级一次性+用户反悔不覆盖（2 例）。
- 守卫 JS 从 Swift 源码实际生成后通过 `node --check` 语法校验，并在 6 组桩 DOM/URL 环境下验证判定：CF 挑战帧、Just a moment 标题、弱标题+CF 元素被正确拦截；普通页面与无 CF 佐证的「正在验证邮箱」类页面正确放行。
- 中英文 Localizable strings `plutil -lint` 通过。

### 限制 / Notes
- 本次真机 sis001.com 端到端复测在屏幕锁定（`CGSSessionScreenIsLocked=True`）环境下无法完成截图/OCR/合成点击，故不宣称本版本已在 PinBar 真机通过 CF 复选框闭环；v0.17.14 的真机 A/B 证据与本次单元/桩环境验证不等同于真机 E2E。Cloudflare 风控与出口 IP 信誉强相关，IP 漂移场景下最可靠的手段仍是重启 App 获得干净挑战状态并由真人点击一次复选框；⌘O 外部浏览器为兜底。
- 按用户明确要求，UA 预设以「与 MenubarX PC 模式完全一致」为准回调到 129 系；这与 v0.17.13「升级到 Chrome/143 主线」方向相反，属产品对齐决策而非疏忽。
- 真实云端模型、真实账号、Excel/Numbers 实际打开、第三方 MCP、人工审批及其他既有待验收范围不因此次发布自动关闭。

## v0.17.14 — 2026-12-26

### 修复 / Fixed
- **PC/桌面模式访问 Cloudflare 验证站点（如 sis001.com）持续卡在「正在验证 / 请验证您是真人」**：桌面档持久化的伪装 Chrome UA（`pinbar.userAgent` 优先级高于代码默认值）与真实 WebKit 引擎指纹不自洽——缺少 `navigator.userAgentData`、`window.chrome` 等 Chrome 特征，Cloudflare Turnstile 在该 UA 下即使真人点击复选框也会重置挑战。同机 A/B/A 实测：切回原生 Safari UA 后同一真人点击流程一次通过，而伪装 Chrome/129 UA 下点击后 `cf_chl_rc_ni` 挑战令牌被重写、复选框复位。
- 新增 `ChallengeRecovery` 只读探测与保守识别：页面加载完成 6 秒后采集标题、正文摘录与 Cloudflare/Turnstile 元素信号，标题或话术命中验证文案且必须有 Cloudflare 佐证（`cloudflare`/`turnstile`/`cf-chl`/`challenges.cloudflare.com` 或挑战表单元素）才判定为挑战页，避免普通登录页的泛化「请验证您是真人」误触发。探测 JS 仅读取 DOM，不含任何 `.click()`、表单提交或跳转副作用（有测试守护）。
- **每 host 至多一次的单向自愈状态机**：确认挑战且当前 UA 为伪装档时，通过既有 `SiteOverrides.useSafariUA(host:)` 持久化该 host 的原生 Safari UA，应用站点覆盖并以当前 URL 重建 WebView，随后不再自动切回（杜绝历史上的 UA 乒乓）；重建后若仍是挑战页，只弹 toast 引导用户手动点击「验证您是真人」复选框，不自动点击跨源 Turnstile。已是原生 UA 或已恢复过的 host 仅给出一次点击引导。切换 host、空 host、非挑战页均不消耗恢复机会。
- 新增中英文案 `challenge.switched_to_safari` / `challenge.guidance_click_checkbox`。

### 验证 / Verification
- 最终候选源码全量 **445 项 XCTest、0 failures，TEST SUCCEEDED**（Debug x86_64，`CODE_SIGNING_ALLOWED=NO`），其中新增 `ChallengeRecoveryTests` 15 例：中英文挑战页识别、Turnstile 元素+话术组合、4 个真阴性（普通论坛、无 CF 佐证的泛化文案、仅 cloudflareinsights beacon、空信号）、状态机单向切换/仅引导/不消耗机会/host 独立与大小写归一/reset，以及探测脚本无点击提交副作用。
- 真机 Debug 构建观察到对 `sis001.com` 两次自动写入 `forcesSafariUA=true` 站点覆盖并带当前 URL 重建 WebView；06:45 重建后 Cookies 重写，`cf_chl_rc_ni` 挑战令牌消失，仅剩论坛会话与 `cf_clearance`。
- 同机同代理（出口 `64.120.94.207`，CF colo=SIN）A/B/A 对照：伪装 Chrome/129 UA 下 OCR 定位并以 CGEvent 真人坐标点击复选框后挑战被重置、78 秒仍卡住；原生 Safari UA 覆盖状态下同一流程通过并进入年龄警告/论坛页。

### 限制 / Notes
- 本次未在全新干净会话上跑满「全自动点击复选框→进入论坛列表」的无人值守闭环：合成点击期间用户正在前台使用机器、PinBar 面板位于其他 Space 且失焦自动关闭，GUI 自动化复测不可观察；因此产品行为是「自动切 Safari UA + 引导真人点一次复选框」，不宣称无人值守自动通过。
- Cloudflare 风控与 IP 信誉强相关，高风险 IP / 被污染会话下切换 UA 后仍可能要求额外验证或失败；如仍无法通过，可用菜单「在外部浏览器打开」（⌘O）兜底，同机 Edge/Chrome/MenubarX 可作为对照。
- 网络层 `BotChallengeBypass` 的 ignore-previous-rules 代理放行职责不变；系统/显式代理重建（`ProxyConfiguration(allowFailover:false)`）经 A/B/A 证明非本次主因，本版本不捆绑修改代理逻辑。
- 真实云端模型、真实账号、Excel/Numbers 实际打开、第三方 MCP、人工审批及其他既有待验收范围不因此次发布自动关闭。

## v0.17.13 — 2026-12-25

### 改进 / Changed
- **桌面设备档 UA 版本升级**：Chrome·macOS/Windows/Linux、Edge、Android·Chrome 档从 Chrome/129（2024 年版本）升级到 Chrome/143 当前主线版本，消除「过旧浏览器版本」这一 Cloudflare 等风控的客观风险信号；Edge 同步为 Edg/143。

### 说明 / Notes
- 本版本附带 8 轮独立探针对 Cloudflare Managed Challenge 的实测证据（见 `debug-cf-pc-challenge-spin.md`）：v0.17.12 的 platform 对齐修复已确认生效（挑战页实测 `navigator.platform=Win32`），但 CF 对桌面 UA 下发更高等级挑战，JS 层指纹补齐（vendor/plugins/chrome/UA 版本/userAgentData）均不能把桌面档变为免交互通过；iPhone UA（移动档）在 IP 信誉尚可时免交互通过。**IP 信誉跨档共享**：桌面档反复失败会拖累移动档，换网络（手机热点）或冷却 30–60 分钟后再试最有效。

### 验证 / Verification
- 最终候选源码全量 **430 项 XCTest、0 failures，TEST SUCCEEDED**；中英文 Localizable strings 语法检查通过。
- UA 升级后平台对齐注入/清理、UA→platform 映射回归测试通过。
- 真实站点端到端验证受探针实验导致的 IP 信誉污染限制未执行；建议换网络后按上述说明实测。

## v0.17.12 — 2026-12-25

### 修复 / Fixed
- **桌面设备档下 Cloudflare 验证永久转圈**：Chrome·Windows / Chrome·Linux 档只改写了 UA，而 macOS WebKit 真实的 `navigator.platform` 恒为 `MacIntel`，「Windows UA + MacIntel」矛盾组合被 Cloudflare Turnstile 等风控判为环境异常，挑战页一直停在「正在验证…」。现按有效 UA 对齐平台标识（Windows→`Win32`、Linux→`Linux x86_64`），仅覆写 `platform` 一个属性使指纹自洽，不触碰 `screen/outer` 等真实特征；主帧与子帧同时注入（Turnstile 运行在跨源 iframe 中）。Mac 档 UA 与真实平台一致，不注入；移动档校验已通过，行为零改动。此前 v0.6.5 的验证修复（`f741b59`）只覆盖了移动档分支，桌面档是遗漏面。
- 切换设备档位时平台脚本随 WebView 重建自动清理，不会残留到其他档位。

### 验证 / Verification
- 最终候选源码全量 **430 项 XCTest、0 failures，TEST SUCCEEDED**。
- 新增回归测试：真实 WKWebView 执行平台脚本断言 `navigator.platform === "Win32"`；Chrome·Windows 档注入恰好一条子帧生效的 Win32 脚本且切到 Chrome·macOS 后清除；UA→platform 映射边界（Windows/Linux/Mac/iPhone/空值）。
- 本修复针对 Cloudflare Turnstile 的指纹一致性；未用真实账号完成 sis001.com 等特定站点的端到端验证，真实站点效果以实际访问为准。真实云端模型、Excel/Numbers、第三方 MCP、人工审批及其他既有待验收范围不因此次发布自动关闭。

## v0.17.11 — 2026-12-25

### 修复 / Fixed
- **AI 悬浮助手按钮按压反馈失效**：原实现复用的按压缩放 API 在 0.15s 后自动回弹，按住期间视觉上始终看不到反馈。改为 mouseDown→mouseUp 显式按压状态机（0.96 缩放持续保持），拖动离开边界或进入 pan 时恢复；键盘空格/回车触发瞬态反馈。单击打开、拖动定位、键盘打开行为不变。
- **AI 输入弹层（模型/技能）方向与裁切**：统一向上弹出（`.minY`），不再依赖 anchor 的 `isFlipped` 判断（助手窗口部分视图链可能落到 `.maxY` 导致向下展开）；高度按整行对齐（`floor(上方空间/行高)`），屏幕上方只剩不足整行空间时不再出现首尾条目被裁掉一块。

### 验证 / Verification
- 最终候选源码全量 **427 项 XCTest、0 failures，TEST SUCCEEDED**；新增真实 WKWebView 弹层几何、整行高度截断、按压状态恢复回归测试。
- 注：该版本的 tag CI 因 CHANGELOG 缺失 `## v0.17.11` 小节在 release notes 提取步骤失败，未产出 DMG；上述修复已全部包含在 v0.17.12 中，本小节为事后补记。

## v0.17.10 — 2026-12-18

### 改进 / Changed
- **锁定时仍可浏览密码列表**：名称、账号和网站在锁定状态下继续显示并可搜索；查看、复制或编辑密码与备注，以及新增、删除、导入和导出仍需解锁。解锁、恢复密钥和高级安全设置改为列表上方的内联操作与弹层，减少重复页面和层级。
- 密码库文件新增明确的条目目录，保存名称、账号和网站等锁定展示所需元数据；密码与备注仍保持加密。新增、更新、删除、浏览器导入及失败回滚会同步目录；旧版密码库首次成功解锁后自动迁移。
- **确认后可在锁定状态填充网页**：安装或升级后首次成功解锁会准备独立的本机 Keychain 填充密钥。填充时只临时解密所选条目并复核当前网站 origin，不恢复全部条目或解除密码库锁定；仍需匹配账号、有效授权和用户确认，不会自动提交登录。缺少填充密钥时会引导先解锁一次。
- 锁定时仍不处理网页密码保存信息或自动保存新账号；中英文密码与帮助中心文案同步说明上述边界。

### 验证 / Verification
- 最终候选源码全量 **425 项 XCTest、0 failures，TEST SUCCEEDED**；中英文 Localizable、Passwords、HelpCenter strings 语法检查及 `git diff --check` 通过。
- 新增目录持久化、增删改与导入回滚、旧库迁移、锁定单条目解密、站点不匹配、填充密钥缺失和密码设置搜索/解锁流程回归测试；覆盖锁定时不加载全部密码、不改变锁定状态。
- 自动化测试使用临时密码库和模拟 Keychain，不代表已使用真实密码库、真实 Keychain、真实账号或网站完成端到端验收；真实云端模型、Excel/Numbers、第三方 MCP、人工审批及其他既有待验收范围不因此次发布自动关闭。

## v0.17.9 — 2026-12-18

### 修复 / Fixed
- 修复 AI 助手没有历史会话或未选中会话时，建议词和输入框已有内容，但发送按钮禁用、回车无响应的问题。现在首次发送会自动创建、选中并保存会话；已有会话、流式请求、删除进行中和未配置模型服务时的保护保持不变。

### 验证 / Verification
- 最终候选源码全量 **420 项 XCTest、0 failures，TEST SUCCEEDED**；中英文 Localizable strings 语法检查和 `git diff --check` 通过。
- 新增隔离的 AppKit 回归测试，使用临时配置/会话目录与模拟流式响应，验证无预先会话时点击建议词后发送按钮可用，点击发送会创建会话、保存用户与助手消息并清空输入框。修复前该用例实测发送按钮禁用且 `currentConversationID == nil`。
- 模拟响应只验证本地发送与持久化链路，不代表真实云端模型成功；本次未执行真实账号/外部网站任务、Excel/Numbers、第三方 MCP 或人工审批验收，相关既有待验收范围不因此次发布自动关闭。

## v0.17.8 — 2026-12-18

### 修复 / Fixed
- 设置中心功能导航栏的展开/收起按钮移至左下角版本行右侧；收起后隐藏应用图标、名称和版本信息，按钮在 64pt 窄栏底部居中。
- 修复隐藏品牌文字的宽度约束仍参与布局、挤压底部按钮并产生 Auto Layout 冲突的问题。侧栏宽度继续在 204pt 与 64pt 间切换，设置窗口整体宽度、搜索入口、`Cmd+B` 快捷键及折叠状态记忆保持不变。

### 验证 / Verification
- 最终候选源码全量 **419 项 XCTest、0 failures，TEST SUCCEEDED**；中英文 Localizable strings 语法检查和 `git diff --check` 通过。
- 侧栏回归测试通过真实按钮点击完成 204 → 64 → 204pt 切换，并验证按钮位于侧栏底部、展开/收起位置、命中区域、搜索框与分组标题恢复，以及窗口宽度不变。
- 本次为 AppKit 设置窗口交互修复，未执行真实云端模型、真实账号、外部网站任务、Excel/Numbers 或人工审批验收；相关既有待验收范围不因此次发布自动关闭。

## v0.17.7 — 2026-12-18

### 修复 / Fixed
- 修复移动设备模拟下拖动窗口宽度时，页面文字和媒体随窗口同步放大的问题。移除随 `resize` 修改 `document.body.style.zoom` 的逻辑，保留所选设备的 `screen`/`outer` 尺寸模拟；窗口尺寸变化改由网站按实际 CSS 视口响应式重排，避免媒体查询视口与 body 布局宽度不一致。
- 用户显式设置的页面缩放、站点级缩放以及移动 UA 行为保持不变。

### 验证 / Verification
- 最终候选源码全量 **419 项 XCTest、0 failures，TEST SUCCEEDED**。新增真实 WKWebView 回归测试，将窗口从 430pt 拉宽到 1200pt，断言 body zoom 不超过 1.001、body 布局宽度等于实际 `innerWidth`。
- XCTest 不代表真实 X 网站、账号或物理鼠标手感验收；真实云端模型、第三方 MCP、Excel/Numbers、多 Space 和其他既有待验收范围不因本次修复自动关闭。

## v0.17.6 — 2026-12-18

### 修复 / Fixed
- 修复 AI 悬浮按钮点击无按压缩放反馈、无法打开助手的问题。填满按钮的 `NSImageView` 不再参与命中测试，鼠标按下、点击和拖动统一由父视图及手势识别器处理；位置持久化和键盘打开方式保持不变。

### 验证 / Verification
- 全量 **418 项 XCTest、0 failures，TEST SUCCEEDED**。新增真实 AppKit 窗口事件回归测试，确认点击命中父视图且一次按下/抬起只触发一次打开。
- 未进行物理鼠标的人工手感验收；真实云端模型、真实账号与网站、第三方 MCP、Excel/Numbers、多 Space 和其他既有待验收范围不因本次修复自动关闭。

## v0.17.5 — 2026-12-18

### 修复 / Fixed
- 修复移动设备切换到桌面 UA 后，旧 `WKUserScript` 仍在同一 WebView 中执行，导致桌面页面继续应用移动视口、触控模拟或缩放的问题。全局设备切换和本站 UA 变更现在按新配置重建 WebView，避免 document-start 脚本残留。
- 修复设备预设等程序化面板缩放后，popover 箭头与状态栏图标错位。程序化缩放会清除上一次边缘拖拽的定位偏移并重新同步 `positioningRect`；鼠标拖拽及其结束阶段仍保留累计锚点偏移，避免拖动时窗口突然跳动。

### 验证 / Verification
- 全量 **417 项 XCTest、0 failures，TEST SUCCEEDED**；新增设备切换后 WebView 身份与脚本集合回归测试，以及程序化缩放后与关闭重开 popover 窗口位置一致的回归测试。
- 在已登录的真实 X 页面完成一次 iPhone 14 Pro Max → Chrome macOS → iPhone 14 Pro Max 切换：桌面三栏布局恢复；切回移动模式后的窗口 frame 与关闭重开完全一致，截图中箭头与状态栏图标居中对齐。
- 未逐一完成其他网站的实时视觉验收，也未覆盖跨主机导航时站点 UA 覆盖变化的全部生命周期；人工边缘拖拽手感、真实账号完整功能及其他既有待验收项不因此次发布自动关闭。

## v0.17.4 — 2026-12-18

### 修复 / Fixed
- 修复首页分类标题、站点和“添加自定义”按钮在零尺寸首帧上激活 Auto Layout 导致的大量约束冲突；跳过尚未获得宽度时的分类布局，避免约束被系统破坏。
- 修复空标签栏启动时零 frame 与 `NSStackView` 最小宽度约束冲突；修正图标按钮键盘测试中与固有 16×16 尺寸冲突的测试约束。
- 帮助中心补充 v0.17.3 的收藏状态、AI 交互、菜单方向、全局刷新和浏览器密码 CSV 导入说明，并提醒用户安全删除明文导出文件。

### 验证 / Verification
- 修复后全量 **415 项 XCTest、0 failures，TEST SUCCEEDED**；首页专项单次复现的 211 组约束冲突降为 0，最终全量日志未再出现 Auto Layout 冲突。
- Xcode 静态分析无新增报告；源码与安装版 AI 资源校验通过，共 56 个技能，其中 49 个为 experimental。
- 真实浏览器导出 CSV、人工文件选择面板、真实账号与网站、云端模型、第三方 MCP、Excel/Numbers 和多 Space 等既有待验收范围不因本次修复自动关闭。

## v0.17.3 — 2026-12-18

### 新增 / Added
- **浏览器密码 CSV 导入**：密码库解锁后，可在密码设置中选择 Chrome、Edge 或 Firefox 官方导出的 UTF-8 密码 CSV；兼容三类浏览器的常见表头、BOM、引号转义、字段内逗号和换行。导入完成后显示新增、重复和无效记录数量。
- 仅导入具有有效 host 的 `http`/`https` 网址且密码非空的记录，website 规范化为 origin。按 `scheme + host + port + username` 去重，CSV 内重复只保留首条，已有账号密码不会被覆盖；批量写入失败时恢复导入前条目。
- 该入口只解析用户主动选择的导出文件，不直接读取或解密浏览器 Profile、密码数据库或 Keychain。结果提醒导入后安全删除明文 CSV。

### 修复 / Fixed
- 收藏按钮移至 JS 脚本按钮之前；当前网页已收藏或属于首页网址中心内置站点时，星形按钮变为实心高亮，并显示“已在首页收藏”。状态匹配忽略协议、路径、query、fragment 和 `www.`，仅用于展示，不改变原有书签 URL 去重与打开逻辑。
- AI 悬浮按钮在鼠标按下和键盘打开时增加按压缩放反馈，并遵循减少动态效果设置。
- 修正技能、模型选择弹层相对 flipped 坐标系的弹出边，使其向上展开，并按锚点上方屏幕空间限制高度。
- 密码填充菜单使用 Passwords 文案表，`action.fill` 正确显示中文；指定全局刷新菜单标题由“刷新”改为“刷新全局”。

### 验证 / Verification
- 最终候选源码全量 **415 项 XCTest、0 failures，TEST SUCCEEDED**；新增 CSV 解析、跨浏览器表头、异常行、去重不覆盖、写入失败回滚、收藏顺序与首页站点匹配回归测试。
- 中英文 Localizable、Passwords strings 语法检查及 `git diff --check` 通过；已核对收藏工具栏和密码设置测试渲染快照。
- 尚未使用真实浏览器导出文件、真实账户密码库或人工文件选择面板完成端到端验收；真实模型请求、真实网站及其他既有待验收项不因本次测试自动关闭。

## v0.17.2 — 2026-12-17

### 修复 / Fixed
- **AI 工具窗口关闭路径**：Recipe 管理、知识库与记忆、模型路由页增加固定可见的关闭/取消按钮和 Escape；统一 sheet 与独立窗口的关闭行为，Recipe 编辑器补齐 Escape。
- **技能与模型选择器**：修复技能存储未显式扫描时列表为空的问题；技能显示名称与用途说明，模型显示模型名和 Profile 名称，空列表提供设置引导。弹层在输入框上方展开，使用双行条目、48pt 行高、至少一行高度及 380pt 最大高度，并适配屏幕剩余空间。
- **网页 AI 悬浮窗选择能力**：输入区新增技能和模型选择；技能会在后续请求中激活并注入 prompt，模型选择切换 App 的默认 Profile，不是每个悬浮窗独立模型。
- **收藏当前网页**：底部刷新按钮后新增星形收藏按钮，将当前页面加入当前空间的“自定义”分类；相同 URL 去重，无有效 URL 时禁用。
- **密码管理器设置**：删除重复的内部“密码管理器”标题；明确“允许网页保存提示”是保存处理总开关且不影响手动填充，“自动保存”仅在密码库解锁、总开关开启并检测到登录提交时保存新账号。锁定时不保存，已有同站同账号密码不静默覆盖，填充后不自动提交登录。
- **帮助中心**：主题增至 19 个，新增密码管理器、本地知识/访问记录/长期记忆，并更新收藏、AI 模型与预算、浏览器 Agent、命令隔离、MCP resources/prompts、隐私边界及版本摘要；技能章节列出全部 56 个内置技能及用途，明确 49 个实验技能尚未全部通过真实任务验收。

### 验证 / Verification
- 最终候选源码全量 **406 项 XCTest、0 failures，TEST SUCCEEDED**；新增技能首次扫描和收藏按钮顺序/事件回归测试，密码设置测试增加单一标题断言。
- 中英文 Assistant、Passwords、HelpCenter 文案 key 数量与顺序一致，strings 语法检查和 `git diff --check` 通过；已检查工具栏、密码设置和帮助中心测试渲染快照。
- 真实悬浮窗弹出方向与滚动、技能实际注入、模型请求切换、收藏后的首页结果、解锁状态下长文案布局、帮助中心搜索及中英文显示仍需人工 UI 验收。自动化测试不代表真实云端模型、真实网站或第三方 MCP 已通过。

## v0.17.1 — 2026-12-17

### 修复 / Fixed
- **表格导出重复表头**：网页提取结果的 `rows` 现在排除已单独保存为 `headers` 的表头行，CSV/XLSX 不再出现两行相同表头；仅有表头的表格仍会保留。真实 WKWebView fixture 已补充 data-only rows 断言。

## v0.17.0 — 2026-12-17

### 新增 / Added
- **本地语义混合检索**：显式启用后使用 NaturalLanguage 中文句向量与词法结果做 RRF 融合；向量按内容、模型和维度复用，更新、删除和清空同步失效，不发送外部 Embedding 请求。
- **手动加密知识同步**：可导出/导入包含已保存网页与长期记忆的加密文件，使用 PBKDF2-HMAC-SHA256 与 AES-256-GCM；按 `updatedAt` 合并，保留删除墓碑，同时间冲突生成稳定副本。不是 iCloud/CloudKit 自动同步，也不包含密码、会话、书签、下载、对话、Recipe 或设置。
- **命令工作区隔离**：生产 Agent 的 `run_command` 默认使用 `sandbox-exec` 窄边界，默认拒绝网络，仅开放工作区读写和有限系统路径；可在工作目录卡中显式关闭，关闭时显示风险确认。该隔离不覆盖整个 App、文件工具、MCP、WKWebView 或密码库。
- **受限续跑与定时复核**：任务记录增加脱敏工作目录；恢复前核对目录，危险目标或不安全的目标覆盖不会回退到旧目标。定时功能只提供到点人工复核提醒，不自动执行或审批。
- **MCP resources/prompts**：新增四个只读入口、服务器内本地分页 `offset`、严格参数校验和完整审批参数摘要；沿用服务器游标拉取完整元数据，read/get 每次调用均需审批。未实现 sampling、服务端反向请求、资源模板或订阅。
- **评测与网页提取**：任务语料扩至 24 项并区分云端探针、本地 fixture、XCTest、真实网站和人工审批通道；修复可见正文提取时敏感输入当前值可能泄漏的问题。

### 验证 / Verification
- 最终候选源码全量 **401 项 XCTest、0 failures，TEST SUCCEEDED**；另验证真实本地 TCP loopback 监听器在隔离模式下无法联网、兼容模式可访问。
- 真实云端 run `20261217-140529`：17 个规划/安全探针成功、0 请求失败，另 7 项由本地 XCTest 通道覆盖；这些不是真实浏览器端到端成功率。
- Microsoft Excel 16.114 已实际打开并视觉核对一个临时 XLSX；Numbers、完整逐格自动断言和复杂格式仍未验收。

### 限制 / Limitations
- 真实公开网站、登录态、复杂跨标签/iframe/Shadow DOM、验证码、支付/发送/授权和人工审批尚未系统验收；49 个 experimental 技能未因本次发布自动转正。
- 知识同步的两个 JSON store 不是跨文件系统事务；磁盘写入阶段发生 I/O 失败时仍可能出现部分合并。
- 未恢复完整执行图、页面/DOM、标签、表单或外部事务；不提供任意时间旅行、无人值守定时写入或通用外部动作撤销。

## v0.16.1 — 2026-12-17

### 修复 / Fixes
- 云端任务探针增加每项 45 秒请求超时、任务级开始/结束日志和 HTTP 失败进度，避免后台无输出等待；仍不保存模型回答正文或密钥。
- v0.16.0 tag 保持不动，以 v0.16.1 作为完整修正发布。

## v0.16.0 — 2026-12-17

### 新增 / Added
- **密码自动保存开关**：默认关闭；密码库解锁且启用填充时可自动保存新账号。已有账号的密码变更不静默覆盖，仍走人工确认；锁定状态不保存。
- **保存网页正文到本地知识**：用户明确确认后保存标题、去查询参数/片段 URL 和最多 48 KB 正文，执行秘密样式遮盖；同一 URL 重复保存更新同一条目。
- **跨空间知识检索**：知识工具新增仅在用户明确要求时使用的 `all_spaces` 参数，结果标注空间 ID；默认仍只搜当前空间，不跨空间修改或删除。
- **真实云端任务探针执行器**：覆盖 18 项语料的云端规划/安全响应，分别记录 cloud probe、浏览器 E2E、人工审批和本地预算状态；不保存模型回答正文或密钥。Keychain 授权等待 8 秒后明确 blocked，避免后台无限挂起。
- **模型费用估算**：可按 Profile 填写每百万 token 输入/输出单价和费用上限；仅依据供应商返回 usage 估算，不内置价格，不替代账单。
- **截图优化与 Anthropic 视觉格式**：最长边 1600 像素、JPEG 压缩；支持 OpenAI-compatible data URL 与 Anthropic base64 image block，仍需模型本身支持视觉。
- **跨标签快照/动作**：指定其他标签时先显式切换并等待 WebView 恢复，再校验标签和页面；隐藏标签的只读缓存语义不变。

### 验证 / Verification
- 新增密码自动保存、网页正文持久化、云端评测分类与脱敏、费用存储、截图尺寸和 Anthropic 图片编码测试。
- 真实云端模型评测结果单独记录；Keychain 未授权时不产生模型请求，也不计为模型成功或失败。
- 真实网站登录态、支付/发送/授权、Excel/Numbers、跨标签复杂页面和人工审批仍需外部验收。

## v0.15.1 — 2026-12-17

### 修复 / Fixes
- 修复 Recipe 回放按钮因遍历 `windowController` 而找不到共享助手窗口的问题，改用 `AIAssistantWindowController.shared`。
- 回放域名限制扩展到任务期间新建的 WebView；`window.open` 在受限任务中强制面板内打开，不移交外部浏览器。
- 下载导航先经过域名白名单；保存 Recipe 前校验必填步骤、过滤空白域名/工具项，并在编辑器内显示错误。
- 已删除的路由 Profile 自动回退默认模型，避免任务无法启动；调整路由窗口高度。
- v0.15.0 tag 保持不动，以 v0.15.1 作为完整修正发布。

## v0.15.0 — 2026-12-17

### 新增 / Added
- **任务 Recipe**：可新建、保存、删除和回放只含目标、步骤说明、域名/工具白名单及验证条件的工作流。Recipe 不保存表单值、Cookie、页面正文或秘密；回放是新任务，旧审批不复用。
- **执行层约束**：白名单同时作用于模型可见工具、编排器实际调用和浏览器工具；域名检查覆盖页面读取、快照、动作和主框架导航。受限回放禁用无法预知目标的前进/后退，任务结束清除临时作用域。
- **脱敏检查点**：工具完成后记录工具名、结果、轮次和时间，不记录参数、填写值或输出正文；可在 Recipe 窗口查看最近记录。
- **任务预算**：每轮模型请求前检查轮数、运行时间和真实返回的 token 用量，达到上限后停止后续请求。费用上限仅在提供明确单价时估算，不内置或虚构模型价格。
- **模型路由**：可把提取/分类、规划/研究/代码和截图任务映射到已有模型 Profile；未配置时回退当前模型。分类为本地关键词规则，不会额外调用云端分类器。
- **页面截图理解**：用户可主动截取当前 WebView，预览并确认后作为一次性 OpenAI-compatible `image_url` 请求附件；图片不写入会话历史，后续工具轮次不重复发送。Anthropic 图片格式未适配，会明确报错而非静默忽略。

### 验证 / Verification
- 新增域名/工具作用域、导航校验、Recipe 持久化与秘密拒绝、检查点、预算、路由、图片不落盘和请求编码测试。
- 脚本化模型仅用于验证编排和协议，不计作真实云端模型或真实网站任务成功率。
- 未实现通用任务状态快照、任意撤销、跨标签恢复、向量检索和无人值守定时执行；已执行的外部动作不能由“删除检查点”撤销。

## v0.14.1 — 2026-12-17

### 修复 / Fixes
- 补齐 v0.14.0 提交遗漏的普通助手知识/记忆上下文接入及中英文案；v0.14.0 tag 保持不动，以 v0.14.1 作为完整可构建发布。

## v0.14.0 — 2026-12-17

### 新增 / Added
- **本地知识索引**：可检索书签、下载元数据和主动开启的访问记录；会话摘录索引默认关闭。支持来源/时间过滤、清空与按空间持久化，中文查询使用二元分词，不依赖云端 Embedding。
- **记忆中心**：可显式添加、逐条删除和清空长期偏好；疑似密码、API Key、验证码或 Bearer Token 的内容会被拒绝。模型调用 `memory_add` 必须经用户批准，网页和历史内容不能自动成为记忆。
- **知识工具**：Agent 新增 `knowledge_search`、`memory_list`、`memory_add`；普通助手只在明确的“我的书签/以前看过/历史记录”等召回意图下查询本地索引，记忆作为偏好注入但不授予权限。
- **隐私控制**：访问记录默认关闭，支持域名排除和一键清空；URL 不保存查询参数。知识设置明确提示：使用云端模型时，命中的片段和记忆会进入请求上下文。
- **MCP 风险审批**：外部工具按名称和描述分级；未知工具及写入、发送、执行、支付、授权类调用逐次审批，明确只读且描述无高危含义的工具可免审批。
- **技能依赖门控**：技能索引声明所需能力及不可用依赖，避免把工作流文档伪装成已经具备的产品功能。

### 验证 / Verification
- 新增中文检索、来源/时间过滤、持久化与删除、记忆 CRUD/秘密拒绝、召回意图和 MCP 风险策略测试。
- 本版本不包含自动网页正文归档、向量数据库、跨设备知识同步或云端 Embedding；这些不在已完成范围内。

## v0.13.0 — 2026-12-17

### 新增 / Added
- **受控网页动作**：Agent 新增 `browser_snapshot` 与 `browser_act`，支持标签/导航、滚动、等待、点击、填写草稿和选择。模型只能调用结构化动作，不能提交任意 JavaScript。
- **快照与失效保护**：交互元素使用短期句柄，绑定标签、URL、导航版本和快照令牌；页面变化后必须重新快照。
- **一次性动作授权**：导航、点击、填写和选择均需用户逐次批准；授权指纹绑定站点、目标、URL、快照及填写值 SHA-256，执行后立即失效。滚动/等待可直接执行。
- **敏感与高危保护**：密码、验证码、支付、身份字段禁止自动操作；发送、下单、删除、授权等目标显示高危警告；人机验证要求用户接管。表单仅预填，不提供模型提交按钮的豁免通道。
- **操作审计**：AI 设置页可查看和清除最近的批准、拒绝、失败与阻断记录；不记录填写值、密码、Cookie、页面正文或 URL 查询参数。

### 验证 / Verification
- 新增动作风险分级、URL 协议、大小限制、授权指纹和审计隐私测试；真实 WKWebView 动作与过期句柄测试。
- 真实网站任务成功率、云端模型工具选择率、跨站导航与登录态场景仍需人工基准，不宣称已实现无人值守执行。

## v0.12.0 — 2026-12-17

### 产品方向 / Direction
- AI 从“CLI 审计目录 + 文件/Shell Agent”转向**浏览器任务 Agent + 个人知识助手**。移除 CLI-Anything 的 107 条目、随包 harness、设置入口、专用运行器与测试；通用 Agent 的文件和命令工具及审批保留。

### 新增 / Added
- **浏览器只读上下文**：悬浮助手和 Agent 可按任务读取当前 HTTP(S) 页面的标题、选中文字、可见正文、链接与表格；Agent 新增标签列表和页面读取工具。后台标签仅使用最近的内存缓存并标记可能过期，不通过读取操作突然切换标签。
- **隐私与提示注入防护**：移除发给模型的 URL 查询参数和锚点，限制正文/表格/链接大小，遮盖密码、验证码、API Key 等样式文本；网页内容以不可信数据包裹，不能扩展权限或触发未授权动作。
- **原生表格导出**：当前网页检测到的表格可直接在本地保存为 CSV 或 XLSX，不经过模型改写。
- **Skills 自动发现**：Agent 系统提示按任务注入相关技能索引，正文通过 `activate_skill` 按需加载，不再只依赖手动选择。
- **56 个内置技能目录**：在原有 7 个之外新增 49 个原创中文工作流，覆盖研究、办公、数据、写作、开发、个人知识、创作和安全。新增项标记为实验性并声明工具依赖；这不是 56 个已通过真实任务验证的自动化能力。
- **任务评测底座**：新增 18 项阶段任务语料和本地指标存储，区分规则检查、人工成功、接管次数、工具失败、轮数、token、成本与延迟；不保存网页正文或模型回答。
- 未设置 Agent 工作目录时使用当前空间的 `AIWorkspace`，纯浏览器任务不再被“先选目录”阻断。

### 验证 / Verification
- 真实 WKWebView 测试覆盖 DOM 正文/表格提取和密码、卡号字段隔离；另有秘密遮盖、UTF-8 截断、不可信页面提示、CSV/XLSX、技能 Bundle 解析与指标持久化测试。
- 全量测试与发布数据以最终验收报告为准：`docs/ai-upgrade/ROADMAP-ACCEPTANCE.md`。
- 真实云端模型任务成功率、真实多标签网站、Excel/Numbers 实际打开、真实网站提示注入和人工接管仍需发布前/发布后抽样，不以脚本化模型响应冒充。

### 安全与限制 / Security & Limitations
- 本版本只提供浏览器**读取**，尚不支持 Agent 点击、输入、提交或导航；这些属于 v0.13 的受控动作层。
- 依赖 `local.index` 的历史、收藏问答等技能在 v0.14 本地知识索引完成前仅为实验性工作流说明，不代表对应产品能力已上线。
- CI 包仍为 ad-hoc 签名、未公证。

## v0.11.5 — 2026-12-16

### 修复 / Fixed
- **修复开启 Touch ID 解锁时报钥匙串 `-34018`。** 不再在 ad-hoc / 无 provisioning 签名下创建带 `SecAccessControl(.userPresence)` 的 Keychain 项；改为先由 `LAContext` 完成 Touch ID 或设备密码认证，再读取仅限本机、设备解锁后可访问的随机 vault key 包装项。主密码、恢复密钥、密码库密文和自动锁定逻辑不变。
- **修复首页背景图片/壁纸设置容易丢失。** 自定义图片改用唯一文件名导入，不再因重复选择同扩展名图片覆盖旧文件；清除背景只解除偏好引用，不立即删除图片。导入后校验图片可读取，失败时显示明确错误。
- **阻止 UI 测试清除真实用户的外观与背景偏好。** 相关测试现在保存并恢复完整偏好域，避免测试宿主与安装版共用 bundle 域时重置壁纸。
- **CLI 启用来源更明确。** 有内置执行候选时，“启用”使用 App 内副本；只有显式“选择本机可执行文件”后才使用用户指定的外部程序。
- **CLI 管理器无选中项时不再显示空白色块按钮。** 单项操作仅在选中有效条目后显示。

### 新增 / Added
- 设置中心新增独立“下载管理”页，完整复用下载进度、取消、重试、打开、移除和清空历史能力；“功能”页原入口可直接跳转，状态栏独立下载窗口保留。
- CLI 管理器支持多选、全选/取消全选，以及批量启用、停用、从列表移除。所有审计条目（包括禁止执行项）均可从“我的 CLI 列表”移除，并可通过“显示已移除”恢复；移除不会删除 App 包内审计资源或可执行文件，也不会改变禁止执行与再分发策略。

### 验证 / Verification
- 密码库与首页背景定向套件 22 项通过；CLI 管理器与执行器定向套件 27 项通过；设置搜索、下载页、窗口几何与无障碍定向套件通过。
- 全量 **330 项 XCTest，0 failures，TEST SUCCEEDED**（串行执行）。
- Keychain 独立探针验证：普通设备本地项在 ad-hoc 环境可创建，带 `.userPresence` 访问控制项返回 `-34018`；未读取或修改真实密码库条目。
- 真实 Touch ID 指纹认证、云端模型自主选择 CLI、跨设备备份中的自定义壁纸不在自动化验证范围内。

### 发布与合规 / Release & Compliance
- CI 包预计仍为 **ad-hoc 签名、未 Developer ID 签名、未公证**。Touch ID 修复不依赖新的 Keychain entitlement，但重装或更换签名身份后仍可能无法读取此前的普通 Keychain 包装项；此时可用主密码解锁并重新开启 Touch ID。
- CLI 的“移除”仅影响本机管理列表和授权状态，不删除 App 内 catalog、审计记录或固定资源；107 项仍全部 `releaseAllowed=false`，禁止项仍不可启用或注册。批量启用不绕过风险审批。

## v0.11.4 — 2026-12-16

### 修复 / Fixed
- CLI 实验访问管理器新增明确的“关闭 / Close”按钮，同时支持以 attached sheet 和独立窗口展示；关闭不会改变总开关、单项授权或外部程序路径。
- 补充关闭按钮的 accessibility identifier、中英文案和 attached-sheet 生命周期测试。

### 验证 / Verification
- 关闭按钮及管理器 4 项定向测试通过；最终本地全量 **322 项 XCTest、0 failures，TEST SUCCEEDED**。CI universal Release 与 DMG 校验以 Release 资产及后续核验为准。
- 本版本不改变 0.11.3 的 CLI 授权、密码库、工作区、WebDAV 或内容规则修复。

### 发布与合规 / Release & Compliance
- CI 包仍为 **ad-hoc 签名、未 Developer ID 签名、未公证**。
- 107 个 CLI 审计条目仍全部 `releaseAllowed=false`；本机启用不改变许可证、SBOM、发布或再分发结论。

## v0.11.3 — 2026-12-16

### 修复 / Fixed
- **修复内置及追加域名豁免后的内容规则 JSON 非法转义。** `BotChallengeBypass` 现在正确编码正则中的反斜杠；此前 `\.` 被手工拼接成非法 JSON，会使整份内置、订阅、用户或隐私规则列表编译失败（`WKErrorDomain 6`）。新增真实生产 JSON 解析、豁免保留及 WebKit 编译验证。
- **关闭 CLI 审批等待期间的撤销竞态。** 审批通过后、进程启动前再次校验总开关、单项授权、排除状态和授权 revision；撤销后重新启用或替换外部程序路径不会让旧审批复活。
- **密码库写盘失败时回滚内存状态。** 新增、修改、删除及覆盖恢复失败会恢复原 `entries`/`vaultFile`，避免界面显示未保存的删除或修改，也避免后续保存把失败变更整体落盘。
- **工作区索引损坏时禁止覆盖。** 读取或 JSON 解码失败不再被当作空列表；创建、重命名和删除会被阻止，设置页显示原因并提供“重新读取索引”。
- **WebDAV 当前 manifest 删除增加强 ETag `If-Match`。** 若其他设备在读取后更新指针，DELETE 返回 412 时中止并保留 archive，不再无条件删除当前 manifest。
- CLI 管理器支持在搜索框按 Down Arrow 进入结果表；补充搜索、排除原因和启用按钮的 accessibility identifier。

### 验证 / Verification
- 最终本地全量 **321 项 XCTest、0 failures，TEST SUCCEEDED**；日志未再出现 `pinbar_builtin_min` 规则编译失败。CI universal Release 与 DMG 校验结果以本版本 Release 资产和后续核验为准。
- 使用 scripted OpenAI-compatible 模型响应完成真实 `AgentOrchestrator` 链路：工具定义 → tool_call 参数解析 → 单项授权 → 一次性审批 → `/bin/echo` → 结果按 `tool_call_id` 回传第二轮模型。该测试证明运行时协议链路，不证明云端模型会自主选择某个 CLI。
- 独立只读 Review 发现的问题已修复并复核主要路径；历史版本删除在“另一设备先把当前 manifest 回滚指向该旧 archive”的窄竞态仍需后续处理，不宣称所有远端并发场景已穷尽。

### 发布与合规 / Release & Compliance
- 本版本 CI 包仍为 **ad-hoc 签名、未 Developer ID 签名、未公证**；Gatekeeper 可能拒绝直接运行。
- 107 个 CLI 审计条目仍全部 `releaseAllowed=false`；6 项商业/专有排除不进入资源或 AI 注册。本机单项启用不改变许可证、SBOM、发布或再分发结论，依赖许可证与 SBOM 缺口仍未闭环。
- 排除约束针对目录条目接入、随包与注册；不能把路径/文件名黑名单宣称为对复制、改名后的专有程序或通用 shell 的绝对执行封锁。

## v0.11.2 — 2026-12-16

### 修复 / Fixed
- 修复 GitHub Actions 从 `project.yml` 重新生成工程时，将 14 个 CLI harness 的同名 Python 文件扁平拷贝到 `Contents/Resources` 所导致的 duplicate output / exit code 65。
- `Resources/CLIAnything` 现在以 folder reference 保留完整目录层级，与运行时 `Contents/Resources/CLIAnything` 定位一致；本地已验证 arm64+x86_64 universal Release 构建、ad-hoc 签名及全部 14 个 `appBundlePath` 资源存在。
- 本版本不改变 CLI 默认禁用、逐项启用、审批、许可证或再分发策略。107 项仍全部 `releaseAllowed=false`，公开 CI 包仍为 ad-hoc 签名且未公证。

## v0.11.1 — 2026-12-16

### 新增 / Added
- **CLI 改为“目录全量审计、条目默认禁用、逐项确认后本机实验执行”。** AI 设置新增单项管理器，可搜索 107 个审计条目、查看内置执行候选与排除原因，并单独启用或撤销；总开关不会自动启用任何工具。
- **支持显式选择用户自行安装的外部 CLI 可执行文件。** PinBar 不自动下载、安装或执行第三方安装脚本；外部程序始终按高风险、可能联网处理，每次执行仍需审批。
- 注册和每次执行前都会复查总开关、单项授权、商业/专有排除及可执行路径。启用只影响本机 AI 注册，不修改 `releaseAllowed`、来源准入、许可证、SBOM 或再分发结论。

### 验证 / Verification
- 新增默认关闭、单项隔离、总开关/撤销即时生效、排除项无法通过偏好或路径绕过、外部程序执行等回归；全量 308 项 XCTest、0 failures。
- 静态审计门禁、App 内 14 个固定包清单及中英文 strings 校验通过。发布与再分发合规审查仍未完成。

## v0.11.0 — 2026-12-16

### 新增 / Added
- **全局密码保险库与网页保存/填充。** 支持主密码解锁、Keychain 保护、自动锁定、密码生成、网站匹配与保存/填充确认；新增密码设置页和中英文案。
- **多空间与工作区。** 新增空间注册、上下文切换、旧数据迁移、空间设置与备份归属隔离。
- **WebDAV 备份与加密保险库。** 支持 WebDAV 列目录、上传/下载、ETag 冲突保护、备份加密、空间删除补偿和下载 Cookie 隔离。
- **CLI-Anything 实验性接入与审计工具。** 固定 107 项审计目录，提供参数数组执行、工作目录限制、权限策略、一次性执行审批和 smoke 记录；6 项商业/专有 CLI 不进入资源或 AI 注册。审计脚本、SBOM 与许可证台账仍属于开发证据，不代表全部条目已获准发布或可使用。

### 修复与界面 / Fixes & UI
- 修复 AI 会话并发覆盖、失败轮次、MCP 退出清理、备份并发、Cookie 匹配、空间隐私披露和检查器可达性等问题。
- 继续统一设置中心、AI 输入卡、技能/MCP/脚本列表、备份与密码页的原生视觉、空态、错误态和键盘操作。
- 补充密码、空间、备份、WebDAV、下载、CLI 与视觉回归测试；本轮验证为 304 项 XCTest、0 failures。

### 合规说明 / Compliance
- CLI 目录仍有来源对应、包级许可证全文、NOTICE、传递依赖、FSL/copyleft 和法务复核事项；未获准的条目不因出现在目录中而自动启用。
- 本版本地构建使用固定 “PinBar Signing” 自签名身份；未做 Developer ID 公证。公开源代码发布与对外分发仍需完成发布合规复核。

## v0.10.0 — 2026-12-14

### 界面与交互 / Interface & Interaction
- **设置中心新增搜索和分组导航。** 11 个设置分栏归入「常用、浏览与自动化、智能能力、支持」，可按名称快速定位；原有分栏、缓存和特殊页面保持不变。
- **统一悬浮对话、独立助手和 Agent 输入卡。** 保留会话持久化、模型／技能切换、流式停止与 Agent 审批操作；修复独立助手空态遮挡、「新建会话」按钮标题和空白区域拦截点击的问题，未配置模型时直接显示设置引导。
- **AI 悬浮按钮支持任意位置拖动。** 位置自动保存并纳入备份，窗口缩放时重新钳制到安全区域；点击、键盘操作、拖动取消和无障碍标签均保留。
- **首页站点去除整块灰色 hover 底和 logo 投影，仅保留轻微放大反馈。** 滚动、分类重建、重排和视图移除时主动清除 hover，修复灰块及放大状态残留。
- **Settings gains search and grouped navigation**, organizing all 11 panes into Common, Browsing & Automation, Intelligence, and Support without changing their existing behavior.
- **Floating chat, the standalone assistant, and Agent share a unified composer.** Conversation persistence, model/skill selection, streaming controls and approvals are preserved; empty-state hit testing, the new-conversation icon and unconfigured-provider guidance are fixed.
- **The AI floating button can now be dragged anywhere.** Its normalized position is persisted, included in backups and clamped after window resizing, while click, keyboard, cancel-drag and accessibility behavior remain intact.
- **Home tiles no longer draw a gray hover background or logo shadow.** Only a subtle scale effect remains, and hover state is reset during scrolling, rebuilding, relayout and view removal to prevent stale gray blocks or enlarged badges.

## v0.9.9 — 2026-12-13

### 性能与修复 / Performance & Fixes
- **修复首次打开首页、添加和删除自定义网址时的秒级卡顿。** 书签变化只增量刷新自定义分区，未变化的站点按 ID 复用；删除后不再重复返回首页、滚顶和重建。分类与 tile 改用轻量手动顺序布局，避免单个分区高度变化触发整棵首页约束求解。
- **首屏仅创建临近可视区域的分类内容，滚动和展开时按需补齐。** favicon 改为后台磁盘解码、内存缓存扩容至 600，并限制全站网络并发、增加失败退避，消除图标请求风暴与重复读盘。
- **统一胶囊按钮的高度、圆角、内边距和状态样式。** 保留既有视觉语言，修复小窗口下按钮挤压和标题不显示的问题。
- **Fixed multi-second stalls when opening the home grid, adding bookmarks and deleting them.** Bookmark changes now update only the custom section and reuse unchanged tiles. Category and tile layout no longer solves the entire home-tree constraint graph. Offscreen sections materialize on demand, favicon disk decoding is asynchronous, and network work is bounded.
- **Unified capsule button geometry and states across Settings, Scripts, Downloads and related windows.**

## v0.9.8 — 2026-12-12

### 界面重设计 / Redesign
- **设置中心四页统一为更克制、清晰的原生视觉。** AI 模型、MCP 服务器、技能与脚本页改用白卡 + 轻阴影，去除灰色描边和胶囊描边按钮；主按钮为 accent 实心、次按钮为灰底、危险操作为淡红底。列表统一为渐变图标、双行信息、来源/传输徽章与 accent 淡底选中态。
- **AI 模型页支持行内星标切换默认服务**，不再需要进入编辑表单修改默认项；MCP 与脚本支持行内开关，技能保留行内启停。
- **脚本页按方案 B 重构**：顶部集中 URL 安装、新建、ZIP 导入、全部更新与删除操作；左侧显示脚本版本/更新时间，右侧将 JS/CSS 编辑器合并为滑块 Tab，并保留匹配规则、运行时机、元数据、多选删除与 ⌘S 保存。
- **AI 助手与 Agent 页重构**：顶部滑块切换对话/Agent，模型名与连接状态常驻；会话行支持 accent 选中态与行内删除；消息使用 AI 渐变头像、用户渐变气泡与弱化时间戳；恢复空会话欢迎建议。Agent 新增工作目录卡片、轮次卡片、工具事件行和审批卡片样式。
- **Redesigned four settings pages with a calmer, clearer native visual language.** AI Providers, MCP Servers, Skills and Scripts now use white cards with soft shadows instead of gray borders and outlined pill buttons; primary actions are solid accent, secondary actions use neutral gray, and destructive actions use a soft red fill. Lists gain gradient icons, two-line metadata, source/transport badges and accent-tinted selection.
- **Set the default AI provider directly from the row star**; MCP servers and scripts gain inline toggles, while skills retain inline enable/disable controls.
- **Rebuilt the Scripts pane around the approved Plan B layout**: URL installation, New, ZIP Import, Update All and Delete are consolidated in the top toolbar; the sidebar shows versions/update times, and the JS/CSS editors share one card under a segmented tab control. Matching rules, run timing, metadata, multi-selection deletion and ⌘S are preserved.
- **Redesigned the AI Assistant and Agent windows**: a top segmented selector, persistent model name and status, accent-selected conversations with inline delete, gradient AI avatars and user bubbles, subtle timestamps, and restored welcome suggestions. Agent gains a working-directory card, round cards, tool event rows and restyled approval cards.

### 性能与修复 / Performance & Fixes
- **根治首次点击菜单栏图标与返回首页的明显卡顿。** 首页分类网格支持脏标记与按需重建，批量构建时统一求解布局，移除逐分区重复布局；背景图与高斯模糊结果按尺寸缓存，返回首页直接复用。
- **AI API Key 增加进程内缓存**，避免每次请求都读取钥匙串；本机改用稳定的自签名代码签名身份，减少重复授权弹窗。
- **消除设置列表整行背景对鼠标点击的拦截**，并修复脚本编辑器初始化、模型名被挤压、发送后欢迎区未及时隐藏及非运行状态显示停止按钮等问题。
- **Fixed the noticeable delay on the first menu-bar click and when returning home.** Home grid sections now rebuild only when dirty, batch construction defers repeated layout solves, and background images plus blurred results are cached by size for immediate reuse.
- **Cached AI API keys in memory** to avoid a Keychain read on every request; a stable local signing identity reduces repeated authorization prompts.
- **Fixed row backgrounds intercepting clicks**, plus script editor initialization, squeezed model names, the welcome overlay lingering after sending, and the stop button appearing when no generation is running.

## v0.9.7 — 2026-12-11

### 修复 / Fixed
- **修复 AI 聊天消息流在长回复下无法滚动、整个助手窗口被撑破屏幕的问题（用户气泡随之坍缩为空胶囊）。** 根因是把 `NSStackView` 直接作为 `NSScrollView` 的 documentView 并用 Auto Layout 将其 top/bottom 钉死在 clipView 上：AppKit 会把「约束满足」解释为锁定滚动位置——实测 `clipView.bounds.origin` 被拉到负值后滚轮、PageDown 全部失效，内容只能溢出视口被裁剪；同时内容高度需求沿「`inputCard.top == messageStream.bottom`」这条 required 链一路传给窗口，把 980×660 的助手窗口撑到 1035 超出屏幕，布局在约束冲突下不可预测，用户气泡被压成空胶囊。现改为老式可靠的 NSScrollView 模式：documentView 换成手动 frame 的 flipped wrapper（`StreamDocumentView`，无任何挂接约束），栈在 wrapper 内钉 leading/trailing/top 由行高约束决定内容高度，每次布局按视口宽度同步 wrapper frame（宽度用 `defaultHigh` 优先级常量约束驱动换行）。窗口显示时再把高度钳制到屏幕可见区。经真机验证：滚轮可自由滚动、到底后自然停止、长回复完整可达底部、输入框固定可见、窗口不再超出屏幕。
- **修复 AI 聊天气泡被压成圆点、文字不显示的问题。** `ChatBubbleRowView` 的 wrapping label 水平 content compression resistance priority 默认仅 250，用户气泡行被钉满整行宽而气泡只有宽度上界约束，低抗压让文字被约束求解器压到极小、气泡坍缩为圆点。将水平抗压提到 `defaultHigh(750)`：短文本贴合内容宽度，长文本撞上 78% 上界（required）时仍优先换行，二者不冲突。同时修复助手窗口打开时自动选中首个会话却不渲染消息的缺陷（此前仅记录 `currentConversationID`，内容区空白）。
- **修复起始页分类网格展开/收起动画中整屏半透明 tile 叠影（「阴影」）的问题，并按用户要求去除分类标题与展开/收起按钮的动态效果。** 旧方案对被隐藏行同时做 alpha 淡出与布局折叠，淡出中的半透明行与新位置内容大面积叠影；现把每个分类网格包进 `masksToBounds` 裁剪容器，展开/收起只动画容器高度（行保持完整不透明、溢出部分被裁剪卷起），从机制上消除叠影；chevron 的两段式淡出换图动画整体删除，图标瞬时切换。
- **Fixed the AI chat transcript being unscrollable with long replies while the assistant window was blown past the screen (user bubbles collapsing into empty pills).** The root cause was using an `NSStackView` directly as the scroll view's documentView with its top/bottom pinned to the clipView via Auto Layout: AppKit interprets "satisfying those constraints" as locking the scroll position — `clipView.bounds.origin` was dragged to a negative value, disabling both scroll-wheel and PageDown scrolling, with overflowing content merely clipped at the viewport; meanwhile the content height requirement propagated along the required chain through `inputCard.top == messageStream.bottom` into the window, inflating the 980×660 assistant window to 1035 pt beyond the screen and making layout unpredictable under constraint conflict, which collapsed user bubbles into empty pills. The transcript now uses the reliable classic NSScrollView pattern: the documentView is a manually-framed flipped wrapper (`StreamDocumentView`, no attached constraints) whose stack pins leading/trailing/top so row heights define content height, and the wrapper frame is synced to the viewport width on every layout (width driven by a `defaultHigh`-priority constant constraint to steer wrapping). Window height is clamped to the visible screen frame when shown. Verified on the real machine: free scroll-wheel scrolling, natural stop at the bottom, full access to long replies, a fixed visible input bar and no more oversized windows.
- **Fixed chat bubbles collapsing into dots with invisible text.** The wrapping label in `ChatBubbleRowView` had a default horizontal content compression resistance of only 250; because user rows span the full width while the bubble only has a width upper bound, the solver squeezed the text to nearly nothing. Raising horizontal resistance to `defaultHigh(750)` makes short text hug its content while long text still wraps at the required 78% upper bound — no conflict. Also fixed the assistant window auto-selecting the first conversation on open without rendering its messages (only `currentConversationID` was recorded, leaving the content area blank).
- **Fixed full-screen translucent tile ghosting ("shadows") during home-category expand/collapse animations, and removed the dynamic effects on category titles and expand/collapse buttons as requested.** The old scheme faded rows out with alpha while collapsing layout, producing large overlapping ghosts; each category grid is now wrapped in a `masksToBounds` clipping container and expand/collapse only animates the container height (rows stay fully opaque and overflow is clipped away), eliminating ghosting by construction. The two-phase chevron fade animation is removed entirely; icons now switch instantly.

### 新增 / Added
- **AI 聊天输入卡新增豆包/Trae 式工具条：技能调用 + 模型切换。** 输入框下方左侧新增「✨技能」「⚙模型」两个按钮：技能菜单列出全部已启用技能，单选注入——选中技能后，其 SKILL.md 正文会作为 system 指引随下一条消息发送（不落盘会话历史，可随时切回「不使用技能」）；模型菜单列出全部 provider 配置（格式「模型 · 名称」并勾选当前默认），点选即切换默认模型（与设置中心一致，全局生效，顶部模型标签同步刷新）。`ChatService.sendMessage` 新增可选 `systemPrompt` 参数，以 system 消息插入请求但永不写盘。
- **悬浮 AI 聊天（访问窗沉浸覆盖层）新增会话记忆与「新开对话」按钮。** 上次会话 ID 持久化到 UserDefaults（`pinbar.aiOverlayConversation`）：再次点开悬浮球自动恢复上次对话的完整历史，不再每次都是空态；会话被删除则自动回空态。顶部标题栏在关闭按钮左侧新增气泡加号图标按钮，点击即清空当前会话记忆、回到全新对话空态（流式生成中不可新开）。
- **The AI chat input card gains a Doubao/Trae-style toolbar with skill invocation and model switching.** Two buttons — "✨ Skills" and "⚙ Model" — sit at the lower-left of the input field. The skills menu lists every enabled skill with single-select injection: once selected, the skill's SKILL.md body is sent as a system directive with the next message (never persisted to the conversation, switch back to "No skill" anytime). The model menu lists all provider profiles ("model · name" with the current default checked); picking one switches the default model globally (consistent with the settings center) and refreshes the header model label. `ChatService.sendMessage` gains an optional `systemPrompt` parameter inserted as a system message that is never saved.
- **The floating AI chat (immersive in-page overlay) gains conversation memory and a "New Conversation" button.** The last conversation ID is persisted to UserDefaults (`pinbar.aiOverlayConversation`): reopening the floating button restores the full previous transcript instead of an empty state; deleted conversations fall back to the empty state automatically. A bubble-plus icon button is added to the title bar left of the close button — clicking it clears the current conversation memory and returns to a fresh empty state (blocked while streaming).

## v0.9.6 — 2026-12-11

### 修复 / Fixed
- **修复起始页分类网格「展开后再收起」时，毛玻璃背景上半透明 logo 忽闪一帧的问题。** 根因在 `HomeGridView.applyCategoryVisibility`：旧实现在 `NSAnimationContext` 动画块内先对收起行启动 `animator().alphaValue = 0` 淡出，紧接着的 `apply()` 闭包又**同步**对同一行裸设 `isHidden = true`；而外层 `NSStackView` 开启了 `detachesHiddenViews`，行被置隐藏的瞬间其 layer 会立即从图层树摘除，直接打断正在进行的淡出补间，于是在 `NSVisualEffectView` 毛玻璃背景上留下一帧半透明图标残留（即用户看到的「忽闪」）。现把收起与展开统一收进同一个动画事务：收起行改用 `animator()` 同时驱动 `alphaValue` 与 `isHidden`，让 `NSStackView` 在同一事务内原生处理高度折叠与 layer 分离，alpha 同步平滑渐变；待动画 completion 回调后再固化 `isHidden`/`alphaValue` 终态（此时该行已不可见，同步置隐藏不再产生视觉跳变）。另引入按分类计数的动画代次令牌（`visibilityAnimationToken`）：快速连点展开/收起时，只有最后一次动画的 completion 允许固化终态，旧动画的过期闭包直接作废，避免其按过期折叠态强行摘除 row 的 layer 而重新引入闪烁。经真机连拍验证：收起过程为连续多帧渐变，动画结束后画面像素逐帧完全一致，不再出现任何半透明 logo 残留帧。
- **Fixed a one-frame flicker of translucent logos on the frosted-glass background when collapsing a home-page category grid right after expanding it.** The root cause was in `HomeGridView.applyCategoryVisibility`: the old implementation started an `animator().alphaValue = 0` fade-out for the rows being hidden inside an `NSAnimationContext`, but the trailing `apply()` closure then **synchronously** set the same rows' `isHidden = true`. Because the outer `NSStackView` has `detachesHiddenViews` enabled, marking a row hidden immediately detaches its layer from the layer tree, cancelling the in-flight fade and leaving a single frame of translucent icon residue on the `NSVisualEffectView` background — the visible "flicker". Expanding and collapsing now run in one animation transaction: rows being hidden drive both `alphaValue` and `isHidden` through `animator()`, so `NSStackView` natively handles the height collapse and layer detachment within the same transaction while alpha interpolates smoothly; the final `isHidden`/`alphaValue` state is only pinned in the completion handler (the rows are already invisible by then, so forcing hidden state causes no visual jump). A per-category animation-generation token (`visibilityAnimationToken`) was added so that on rapid expand/collapse clicks only the latest animation's completion may pin the final state — stale closures from superseded animations are discarded, preventing them from detaching layers under an outdated collapsed state and reintroducing the flicker. Real-device burst capture confirms the collapse is now a continuous multi-frame interpolation with pixel-identical, perfectly stable frames after the animation ends and no translucent-logo residue frame.

## v0.9.5 — 2026-12-11

### 修复 / Fixed
- **修复访问网页后点主页、菜单栏图标不复位且再点主页会跳回原网页的问题。** 根因有二：其一，起始页是盖在 WebView 之上的遮罩，`showHomeGrid()` 只显示遮罩、从不通知菜单栏更新，导致 `displayURL` 停留在网站地址，菜单栏图标一直显示该站 favicon 而不恢复默认图钉；其二，旧的 `menuHome()` 是开关逻辑——起始页态再次点击会调用 `hideHomeGrid()` 收起遮罩、跳回底层网页。现把主页按钮语义改为**单向「回主页」**：任何时候点击都只展示起始页遮罩，不再切回原网页（返回刚才的网页改由工具栏后退按钮承担）；同时 `showHomeGrid()` 主动回调空 URL，经 `StatusItemController.updatePageInfo` 清空 `displayURL` 后由 `refreshIcon()` 复位默认图钉，`hideHomeGrid()` 露出底层网页时再按当前网址恢复站点 favicon。删除不再使用的 `canReturnFromHome` 计算属性。
- **Fixed the menu-bar icon not resetting and a second Home click jumping back to the previous page after visiting a website.** Two root causes: the start page is an overlay on top of the WebView, and `showHomeGrid()` only revealed that overlay without ever notifying the menu bar, so `displayURL` stayed on the site URL and the menu-bar icon kept showing that site's favicon instead of the default pin; and the old `menuHome()` was a toggle — clicking Home again on the start page called `hideHomeGrid()` to dismiss the overlay and jump back to the underlying page. The Home button is now a **one-way "go home" action**: it always presents the start-page overlay and never returns to the previous page (use the toolbar Back button for that). `showHomeGrid()` now posts an empty URL so `StatusItemController.updatePageInfo` clears `displayURL` and `refreshIcon()` restores the default pin, while `hideHomeGrid()` restores the site favicon from the current URL when the underlying page is revealed. The now-unused `canReturnFromHome` computed property was removed.

## v0.9.4 — 2026-12-11

### 修复 / Fixed
- **纠正 v0.9.3 的逆向结论并真正复刻 MenubarX 的箭头同色机制。** v0.9.3 仅看到系统 popover chrome 各层 `backgroundColor` 未被修改，就断言 MenubarX「零 chrome hack、箭头始终系统灰」，这是误判：本次用进程内离屏渲染（`renderInContext`，@2x 位图）实测 MenubarX 箭头像素就是面板深紫 `(19,1,37)`，与背景同色、并无系统灰。其真实做法是——在 popover 窗口 `NSPopoverFrame` 的 backing layer（系统 chrome 与 contentView backing 的共同宿主）里、**系统 chrome 子树之上、contentView backing 之下**，手动插入一个铺满整窗（含 13pt 边距与顶端箭头区）的不透明独立 `CALayer`；该层被最外层 root layer 的 `mask`（圆角矩形 + 箭头剪影蒙版）自动裁成 popover 轮廓，于是箭头与面板被这同一层统一刷成背景色。之前屏幕采样看到的「浅灰」其实是箭头旁边的 chrome 横带，并非箭头本体。
- **Corrected the v0.9.3 reverse-engineering conclusion and now faithfully replicates MenubarX's arrow-color mechanism.** v0.9.3 only observed that the system popover chrome layers kept their default `backgroundColor` and concluded MenubarX did "zero chrome hack" with an always-gray arrow; that was wrong. In-process offscreen rendering (`renderInContext`, @2x bitmap) now proves the MenubarX arrow is the same deep panel purple `(19,1,37)` — matching the background, with no system gray. Its real technique: inside the popover window's `NSPopoverFrame` backing layer (the shared host of the system chrome subtree and the contentView backing), it inserts an opaque standalone `CALayer` that fills the entire window (including the 13pt margin and the top arrow area), positioned **above the system chrome subtree and below the contentView backing**. The outer root layer's `mask` (a rounded-rectangle plus arrow-silhouette mask) clips this layer to the popover outline, so the arrow and the panel are painted in one uniform background color. The "light gray" seen earlier was the chrome band beside the arrow, not the arrow itself.
- PinBar 据此实现同款整窗色层（`BrowserViewController.syncArrowFillLayer()`）：色层插到 contentView backing 之下、被系统轮廓蒙版裁出箭头；取色按背景模式区分——纯色模式直接用该色，壁纸 / 自定义图片模式取图片顶部平均色（`NSImage.topAverageColor`，箭头正位于面板顶端）。仅在首页且存在自定义背景时挂载染色，默认毛玻璃与网页态确定性隐藏、交还系统材质，无残留。关闭隐式动画避免 popover 显示动画期间色层淡入产生黑尖。经离屏渲染验证：纯色 `#1B053A` 下箭头三角与面板全程同一不透明色、无黑尖 / 两色 / 系统灰；壁纸模式随顶部平均色整窗染色；默认与网页态恢复系统原生外观。
- PinBar now implements the same full-window color layer (`BrowserViewController.syncArrowFillLayer()`): it is inserted below the contentView backing and clipped to the arrow shape by the system outline mask. Its color follows the background mode — the solid color itself for color mode, or the image's top average color (`NSImage.topAverageColor`) for wallpaper / custom-image mode, since the arrow sits at the very top of the panel. The layer is only installed and tinted on the home grid with a customized background; under the default vibrancy background and on web pages it is deterministically hidden and the system material is restored with no residual state. Implicit animations are disabled so the layer cannot fade in during the popover presentation and produce a black tip. Offscreen rendering confirms that under solid `#1B053A` the arrow triangle and panel share one seamless opaque color with no black tip, two-tone seam or system gray; wallpaper mode tints the whole window with the top average color; the default and web-page states return to the native system appearance.

## v0.9.3 — 2026-12-11

### 修复 / Fixed
- 经逆向（REA + lldb 运行时 layer 取证）对标产品 MenubarX 后确认：它同样使用系统 `NSPopover`，但**完全不修改任何 popover chrome 层**——窗口级与内层两个 `CABackdropLayer`、半透明箭头形状层、圆角底板层、`CAChameleonLayer` 全部保持系统默认，指示箭头始终渲染为系统原生中性浅灰（自动适配深浅外观，永不黑尖 / 两色）；壁纸 / 纯色 / 图片背景只画在 `contentView` 内一块铺满内容矩形的不透明背景层上，箭头位于 chrome 边距区、内容背景本就够不到它。本版据此回退 v0.9.1 / v0.9.2 对系统 chrome 的全部干预（隐藏 backdrop、不透明整染、`cacheDisplay` 实时采样取色、逐层记录与写回），改为与 MenubarX 一致的「零 chrome hack」模型：自定义背景由起始页自身的不透明背景层承载，箭头交还系统统一绘制。彻底消除自定义背景下箭头黑尖、色差与材质层次丢失，且网页态 / 切换背景时不再有任何残留状态需要恢复。
- Reverse-engineering MenubarX (REA plus lldb runtime-layer inspection) showed that it also uses the system `NSPopover` but **never touches any popover chrome layer**: both the window-level and inner `CABackdropLayer`, the translucent arrow-shape layer, the rounded backing layer and the `CAChameleonLayer` all stay at system defaults, so the arrow always renders as the native neutral system gray (adapting to light/dark appearance automatically, never black-tipped or two-toned). Wallpapers / solid colors / images are painted only on an opaque background layer inside `contentView` that fills the content rectangle; the arrow lives in the chrome margin where content backgrounds cannot reach. This release reverts all the v0.9.1 / v0.9.2 chrome interventions (hiding backdrops, forcing opaque fills, `cacheDisplay` color sampling, per-layer record/restore) in favor of MenubarX's "zero chrome hack" model: customized backgrounds are carried by the home grid's own opaque layer while the arrow is left entirely to the system. This removes the black tip, color mismatch and lost material depth under customized backgrounds, and leaves no residual state to restore when switching pages or backgrounds.

## v0.9.2 — 2026-12-11

### 修复 / Fixed
- 彻底修复自定义背景（壁纸 / 纯色 / 图片）下起始页 Popover 箭头尖端发黑、与面板色差明显的问题。v0.9.1 只统一了两个普通形状填充层，但系统 chrome 实为两层结构：最外层还有一个铺满整个窗口矩形的窗口级 `CABackdropLayer` 材质层（圆角形状 mask 之外即箭头两侧区域），内层另有一个 backdrop；浅色外观下材质基线本身渲染成亮白，半透明箭头叠在上面就发黑，且仅给 backdrop 设 `backgroundColor` 只能 tint、压不掉材质白。现自定义背景下直接隐藏两个 backdrop 材质层、由不透明填充层与窗口底色提供纯色，并把箭头 / 底板两个填充层的 alpha 统一提到 1，箭头不再叠白发黑；默认毛玻璃背景则保留 backdrop 通透、沿用各层原始 alpha 维持磨砂质感。网页态或切回默认背景时逐层写回原始背景色与隐藏状态。
- Fully fixed the start-page Popover arrow showing a black tip and mismatching the panel under customized backgrounds (wallpaper / solid color / image). v0.9.1 only unified the two plain shape-fill layers, but the system chrome is a two-level structure: an outer window-level `CABackdropLayer` material fills the whole window rectangle (the area on both sides of the arrow outside the rounded shape mask), plus an inner backdrop. Under light appearance the material baseline itself renders bright white, so the translucent arrow composited over it turned black, and setting a backdrop's `backgroundColor` only tints it without suppressing the material white. Customized backgrounds now hide both backdrop material layers and let the opaque fill layers plus the window background color provide a solid color, while the arrow/backing fill layers are forced to alpha 1 so the arrow no longer darkens over white; the default vibrancy background keeps its backdrops and original layer alpha for the frosted look. Original colors and hidden states are restored per-layer when returning to a webpage or the default background.
- 自定义背景下箭头取色改为优先采样起始页网格顶部窄带的真实合成色，而非直接用壁纸渐变起点 `primary`：渐变在顶部的实际色可能与起点偏差明显（如 sunset 顶部已从深紫过渡到棕色），采样后箭头与面板顶部颜色精确一致；采样失败才回退到代表色（纯色取该色、壁纸取 primary、图片取顶部平均色）。默认毛玻璃同样走采样以跟随桌面壁纸动态变化。
- Under customized backgrounds the arrow color now samples the real composited color of a control-free strip at the top of the on-screen home grid instead of using the wallpaper gradient's start `primary`: the actual top color can differ noticeably from the gradient origin (for example sunset shifts from deep purple to brown at the top), so sampling makes the arrow match the panel top exactly; the representative color (solid color, wallpaper primary, or image top average) is only a fallback when sampling fails. The default vibrancy background is likewise sampled so it tracks the desktop wallpaper.

## v0.9.1 — 2026-12-11

### 修复 / Fixed
- 修复起始页 Popover 指示箭头出现两种颜色（箭头三角与下方浅灰白横带分界）的问题：popover 窗口 frame 层实际由两个铺满整窗的形状填充 CALayer 共同绘制（半透明箭头形状层 + 不透明圆角底板层），此前只重染了第一个，第二个仍保留系统默认浅色。现统一收集并同步重染全部匹配的形状填充层，网页态恢复时也逐层写回原始色，箭头与面板整体同色、分界消失。
- Fixed the Popover arrow showing two different colors (the arrow triangle against a light gray-white band beneath it): the popover window-frame chrome is in fact painted by two full-bounds shape-fill layers (a translucent arrow shape layer and an opaque rounded backing layer), but only the first was being re-tinted while the second kept the system default light fill. All matching shape-fill layers are now collected and re-tinted together, and each layer's original color is restored when returning to a webpage, so the arrow and the panel share one seamless color with no visible seam.
- 修复起始页搜索框引擎圆形徽章上叠着「按钮」文字的问题：`NSButton()` 默认标题在中文系统下会本地化为「按钮」，与自绘引擎徽章重叠。现显式清空引擎按钮与两个图标按钮的标题并固定图片位置，只显示徽章 / SF Symbol。
- Fixed the start-page search bar showing a localized "按钮" (Button) title overlaid on the engine monogram badge: a bare `NSButton()` gets a localized default title on Chinese systems. The engine button and both icon buttons now have their titles cleared and explicit image positions, so only the badge / SF Symbol is shown.

## v0.9.0 — 2026-12-10

### 新功能 / What's New
- 访问窗底部工具栏在「分离窗口」按钮前新增脚本管理入口（几何 `</>` 图标）。点击弹出当前页脚本面板：仅列出 URL 规则命中当前页的脚本（含已停用项，便于重新开启），顶部统计「运行 n / 总数 m」，支持名称/描述/来源搜索；每条库脚本带开关，切换后经既有 `pinbar.webConfigChanged` 通知链自动重建 WebView 并刷新当前页。Application Support 目录脚本随文件生效、不可持久化启停，开关禁用并给出提示。设置中心「功能」页可整体隐藏该按钮（偏好键 `pinbar.scriptToolbarButton`，默认开启，已纳入备份白名单）。
- A script-manager entry (a geometric `</>` icon) now sits in the bottom toolbar just before the detach-window button. Clicking it opens a panel listing only the scripts whose URL rules match the current page (including disabled ones, so they can be re-enabled), with a "Running n / total m" summary and name/description/source search. Each library script has a toggle; flipping it rebuilds the WebView and reloads the page through the existing `pinbar.webConfigChanged` chain. Directory scripts under Application Support follow their files and cannot be toggled persistently, so their switch is disabled with an explanatory tooltip. The button can be hidden globally in Settings › Features (preference key `pinbar.scriptToolbarButton`, on by default, covered by the backup whitelist).
- 主面板菜单栏图标对标 MenubarX 随当前页面动态切换：浏览真实网页时显示该站 favicon（未抓到前先用站点字母徽章兜底、后台静默抓取，完成后自动刷新），回到起始页或无有效网址时恢复默认图钉；深浅色外观切换时浏览态图标同步重新着色。
- The main menu-bar icon now follows the current page, matching MenubarX: while viewing a real website it shows that site's favicon (falling back to a letter monogram and refreshing automatically once the favicon is fetched in the background), and returns to the default pin icon on the start page or whenever there is no valid URL. Browsing-state icons also re-tint on light/dark appearance switches.

### 修复 / Fixed
- 修复打开 AI 沉浸会话覆盖层后底部工具栏与网页点击全部失效的问题：覆盖层原本铺满整个窗口并拦截鼠标事件，现底部约束止于工具栏顶部，会话打开期间主页/刷新等工具栏按钮仍可正常操作。
- Fixed all clicks on the bottom toolbar and the webpage becoming dead while the immersive AI chat overlay was open: the overlay previously filled the whole window and swallowed mouse events. Its bottom edge now stops at the top of the toolbar, so Home/Reload and the other toolbar controls keep working during a conversation.
- 对齐 MenubarX 极简模型，重构人机验证（Cloudflare Turnstile、reCAPTCHA、hCaptcha、腾讯/阿里/网易/极验等）的处理：移除 document-start 验证检测器及各增强脚本里的验证页运行时守卫，App 不再识别或干预验证页行为、UA 全程只设置一次且不乒乓切换，仅保留网络层对验证/风控域名的被动放行（`ignore-previous-rules`，不触发重载），从根上消除指纹矛盾与「正在验证…」死循环。
- Human-verification handling (Cloudflare Turnstile, reCAPTCHA, hCaptcha, Tencent/Alibaba/NetEase/GeeTest and the like) was rebuilt around MenubarX's minimal model: the document-start challenge detector and the per-script runtime challenge guards were removed. The app no longer detects or interferes with challenge pages and sets the UA exactly once with no ping-pong switching; only the passive network-level bypass for challenge/bot-protection domains (`ignore-previous-rules`, which never triggers a reload) remains, eliminating fingerprint conflicts and the infinite "verifying…" loop at the source.
- 修复起始页 Popover 指示箭头尖端残留系统默认黑灰、与面板背景脱节的问题（默认毛玻璃及自定义背景均覆盖）：箭头由 popover 窗口 frame 层中一个铺满整窗的形状填充 CALayer 绘制，内容区背景够不到它。默认毛玻璃下直接对已上屏的首页网格做 `cacheDisplay`，采样顶部无控件窄带的真实毛玻璃合成色（随桌面壁纸动态变化，无需屏幕录制权限），让箭头与面板无缝衔接；自定义背景按代表色重染（纯色取该色、壁纸取顶部渐变 primary、图片取顶部平均色）。每次 popover 重新显示及背景改动后重新同步，回系统默认或采样失败时写回原始色 / 降级为窗口底色。
- Fixed the Popover arrow tip keeping the system dark fill instead of matching the start-page panel, now covering both the default vibrancy background and customized ones. The arrow is painted by a window-frame shape-fill layer that the content background cannot reach. Under the default vibrancy background the on-screen home grid is sampled via `cacheDisplay` over a control-free top strip to obtain its real composited vibrancy color (which shifts with the desktop wallpaper, without requiring screen-recording permission), so the arrow blends seamlessly into the panel; customized backgrounds use a representative color instead (the solid color, the wallpaper's top gradient primary, or the image's top average color). The layer re-syncs on every popover presentation and whenever the background changes, and restores the original color (or falls back to the window background color) under the system default or when sampling fails.
- 新增主帧导航的网络抖动自动重试：经不稳定代理出现断连、超时、TLS 握手失败等瞬时错误时，按约 1s / 2s / 4s 指数退避最多自动重试 3 次，重试用尽才展示错误兜底页；用户主动导航、重建 WebView 或回到首页会立即取消待执行的重试。
- Added bounded auto-retry for flaky main-frame navigations: transient errors such as connection loss, timeouts and TLS-handshake failures over unstable proxies now retry up to three times with roughly 1s / 2s / 4s exponential backoff before the error fallback page is shown; a pending retry is canceled immediately on manual navigation, a WebView rebuild or returning to the home page.
- 修复移动设备模拟档位下站点适配样式与触摸桥偶发失效：`customUserAgent` 在 document-start 极早期可能尚未反映到 `navigator.userAgent`，一次性缓存会读到原生 macOS UA 而永久禁用移动适配；现改为实时读取 UA，并由原生侧按有效 UA 决定是否注入触摸脚本，与 MenubarX 触摸模拟器行为一致。
- Fixed mobile-device emulation occasionally losing its adaptive layout and touch bridge: at the very early document-start moment `customUserAgent` may not yet be reflected in `navigator.userAgent`, so a one-time cached check read the native macOS UA and disabled mobile adaptation permanently. The UA is now read live, and touch-script injection is decided natively from the effective UA, matching the MenubarX touch emulator.
- 起始页胶囊搜索栏由嵌套毛玻璃视图改为普通半透明卡片：明确的半透明底色与描边保证其在深/浅壁纸下都清晰可辨，半透明处透出父级首页毛玻璃形成磨砂观感，并修复超大连续圆角导致整个胶囊图层不绘制的问题。
- The start-page capsule search bar changed from a nested vibrancy view to a plain translucent card: an explicit translucent fill and stroke keep it legible over both dark and light wallpapers while the home-grid vibrancy still shows through for a frosted look, and an oversized continuous corner radius that could stop the whole capsule layer from rendering was fixed.

## v0.8.0 — 2026-12-10

### 新功能 / What's New
- 访问窗口右下角新增 AI 助手悬浮按钮，点击后在当前访问窗内打开微信式沉浸会话覆盖层：只展示当前会话内容，右上角一键关闭并恢复原页面浏览，不打断网页上下文；设置中心「AI」页可整体关闭悬浮按钮（偏好键 `pinbar.aiFloatingButton`，默认开启，已纳入备份白名单）。
- A floating AI-assistant button now sits at the bottom-right of the browser window. Clicking it opens a WeChat-style immersive chat overlay inside the current window that shows only the active conversation; a top-right control closes it and restores the previous page without losing browsing context. The floating button can be turned off globally in Settings › AI (preference key `pinbar.aiFloatingButton`, on by default, covered by the backup whitelist).
- 右键菜单栏图标打开的独立 AI 会话窗口与 Agent 窗口全面升级为对标豆包 / DeepSeek 的现代聊天布局：左侧会话边栏支持新建、搜索、右键重命名与删除，右侧为气泡式消息流（用户/助手分色气泡、流式输出逐字追加、自动滚到底部）与空状态引导；千行级窗口控制器按职责拆分为 Agent / 会话 / 聊天 UI / 聊天运行时多个 extension，单文件均不超过 300 行。
- The standalone AI chat window (opened from the menu-bar icon's right-click menu) and the Agent window were rebuilt into a modern Doubao / DeepSeek-style chat layout: a sidebar supports creating, searching, right-click renaming and deleting conversations, while the main column shows colored chat bubbles with streaming text that appends token by token, auto-scrolls to the latest message, and includes an empty-state guide. The thousand-line window controller was split by responsibility into Agent / Conversation / Chat UI / Chat Runtime extensions, each under 300 lines.
- 内置 7 个 Agent Skills（精选自 anthropics/skills 开放标准仓库，Apache-2.0 许可）：pdf、docx、xlsx、pptx、doc-coauthoring、web-artifacts-builder、webapp-testing，随 App 只读分发、开箱即用且默认启用。新增双存储架构：`BundledSkillStore` 承载 Bundle 只读资源并把启停状态写入用户目录 JSON，`SkillCoordinator` 门面统一路由内置技能与用户自行导入的技能——内置技能不可删除、可随时禁用，安全口径（符号链接逃逸拦截、1MB 资源上限、相对路径校验、内容按不可信数据包裹注入）与用户技能完全一致；技能设置页以「内置 / 已导入」来源徽标区分两类技能。
- Seven Agent Skills are now built in (curated from the open-standard anthropics/skills repository under Apache-2.0): pdf, docx, xlsx, pptx, doc-coauthoring, web-artifacts-builder and webapp-testing. They ship read-only inside the app, work out of the box and are enabled by default. A new dual-store architecture backs them: `BundledSkillStore` serves the read-only bundle resources and persists enable/disable state to a user-directory JSON file, while the `SkillCoordinator` facade routes both built-in and user-imported skills uniformly — built-in skills cannot be deleted but can be disabled at any time, and the same security guarantees apply to both sources (symlink-escape rejection, a 1 MB per-resource cap, relative-path validation, and untrusted-data wrapping of injected content). The Skills settings pane distinguishes the two sources with "Built-in" / "Imported" badges.

### 优化与修复 / Improved & Fixed
- 修复菜单栏图标被连续快速点击（七八次甚至几十次）后面板完全无反应、再也打不开的问题。根因：popover 关闭动画期间的状态机在极端连续点击下存在标志位卡死窗口，自愈逻辑无法触发。现新增看门狗式自愈：点击事件每次记录时间戳，一旦检测到状态机停留在非法组合（标志显示已显示但 popover 实际不可见）超过阈值，强制复位到 hidden 并正常响应下一次点击，任何频率的连点最终都能与面板实际状态收敛一致。
- Fixed the menu-bar panel becoming completely unresponsive after rapid repeated clicks (seven, eight or even dozens of clicks on the icon). Root cause: during the popover's close animation the state machine could wedge its flags under an extreme click burst so the existing self-healing path never fired. A watchdog-style recovery now timestamps every click and, once the state machine is detected lingering in an illegal combination (flags claim "shown" while the popover is not actually visible) past a threshold, force-resets it to hidden so the next click works; click trains of any frequency now converge to the panel's real state.
- 移除整个系统监控模块（`SystemMonitor` 与 `MonitorViewController` 共约 1400 行）及其多语言文案、帮助中心入口与相关 UI 快照测试，安装包体积与维护面同步收敛。
- Removed the entire system-monitoring module (`SystemMonitor` and `MonitorViewController`, roughly 1,400 lines) together with its localized strings, Help Center entry and related snapshot tests, shrinking both the app bundle and the maintenance surface.

## v0.7.0 — 2026-12-10

### 新功能 / What's New
- 起始页对标 MenubarX 全面重设计，纯原生 AppKit 实现同等精致度（MenubarX 首页是远程托管的 WKWebView 网页，PinBar 不引入网页依赖，改用原生手段达到同类观感）：
  - 顶部新增胶囊搜索栏（毛玻璃材质、全圆角胶囊、品牌色引擎徽章），回车即按当前搜索引擎检索或直接解析输入的网址；点击徽章可在 Google / Bing / DuckDuckGo / 百度之间切换，引擎元数据（搜索 URL 模板、显示名、徽章字母、品牌色）收敛为 `SearchEngine` 枚举单一事实源，搜索回车复用浏览器控制器既有的 `load(_:)` 链路（内含 URL 判定与搜索词拼装），无重复逻辑。
  - The home page was redesigned to match MenubarX, built entirely in native AppKit for equivalent polish (MenubarX's home is a remotely hosted WKWebView page; PinBar adds no web dependency and reaches the same look natively): a new capsule search bar tops the page (vibrancy material, fully rounded capsule, brand-colored engine badge). Pressing Return searches with the current engine or directly opens a typed URL; clicking the badge switches between Google / Bing / DuckDuckGo / Baidu. Engine metadata (URL template, display name, monogram, brand color) is consolidated into a single `SearchEngine` enum, and submitting reuses the browser controller's existing `load(_:)` pipeline (URL detection plus query construction) with no duplicated logic.
  - 新增首页背景画廊卡片：点搜索栏壁纸按钮即在面板内弹出兄弟覆盖层（不使用嵌套 NSPopover，规避宿主本身为 popover 时 macOS 11 嵌套 transient 弹窗的不稳定），提供跟随系统 / 纯色 / 六张内置壁纸 / 上传图片四种来源，以及不透明度、高斯模糊两个实时滑块；Esc 或点击卡片外部关闭，键盘焦点自动保存还原。设置窗「外观」页同步新增「内置壁纸」选项与壁纸缩略图条，两个入口经 `pinbarHomeBackgroundChanged` 通知双向实时同步，任一处改动另一处立即反映。
  - A new home background gallery card: clicking the search bar's wallpaper button presents an in-panel sibling overlay (not a nested NSPopover, avoiding macOS 11 instability of nesting a transient popover inside the popover host), offering System / Solid Color / six built-in wallpapers / Uploaded Image, plus live Opacity and Gaussian-blur sliders. It closes with Esc or an outside click and restores keyboard focus. Settings › Appearance gains a matching "Built-in Wallpaper" option and thumbnail strip; the two entry points stay in real-time two-way sync via the `pinbarHomeBackgroundChanged` notification.
  - 六张内置壁纸（极光 / 落日 / 海洋 / 森林 / 紫罗兰 / 石墨）全部由代码生成：线性渐变 + 径向光斑 + 确定性 LCG 噪点在 `lockFocus` 离屏绘制，App 包零图片资源、无版权风险；同壁纸同尺寸经 `NSCache` 返回同一 `NSImage` 实例。模糊用 `CALayer.filters = CIGaussianBlur`（macOS 11 可用，只作用背景层不下渗兄弟层），并将背景视图四边外扩 `max(4, radius×0.8)` 补偿高斯边缘漏底；Intel 稳定档模糊半径上限压到 20、半径 ≤0.5 时移除滤镜避免空转离屏。
  - The six built-in wallpapers (Aurora / Sunset / Ocean / Forest / Violet / Graphite) are all generated in code — linear gradient plus radial glow plus deterministic LCG noise drawn off-screen in `lockFocus` — so the app bundle ships zero image assets with no licensing risk; `NSCache` returns the same `NSImage` instance for a given wallpaper and size. Blur uses `CALayer.filters = CIGaussianBlur` (available on macOS 11, scoped to the background layer so it never bleeds into sibling layers), and the background view overhangs all four edges by `max(4, radius×0.8)` to compensate for the Gaussian edge gap; Intel standard-tier caps blur radius at 20 and removes the filter at radius ≤0.5 to avoid idle off-screen passes.

### 优化与修复 / Improved & Fixed
- 起始页网格精致化：站点 favicon 徽章由圆形改为 12pt 连续圆角方形（`SiteMonogram.badge` 新增可选 `cornerRadius`，标签页等旧调用保持圆形）；tile hover 改用低浓度（标签色 6% 透明度）圆角底、1.06 缩放配 1pt 上浮与徽章投影，离开即还原；「添加网站」tile 重写为虚线圆角框 + SF Symbol 加号（虚线由 `CAShapeLayer` 承载，规避 macOS 13+ 的 `NSImage.tinted`），全部动效遵循系统「减弱动态效果」。
- Home-grid refinement: favicon badges change from circles to 12pt continuous-corner squares (`SiteMonogram.badge` gains an optional `cornerRadius`; legacy callers such as the tab bar stay circular); tile hover now uses a low-intensity rounded fill (6% label color), a 1.06 scale with a 1pt lift and badge shadow, reverting on exit; the "add site" tile is rebuilt as a dashed rounded frame with an SF Symbol plus sign (the dashed stroke lives on a `CAShapeLayer`, avoiding the macOS 13+ `NSImage.tinted`), and all motion respects the system Reduce Motion setting.
- 修复面板最小宽（320pt）下首页站点名称按 intrinsic 宽度溢出到邻列被裁切的问题：标签允许水平压缩并新增「不超过 tile 实际宽度」约束，配合单行尾部截断，长站名在窄列内以省略号收尾而不再压邻列；列数重配经主队列异步派发，窄宽下正确收敛到 4 列。
- Fixed home-site names overflowing into neighboring columns and clipping at the panel's minimum 320pt width: labels now allow horizontal compression and are constrained to the tile's actual width, with single-line tail truncation so long names end in an ellipsis inside narrow columns instead of overlapping neighbors; column reflow is dispatched on the main queue and correctly settles to 4 columns at narrow widths.
- 新增三个偏好键 `pinbar.homeBackgroundOpacity` / `pinbar.homeBackgroundBlur` / `pinbar.homeWallpaperID`，已纳入 `BackupManager` 备份白名单，导出/导入配置完整携带背景设置；不透明度限制在 0.3–1.0、模糊 0–30（Intel 0–20），非法或缺失值安全回退默认。
- Three new preference keys (`pinbar.homeBackgroundOpacity` / `pinbar.homeBackgroundBlur` / `pinbar.homeWallpaperID`) are added to the `BackupManager` whitelist so backup export/import carries the full background configuration; opacity is clamped to 0.3–1.0 and blur to 0–30 (0–20 on Intel), with safe defaults for invalid or missing values.



### 优化与修复 / Improved & Fixed
- 修复首次点击菜单栏图标后长时间空白、页面迟迟不出现的卡顿。根因：浏览器控制器与 WKWebView 是懒加载的，第一次点击时才在 popover 显示动画中同步执行整套初始化（WKWebViewConfiguration、用户脚本注册、标签恢复、首页加载）。现改为应用启动后在主线程空闲时离屏预热：提前完成视图层级构建与初始页加载但不显示任何窗口，首次点击直接复用，点击到首屏可见的耗时显著下降。
- Fixed the long blank delay after clicking the menu-bar icon for the first time. The browser controller and its WKWebView were lazily built, so the very first click ran the entire setup (WKWebViewConfiguration, user-script registration, tab restoration, initial page load) synchronously inside the popover's show animation. The browser view is now prewarmed off-screen during the app's idle startup time — the view hierarchy is built and the initial page loads without any visible window — so the first click reuses it and the panel appears substantially faster.
- 修复收起面板后鼠标不动、再次点击图标偶发完全无反应的问题。根因：旧的「关闭中 + 待重开」双布尔标志在 popover 关闭动画期间遇到连续点击时存在状态覆盖窗口，可能把一次有效点击判定为已处理而丢弃。现重构为 hidden/shown/closing 三态状态机：关闭动画期间的点击只记录最新净意图（在打开/关闭之间翻转），关闭回调统一结算，任何点击都不会被静默吞掉，最终面板状态与用户最后一次点击一致。
- Fixed the occasional dead click on the menu-bar icon after collapsing the panel without moving the mouse. The old pair of boolean flags (closing + reopen-pending) had a state-overlap window during the popover's close animation, where a valid click could be treated as already handled and dropped. This is now a hidden/shown/closing state machine: clicks during the close animation only record the latest net intent (toggling open/closed), which is resolved once in the close callback. No click is silently swallowed, and the final panel state always matches the user's last click.

## v0.6.5 — 2026-12-10

### 优化与修复 / Improved & Fixed
- 完整对齐 MenubarX 的页面访问策略（经 REA 静态逆向 MenubarX 二进制与其内置 `safari-touch-emulator.user.js`、`userAgentJs` 取证后 1:1 移植），根治移动设备档下 Cloudflare 自动挑战永久停留在“正在验证…”转圈的问题。根因：旧触摸事件桥在 document-start 即把 `navigator.maxTouchPoints` 伪造为 5 并声明 `window.ontouchstart`，而 macOS WebKit 真实值为 0；iPhone UA + macOS 平台 + 伪造触摸点构成互相矛盾的设备指纹，Cloudflare 自动挑战无需点击、运行时停手检查只在首次 mousedown 才执行，因此无交互挑战期间伪造特征始终存在并被风控判负——MenubarX 从不改写 `maxTouchPoints`，故可正常通过。现按 MenubarX 实现重写：① 彻底删除 `Navigator.prototype.maxTouchPoints` 伪造与真实 `Touch`/`TouchEvent` 构造器合成，改为 `document.createEvent('Event') + initEvent` 的通用事件 + 普通对象触摸点/触摸列表；② `ontouchstart/move/cancel/end` 仅在属性缺失时置 null，挂在 window 与 document.documentElement；③ 事件监听挂在 window 捕获阶段，mousedown 额外派发 tap，shiftKey 模拟双指，mouseenter/leave/out/over 按 MenubarX 原语义拦截，鼠标主事件链（mousedown/mouseup/click）完整保留不阻断；④ 验证上下文（含 document-start 后才渲染的站内点选验证码）整体不启动触摸桥，页面保持真实 macOS 鼠标事件链。
- Reworked the entire page-access layer to match MenubarX exactly (ported 1:1 after REA reverse-engineering of the MenubarX binary and its bundled `safari-touch-emulator.user.js` / `userAgentJs`), fixing the case where Cloudflare's automatic challenge spun forever on the “Verifying…” screen under mobile presets. Root cause: the old touch bridge overrode `navigator.maxTouchPoints` to 5 and declared `window.ontouchstart` at document-start, while real macOS WebKit reports 0; an iPhone UA plus a macOS platform plus faked touch points formed a contradictory device fingerprint, and because the automatic challenge requires no click while the runtime stand-down check only ran on the first mousedown, the faked signals persisted throughout the no-interaction challenge and were rejected — MenubarX never touches `maxTouchPoints` and passes normally. The rewrite follows MenubarX: ① the `Navigator.prototype.maxTouchPoints` override and real `Touch`/`TouchEvent` constructor synthesis are removed entirely, replaced by generic events built with `document.createEvent('Event') + initEvent` plus plain-object touches/touch lists; ② `ontouchstart/move/cancel/end` are set to null only when absent, on window and document.documentElement; ③ listeners attach to the window in the capture phase, mousedown additionally dispatches a tap event, shiftKey emulates two-finger touch, mouseenter/leave/out/over are halted exactly as in MenubarX, while the main mouse chain (mousedown/mouseup/click) remains unblocked; ④ inside any verification context (including self-hosted click CAPTCHAs rendered after document-start) the touch bridge never starts, leaving the real macOS mouse event chain intact.
- 修复移动设备档下 X（x.com）等站点渲染形态错误（桌面导航栏错位到底部、被误判为安卓竖屏）的问题。新增 MenubarX 同款设备环境模拟（仅移动 UA、仅主帧 document-start 注入）：按所选设备档位改写 `screen.width/height`、`window.outerWidth/outerHeight`、`window.screenTop=0`、`document.hidden=false`、`document.visibilityState='visible'`，并用 `document.body.style.zoom` 把设备逻辑分辨率整体缩放适配实际面板宽度（面板拖拽改尺寸时 rAF 合帧自适应）；站点响应式断点据此拿到与真机 Safari 一致的屏幕尺寸，正确渲染移动版布局。同步移除旧的强制 viewport meta 改写及配套 history/MutationObserver 重放——MenubarX 从不修改 viewport，强制 `width=device-width` 反而让站点误判布局形态；移动显示优化收敛为纯 CSS（防横向溢出、媒体不超宽、文本不缩小）。
- Fixed sites such as X (x.com) rendering the wrong layout under mobile presets (the desktop navigation bar jumped to the bottom and the page was misdetected as an Android phone). A MenubarX-equivalent device-emulation script now runs at document-start in the main frame for mobile UAs only: it overrides `screen.width/height`, `window.outerWidth/outerHeight`, `window.screenTop=0`, `document.hidden=false` and `document.visibilityState='visible'` per the selected device preset, and applies `document.body.style.zoom` so the device's logical resolution scales to the actual panel width (re-fitted via rAF while the panel is resized); responsive breakpoints then see real-iPhone-Safari screen dimensions and render the genuine mobile layout. The old forced viewport-meta rewrite and its history/MutationObserver replay were removed — MenubarX never modifies the viewport, and forcing `width=device-width` made sites misdetect the layout mode. Mobile display optimization is now pure CSS (no horizontal overflow, media capped to viewport width, no automatic text shrinking).

## v0.6.4 — 2026-12-10

### 优化与修复 / Improved & Fixed
- 修复站点自托管点选验证码（非第三方风控服务，如部分论坛登录页的“请点击所有字母/文字”网格验证）在移动设备档下始终校验失败的问题。根因：触摸事件桥为模拟移动端会伪造 `navigator.maxTouchPoints`/`ontouchstart` 并派发 `isTrusted=false` 的合成 TouchEvent，同时指纹防护对 canvas/音频读数加噪；而验证上下文检测器此前只识别 Cloudflare、腾讯防水墙、极验等第三方风控域名，站内验证码不命中，导致这些改写全部作用于验证页，服务端采集到不可信触摸信号与矛盾的设备指纹后复核判负——其他浏览器不做这些改写因此正常。修复：① 检测器新增 DOM 启发式识别（验证码命名容器/图片，或验证指令文案 + 多点选网格），结果缓存 500ms 避免重复布局；② 触摸桥在事件处理时做运行时检查，一旦进入验证上下文立即停止合成 touch 并删除伪造的触摸能力标识，页面回到真实的 isTrusted 鼠标事件链；③ 指纹防护的 canvas/音频包装在验证上下文回退原生读数。普通页面的移动触摸模拟与隐私加噪行为不受影响。
- Fixed self-hosted click CAPTCHAs (verification grids built into the site itself rather than served by a third-party risk-control provider, e.g. forum login “click all letters/words” puzzles) always failing server-side validation under mobile device presets. Root cause: the touch-event bridge fakes `navigator.maxTouchPoints`/`ontouchstart` and dispatches synthetic TouchEvents with `isTrusted=false`, while the fingerprint shield adds noise to canvas/audio readings; the challenge detector previously only recognized third-party risk-control domains (Cloudflare, Tencent Captcha, GeeTest, etc.), so first-party CAPTCHAs were not detected and all these modifications polluted the verification page, making the server reject untrusted touch signals and contradictory device fingerprints — other browsers make no such modifications and work fine. Fixes: ① the detector now uses DOM heuristics (captcha-named containers/images, or an instruction text plus a multi-tile click grid) with a 500ms result cache to avoid repeated layout work; ② the touch bridge re-checks at event time, stops synthesizing touch events as soon as a verification context is detected, and removes the faked touch-capability flags so the page falls back to the real isTrusted mouse event chain; ③ the fingerprint shield's canvas/audio wrappers return native readings inside a verification context. Touch emulation and privacy noise on normal pages are unchanged.

## v0.6.3 — 2026-12-10

### 优化与修复 / Improved & Fixed
- 修复独立窗口（Detach）拖动时卡顿、页面内容跟不上拖拽节奏并撕裂忽闪的问题。根因有三：独立窗口未声明不透明，窗口服务器移动时每帧都要把整窗（含工具栏实时毛玻璃）与桌面做 alpha 混合；WKWebView 未垫实色底，滚动/拖动露出区域触发额外透明合成；窗口移动时 tracking area 反复重发合成的鼠标进出事件，触发按钮 hover 背景动画与拖拽抢占合成资源。现独立窗口显式声明不透明并使用实色背景（随明暗外观切换同步），WebView 保持不透明绘制并以 underPageBackgroundColor（macOS 12+）/ layer 背景色（macOS 11 兜底）垫实色，拖动期间忽略合成的 hover 进出事件。
- Fixed laggy detached-window dragging where page content lagged behind the drag and flickered/tore. Three causes: the detached window was not marked opaque, so the window server alpha-blended the whole window (including the live toolbar vibrancy) with the desktop on every frame; the WKWebView had no solid backing, so exposed areas during scroll/drag triggered extra transparency compositing; and tracking areas re-emitted synthetic mouse enter/exit events while the window moved, firing button hover animations that competed with dragging for compositor time. The detached window is now explicitly opaque with a solid background that follows light/dark appearance, the WebView stays opaque and gets a solid underPageBackgroundColor (macOS 12+) or layer background (macOS 11 fallback), and synthetic hover events are ignored during window dragging.

## v0.6.2 — 2026-12-09

### 优化与修复 / Improved & Fixed
- 修复 Cloudflare Turnstile/Managed Challenge 等机器人验证页永久停留在“正在验证…”转圈的问题。新增只读的验证上下文检测器（主帧与子帧均生效，本身不修改任何浏览器特征）：检测到验证页时，指纹防护、触摸事件桥、定位改写与深色反色滤镜自动停手，避免制造互相矛盾的浏览器指纹；广告拦截、防跟踪与用户规则在编译期统一追加验证/风控域名的 ignore-previous-rules 放行规则（覆盖 Cloudflare、腾讯防水墙、极验、阿里云盾、网易易盾、reCAPTCHA、hCaptcha 等），验证遥测请求不再被拦截。
- Fixed bot-challenge pages (e.g. Cloudflare Turnstile/Managed Challenge) spinning forever on a “Verifying…” screen. A read-only challenge detector now runs in both the main frame and subframes without altering any browser fingerprint: on challenge pages the fingerprint shield, touch-event bridge, geolocation override and dark-mode inversion filter automatically stand down to avoid contradictory fingerprints, while the ad blocker, anti-tracker and user rule lists each compile in ignore-previous-rules exceptions for challenge/risk-control domains (Cloudflare, Tencent Captcha, GeeTest, Aliyun, NetEase Yidun, reCAPTCHA, hCaptcha, etc.) so verification telemetry is never blocked.
- 工程配置修正：为 PinBarTests 显式设置 PRODUCT_NAME，并在 Debug 配置启用 ENABLE_TESTABILITY，修复本地 `xcodebuild test` 的空模块名与 “module not compiled for testing” 报错；CI 仅构建应用 target 故此前未暴露。
- Project fix: PinBarTests now sets PRODUCT_NAME explicitly and Debug builds enable ENABLE_TESTABILITY, fixing local `xcodebuild test` failures (empty module name and “module not compiled for testing”); CI only builds the app target so this was previously hidden.
- 修复 X（x.com）等敏感站点在移动窗口尺寸下仍渲染桌面页并频繁报脚本错误的问题：新增站点防护模块，内置对 x.com/twitter.com/twimg.com 的自动豁免——这些站点默认停用广告拦截、防跟踪、指纹盾与定位改写，避免 EasyList scriptlet 打断 SPA 的 JS chunk 链（failedScript=i18n）；右键菜单「本站设置 › 增强防护」支持手动停用/恢复，手动选择优先级高于内置规则。移动适配脚本新增 SPA 视图：包装 history.pushState/replaceState 并监听 popstate/hashchange 与 DOM 变更，客户端路由后重放窄屏 viewport，移动 UA 下页面可正确进入移动版。窗口尺寸与用户代理解耦，尺寸子菜单底部新增提示说明。
- Fixed sensitive sites such as X (x.com) rendering the desktop layout in mobile-sized windows and repeatedly throwing script errors: a new site-protection module ships built-in exemptions for x.com/twitter.com/twimg.com, where ad blocking, anti-tracking, the fingerprint shield and geolocation override now stand down by default so EasyList scriptlets can no longer break the SPA's JS chunk chain (failedScript=i18n). The context menu “Site Settings › Enhanced Protection” allows manually pausing or resuming protection, with manual choices taking precedence over the built-in rules. The mobile-fit script now understands SPAs: it wraps history.pushState/replaceState, observes popstate/hashchange and DOM mutations, and replays the narrow viewport after client-side navigation so the mobile layout is actually applied under a mobile UA. Window size and user agent are decoupled, with an explanatory hint at the bottom of the window-size submenu.
- 隐藏地址栏时，后退/前进/刷新按钮保持原位不再横向漂移（地址栏容器保留占位，仅隐藏输入框本身）。
- When the address bar is hidden, the Back/Forward/Reload buttons now stay in place instead of shifting horizontally (the address container keeps its slot and only the text field is hidden).
- 首页分类展开/收起全面重构：分类行预建缓存并按可见行数增量显隐，不再每次全量销毁重建；动效统一走设计令牌（spring 缓动、系统减弱动态效果时瞬时切换），chevron 箭头淡入淡出切换，并补偿滚动位置，展开过程不再跳动。
- Home category expand/collapse was rebuilt: category rows are pre-built and cached, then shown/hidden incrementally by visible row count instead of being destroyed and recreated every time; animations now run through design tokens (spring easing, instant changes when Reduce Motion is on), the chevron cross-fades, and scroll offset is compensated so expanding no longer jumps.
- 右键菜单对标系统原生质感增强：瓦片菜单与页面菜单补齐 SF Symbols 图标与分组分隔线，删除类操作使用系统红色 destructive 样式，子菜单标题带图标，窗口尺寸子菜单增加尺寸与 UA 解耦提示。
- Context menus now match native system styling: tile and page menus gain SF Symbol icons and grouped separators, destructive actions use the system red color, submenu titles carry icons, and the window-size submenu explains the size/UA decoupling.
- 设计令牌收敛：新增 9 级 Typography 字体令牌与 Motion.reduceMotion，全仓约百处裸写 systemFont 字号、裸圆角与裸材质统一收敛到令牌（图标内部绘制、代码编辑器等宽字体等图形文字例外并就近注释）。
- Design-token consolidation: a 9-level Typography token set and Motion.reduceMotion were introduced; roughly a hundred hardcoded systemFont sizes, corner radii and visual-effect materials across the app now reference tokens (graphic text such as in-icon drawing and monospace code fonts are documented exceptions).
- 无障碍增强：首页站点卡片、「添加网站」卡片与标签页单元格补全 VoiceOver 标签与当前状态；自定义卡片控件支持键盘焦点，可用 Tab 加空格/回车激活；Toast、首页遮罩、favicon 淡入、hover 与按压缩放等全部非必要动效在系统「减弱动态效果」下退化为瞬时切换。
- Accessibility: home tiles, the “add site” tile and tab cells now expose VoiceOver labels and state; custom tile controls accept keyboard focus and can be activated with Tab + Space/Enter; all non-essential motion (toasts, home overlay, favicon fades, hover and press scaling) degrades to instant transitions under the system Reduce Motion setting.

---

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
