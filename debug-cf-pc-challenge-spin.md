# Debug: cf-pc-challenge-spin

## 症状
v0.17.12 安装后，PinBar PC（桌面设备档）模式下访问 sis001.com，Cloudflare Turnstile 挑战页仍永久转圈；移动档可通过。用户要求后台实测定位。

## 环境
- macOS WKWebView（PinBar v0.17.12 build 57，已装 /Applications）
- 目标站：https://sis001.com/forum/home.php（Cloudflare Managed Challenge）
- 桌面档 UA：Windows NT 10.0 Chrome/129（DevicePresets）
- v0.17.12 修复：desktopPlatform("Win32") 注入主帧+子帧

## 证据位置
- DEBUG_EVIDENCE_DIR: /tmp/pinbar-debug/cf-pc-challenge-spin
- NDJSON: GET http://127.0.0.1:7777/logs
- 探针工具（非业务代码）: /tmp/pinbar-cf-probe/（swiftc 编译，独立 Cocoa+WKWebView，复刻 App 注入配置，指纹经 WKScriptMessageHandler→原生 curl 上报）

## 假设（可证伪）
- H1 platform 脚本未在真实挑战上下文生效：用户实际生效 UA 不是 Windows 档（站点级 UA 覆盖/全局自定义 UA），或脚本未覆盖挑战 iframe。观察点：探针 Run1 中 challenges.cloudflare.com 帧上报的 navigator.platform。
- H2 platform 已生效但 Chrome UA 仍有其他指纹矛盾：vendor=""、plugins.length=0、window.chrome 缺失等 Chrome 特征缺失，CF 判负。观察点：Run1 转圈但 Run2（补齐 Chrome 特征）通过。
- H3 非环境拒绝而是交互挑战：CF 对桌面档下发复选框点击挑战，"转圈"实为等待点击；移动档免交互。观察点：Run1 全程无自动通过也无失败标记，widget 停留在可点击复选框态。
- H4 网络层拦截：隐私/广告规则或 TLS 指纹阻断 challenges.cloudflare.com 遥测。观察点：探针（无规则）仍转圈 → H4 弱化；转圈且探针加载 iframe 资源失败 → H4 强化。
- H5 可见性/焦点信号：后台窗口 document.hasFocus()=false 或 visibilityState 非 visible，Turnstile 拒绝自动完成。观察点：窗口前台化前后行为差异。

## 进度
- [x] Step1-2 假设与记录
- [ ] Step3 探针构建（插桩/复现工具）
- [ ] Step4 Run1 复现（当前 App 行为）
- [ ] Step5+ 证据分析 → 最小修复 → pre/post 对比

## 结论（Evidence Gate）

| 假设 | 结论 | 证据 |
|---|---|---|
| H1 platform 脚本未生效 | REJECTED | Run1b 挑战页主帧帧指纹 `platform=Win32, platformFix=true`，v0.17.12 修复确实生效 |
| H2 vendor/plugins/window.chrome 缺失 | REJECTED | Run2 补齐三项后仍 `请稍候…` |
| H3 交互挑战等待点击 | PARTIALLY CONFIRMED | Run1 截图为可交互复选框态（75s 未自动过）；点击实验因 widget 白屏未渲染未能执行 |
| H4 网络层拦截 | REJECTED | 探针无任何拦截规则，无 navigation-failed，主帧/页面加载正常 |
| H5 可见性/焦点 | CONFIRMED(信号)，非唯一根因 | 窗口被遮挡时 `vis=hidden/focus=false`；但前段 visible+focus 期间桌面档仍未通过 |
| H7 UA 版本过旧(129) | REJECTED*（脏 IP 下） | Run3 换 Chrome/143 仍 `请稍候…`；版本号仍作为卫生项升级 |
| H8 userAgentData 缺失 | INCONCLUSIVE（IP 已污染无法区分） | Run6 补桩仍卡死 |
| H10 IP 信誉主导 | CONFIRMED | mobile-control 第 3 轮自动通过（final-title=论坛标题），第 7 轮同 UA 卡死；完全自洽的 safari-native 也卡死 |

**根因**：该站点 CF Managed Challenge 的难度由 UA 类别 + IP 信誉共同决定——iPhone UA（移动档）在 IP 尚可时自动通过；所有桌面 UA（含真实 Safari）要求交互/深度挑战，且 JS 指纹补齐无法改变挑战路径；连续失败会把共享出口 IP 的信誉耗尽，此后连移动档也转圈。「移动能过、PC 转圈」= 移动档挑战难度低 + PC 档失败拖累 IP 的组合结果。

**代码增量（证据支撑的卫生修复）**：DevicePresets 桌面 UA Chrome/129(2024)→Chrome/143（当前主线版本），消除「过旧版本 UA」这一客观风险信号。

**探针环境**：/tmp/pinbar-cf-probe（独立工具，非项目代码）；证据 /tmp/pinbar-debug/cf-pc-challenge-spin/*.ndjson + 截图。

progress_status: verified (root cause identified; JS-layer fix cannot change CF challenge tier)
