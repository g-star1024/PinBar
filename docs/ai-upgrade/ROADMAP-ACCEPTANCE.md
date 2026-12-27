# PinBar AI 升级任务与验收报告

启动日期：2026-12-17

基线：v0.11.5 (36)，commit `5cb3866`

目标：从“模型聊天 + 文件/Shell Agent + 外部工具目录”升级为“浏览器任务 Agent + 个人知识助手”。

## 验收口径

- **已实现**：代码已合入，有对应自动化测试或可重复的本地验证。
- **待真实验收**：需要真实云端模型、真实网站、用户账号或人工判断；不以 mock/scripted 测试冒充成功率。
- **未完成**：尚未实现，不得在 UI、CHANGELOG 或发布说明中宣称可用。
- **规则通过率**只衡量本地确定性检查；**任务成功率**必须记录真实模型与人工接管结果。
- 所有网页、文件、MCP 和第三方技能返回内容均按不可信数据处理；秘密不得进入模型上下文、基准指标或日志。
- 各版本历史章节中的“未完成 / 限制”记录该版本发布时的状态；后续是否已关闭，以顶部四阶段核对表和“v0.17 进行中：剩余任务关闭记录”为准。
- 标记“进行中/未发布”的代码与测试不计入已安装版本，也不写入 Release 完成结论。

## 总任务板

| 阶段 | 范围 | 状态 | 发布 |
|---|---|---|---|
| v0.12 | CLI 收缩、浏览器只读桥、表格导出、技能索引、50+ 技能目录、评测基线 | 已发布并安装 | v0.12.0 (37) |
| v0.13 | 受控网页动作、一次性授权、审批、元素句柄、审计 | 已发布并安装 | v0.13.0 (38) |
| v0.14 | 本地访问/知识索引、记忆中心、技能依赖门控、MCP 风险审批 | 已发布并安装 | v0.14.1 (40) |
| v0.15 | Recipe、执行白名单、检查点、模型路由/预算、一次性截图理解 | 已发布并全新安装 | v0.15.1 (42) |
| v0.16 | 密码自动保存、显式网页保存、跨空间检索、费用预算、视觉/跨标签补齐、云端评测 | 已发布并全新安装；真实网站 E2E 未闭环 | v0.16.1 (44) |
| v0.17 | 本地语义检索、手动加密知识同步、窄范围命令隔离、受限续跑、定时复核提醒、MCP resources/prompts、评测语料扩充及表格表头修复；v0.17.3 增加浏览器 CSV 密码导入、收藏状态与弹层反馈修正；v0.17.4 修复首页与标签布局，v0.17.5 修复设备切换脚本残留和 popover 锚点，v0.17.6 修复 AI 悬浮按钮鼠标命中，v0.17.7 移除移动视口动态 body zoom，v0.17.8 修复设置侧栏折叠布局并将入口移至底部版本行，v0.17.9 修复无预先会话时输入内容无法首次发送，v0.17.10 允许锁定时浏览/搜索密码目录并支持确认后的锁定网页填充 | v0.17.10 已发布并全新安装，本地全量 425 项测试及 Release CI 均通过；v0.17.9 已发布并全新安装，本地全量 420 项测试及 Release CI 均通过；v0.17.8 已发布并全新安装，本地全量 419 项测试及 Release CI 均通过；v0.17.7 已发布并全新安装，真实已登录 X 的 430↔1150pt 合成拖拽重排及 430pt AI 悬浮按钮打开/关闭已复核；物理鼠标手感、其他真实网站/账号、真实导出、独立 Agent、真实 MCP、技能转正和其余人工 UI 验收仍未闭环 | v0.17.10 (55) |

### 原始四阶段（阶段 0–3）落地核对

| 原始阶段 | 已落地 | 未全部闭环的部分 | 当前结论 |
|---|---|---|---|
| 阶段 0：真实任务评测优先 | **v0.17 工作区已扩至 24 项**，保留原 18 个 ID；六级验收通道分类、旧结果 JSON 兼容；3 个真实 WKWebView 本地 fixture E2E 已通过；真实云端 run `20261217-140529` 的 17 个规划/安全探针成功、0 失败，另 7 项走本地 XCTest 通道 | 24 项语料已达到早期 20–30 项目标，但新增通道分类和云端探针不等于逐项执行成功；真实公开站/登录态网站、原浏览器/写入任务的真实 E2E/审批仍未系统执行，没有真实任务成功率、人工接管率和完整成本数据 | **部分完成**：语料规模和本地 E2E 已补齐，真实任务验收未完成 |
| 阶段 1：浏览器只读与受控动作 | 页面/标签读取、快照、结构化点击/填写/选择、一次性授权、域名/快照绑定、审计、跨标签切换执行；v0.16 补齐截图格式与压缩 | 真实登录态、复杂 iframe/Shadow DOM、富文本/无限滚动、验证码、支付/发送/授权及人工接管未系统验收 | **主干已实现，真实验收未完成** |
| 阶段 2：技能自动发现、信任分级与质量提升 | 技能索引按任务渐进披露，区分内置审查技能与用户导入技能的指令信任语义，展示依赖并进行能力门控；共 56 个目录 | 49 个新增技能仍为 experimental，尚未逐项执行真实任务、记录证据并转正；目录数不等于已验证自动化能力 | **机制已落地，技能质量验收未完成** |
| 阶段 3：本地知识记忆与 MCP 生态 | 书签/下载等本地索引、可选访问/会话索引、记忆中心、显式网页正文保存、跨空间检索；**v0.17 工作区新增 NaturalLanguage 本地中文句向量混合检索、手动加密知识文件同步与 `run_command` 工作区隔离**；MCP 工具发现/调用、resources/prompts 读取与逐次审批、风险审批 | CloudKit/多设备自动同步、MCP sampling/服务端反向请求、全 App/MCP/WKWebView 强沙箱未实现；本地向量不是云端 Embedding，也不证明跨语言语义质量；MCP 风险启发式不能替代权限分析或沙箱 | **本地知识与工具接入主干已落地，手动同步、语义检索、resources/prompts 和窄命令隔离已补基础能力；自动同步与完整权限隔离未完成** |

**总判断：原始四阶段的产品主干均已有实现，但“四阶段全部落地并验收”不成立。** v0.17 工作区已补上语义检索、手动加密知识合并、受限安全续跑、定时复核提醒和生产命令隔离；完整执行图/页面快照恢复、无人值守写操作、通用撤销和 CloudKit 自动同步等增强项仍不能标记为已实现。

---

## v0.12 — 看懂网页与技能发现

### 任务清单

- [x] 移除 CLI-Anything 107 条目、随包 harness、设置入口、专用运行器与测试。
- [x] 保留通用 Agent 的文件/命令工具及审批；不把它们宣传为浏览器自动化。
- [x] 新增浏览器只读协议、活动面板注册和标签列表。
- [x] 提取标题、无查询参数 URL、选中文字、可见正文、链接和表格。
- [x] 后台标签使用最近内存缓存，并标记可能过期；不后台切换标签。
- [x] 限制正文、选中文字、链接、表格数量与字节数；遮盖密码/密钥样式文本。
- [x] 网页数据使用 `trusted="false"` 包裹，并注入提示注入安全规则。
- [x] 悬浮窗提问读取当前页；独立助手仅在页面意图或技能需要时读取。
- [x] Agent 注册 `browser_list_tabs` / `browser_read_page` 只读工具。
- [x] 未选择工作目录时使用空间内 `AIWorkspace`；文件/Shell 策略不变。
- [x] 技能元数据接入 Agent，按任务相关性选择最多 20 条索引；正文按需加载。
- [x] 区分审查内置技能与用户导入技能的指令信任语义；不执行技能脚本。
- [x] 解析并展示分类、实验状态和工具依赖。
- [x] 新增 49 个原创技能，总计 56 个目录；新增项均为 experimental。
- [x] 表格本地导出 CSV / 最小 OOXML XLSX，不经过模型改写。
- [x] 建立 18 项阶段任务语料与本地指标存储；修复日期编解码不一致。
- [x] 全量 XCTest 与 UI 回归通过：316 项、0 failures；更新后的悬浮窗建议交互定向测试另跑 1 项通过。
- [ ] 真实 WKWebView 多标签缓存验证（已验证当前 WKWebView DOM 提取；后台标签缓存仍需多标签 UI 验收）。
- [ ] 真实云端模型任务抽样：总结、翻译、表格、多标签、提示注入。
- [x] 更新 CHANGELOG、版本号、发布校验、tag、GitHub Release、安装包。

### 自动化证据

- `BrowserAIBridgeTests`：秘密遮盖、UTF-8 截断、不可信页面包裹、查询参数移除、意图识别、任务语料、指标持久化。
- `TableExportTests`：CSV 转义/BOM、XLSX ZIP 结构、XML 转义、空表拒绝。
- `BundledSkillCatalogTests`：App Bundle 至少 50 个有效技能、无解析失败、索引不注入全部正文。
- `BrowserExtractionJavaScriptTests`：真实 WKWebView DOM 提取、表格读取、密码/卡号不进入字段值。

### 限制与未完成项

1. 没有云端模型任务成功率；scripted tool-call 测试不能代表模型自主选工具能力。
2. 后台标签只读取切换/导航时缓存的标题、URL 和已有正文；未访问或未缓存的标签不能读取正文。
3. 尚不支持点击、输入、导航等 Agent 网页动作。
4. `history-recall`、`saved-page-qa` 等依赖 `local.index` 的技能在 v0.14 前只是工作流文档，不应视为对应产品能力已经存在。
5. XLSX 写出器使用无压缩 ZIP；仍需使用 Excel/Numbers/LibreOffice 做至少一次真实打开验证。
6. 56 是技能目录数，不是 56 个通过真实任务验证的自动化能力，也不是 56 个 CLI。

### 发布验收

- 版本：0.12.0 / 37。
- 全量测试：316 项、0 failures，TEST SUCCEEDED；另跑更新后的悬浮窗 UI 定向测试 1 项通过。
- CI / Release：run `49952219225` success；https://github.com/g-star1024/PinBar/releases/tag/v0.12.0
- SHA-256：`f78335202b8623088bad7eeb90616bc3693316dfbd7a798cb0a87cab0990f24d`（与 Release API digest 一致）。
- 安装验证：App 0.12.0 (37)、codesign 校验通过、包内 56 技能/提取 JS/无 CLI 资源；已备份 0.11.5 并安装启动。

---

## v0.13 — 受控操作网页

### 已实现并验证

- [x] `browser_snapshot` 与 `browser_act` 结构化工具；模型不能提交任意 JavaScript。
- [x] 导航、标签、滚动、等待、点击、填写、选择动作。
- [x] 元素句柄绑定快照、URL、导航版本；页面变化后要求重新快照。
- [x] 滚动/等待直接执行；其他非只读动作逐次审批。
- [x] 一次性授权令牌绑定域名、URL、目标、快照和填写值 SHA-256；不可重放。
- [x] 密码、验证码、支付、身份字段阻断；高危目标额外警示； CAPTCHA 接管结果。
- [x] 审计查看/清除；不记录填写值、URL 查询参数或正文。
- [x] 策略、令牌、审计单元测试与真实 WKWebView 填写/选择/点击/失效测试。
- [x] 全量 324 项 XCTest、0 failures。

### 仍需真实验收 / 限制

- [ ] 真实云端模型是否稳定选择 snapshot → act → observe，尚无成功率数据。
- [ ] 真实网站的登录态、复杂 iframe/Shadow DOM、富文本编辑器、无限滚动和反自动化场景尚未系统验收。
- [ ] 跨标签动作目前只允许当前标签；后台标签不能直接操作。
- [ ] 尚无通用动作取消器；等待最长 10 秒，网络导航由 WebKit 管理。
- [ ] 尚未实现任务级检查点和撤销；删除/支付等高危动作只能靠事前阻断与确认，不提供“自动撤销”承诺。

### 发布验收

- 版本：0.13.0 / 38。
- 全量测试：324 项、0 failures。
- CI / Release：run `49954791750` success；https://github.com/g-star1024/PinBar/releases/tag/v0.13.0
- SHA-256：`c0593c002df61058d4142a92ee017e3b1d865fb52954dc898c510e48d08f3858`。
- 安装验证：App 0.13.0 (38)、包内 AI 资源检查通过、已备份 0.12.0 并安装启动。

## v0.14 — 本地知识与可信生态

### 已实现并验证

- [x] 书签、下载元数据、可选访问记录和可选会话摘录的本地词法索引；中文二元分词、来源/时间过滤、持久化、删除和清空。
- [x] 访问记录默认关闭、域名排除、URL 去查询参数；会话索引默认关闭。
- [x] 记忆中心：显式添加、逐条删除、清空；秘密样式拒绝；模型添加记忆需审批。
- [x] `knowledge_search` / `memory_list` / `memory_add` 工具与普通助手召回意图门控。
- [x] MCP 工具风险策略：未知/写操作默认审批，明确只读且描述无高危含义可免审批。
- [x] 技能索引展示能力依赖；当前浏览器、本地索引、记忆和文件能力均有注册。
- [x] 全量 329 项 XCTest、0 failures。

### 限制与后续

- [ ] 尚未实现网页正文自动归档、向量/语义检索、跨设备同步和保存页面全文问答；`saved-page-qa` 仍需显式保存正文数据源后才能形成完整闭环。
- [ ] 知识索引按当前 `SpaceContext.dataDirectory` 隔离，但尚未提供跨空间统一检索。
- [ ] MCP 风险策略基于名称/描述启发式，不能替代服务器权限、参数级数据流分析或沙箱。
- [ ] 50+ 新技能仍是 experimental 工作流目录；尚未逐项完成真实任务评测和转正。
- [ ] 全量测试第一次运行时 WebDAV 测试出现一次异常退出，单测重跑通过；第二次全量 329 项全部通过。该偶发问题需继续观察。

### 发布验收

- 版本：0.14.0 / 39 的提交遗漏普通助手接入与文案文件；不改已有 tag，另发 0.14.1 / 40 补齐。
- 全量测试：329 项、0 failures（第二次完整运行，包含后续补齐的工作区文件）。
- v0.14.0 CI：run `49957665624`；该 tag 对应源码不完整，不作为最终推荐安装包。
- v0.14.1 CI：run `49958216153` success；Release：https://github.com/g-star1024/PinBar/releases/tag/v0.14.1
- SHA-256：`00fe4f73d6e8828971dada95782768693ade78c76008f57ab3cf8e5a2d680a5c`（与 Release API digest 一致）。
- 安装验证：App 0.14.1 (40)、codesign 与 AI 资源检查通过；已备份 0.13.0 并安装启动。
- 下载备注：一次错误的断点续传曾把临时文件截断为 0 字节；删除临时文件后完整重下并通过大小、SHA-256、文件类型和挂载检查。未将该临时空文件用于安装。

## v0.15 — 可复用工作流与优化

### 已实现

- [x] Recipe 的新建、持久化、列表、删除、回放确认；Agent 页可把当前目标、请求过的工具和活动域名预填为草稿，由用户补全步骤。只保存目标、步骤说明、域名/工具和验证文本。
- [x] 保存时拒绝疑似秘密；不保存表单填写值、Cookie、正文、截图或模型消息。
- [x] 工具白名单同时过滤模型工具定义和编排器实际执行；未授权调用不会进入工具实现。
- [x] 域名白名单覆盖页面读取、标签列表、元素快照、动作 URL、当前页和主框架导航；子资源不受主框架限制。
- [x] 受限回放禁用无法预知目标的前进/后退；结束、失败或取消时清除浏览器临时作用域。
- [x] 脱敏检查点记录工具名、结果、轮次和时间，最多保留 300 条；不记录参数和输出正文。
- [x] 轮数、时间、输入/输出 token 预算，可在模型路由窗口调整，在下一次模型请求前停止；同一轮的 usage 与 completed 快照合并不重复计数。
- [x] 可选经济/强规划/视觉 Profile 的 **Agent 任务**路由；各 Profile 独立从 Keychain 取密钥，未配置时回退当前模型。普通聊天不自动路由。
- [x] 当前 WebView 截图、预览、发送确认；OpenAI-compatible data URL 图片请求，一次性附件不写入会话 JSON，不随工具轮次重复发送。

### 明确未完成 / 不能宣称

- [ ] 真实云端模型 18+ 任务验收未执行；没有真实模型任务成功率、平均人工接管率或真实成本数据。
- [ ] 真实网站登录态、跨标签、复杂 iframe/Shadow DOM、验证码、支付/提交和人工审批未做系统验收。
- [ ] Recipe 不是“录制点击后无人值守运行”的宏；步骤由模型重新理解，页面变化仍可能失败，所有浏览器写操作重新审批。
- [ ] 没有通用任务状态快照、中断后续跑、跨标签恢复或外部动作撤销；检查点仅用于审计元数据，不是事务日志。
- [ ] 没有任务轨迹视频/截图回放、任意时间旅行、定时执行或跨设备同步。
- [ ] 费用单价没有产品配置入口；`AIModelPricing` 可供调用方注入，但默认不估算费用，也不提供虚构价格。
- [ ] 截图仅适配 OpenAI-compatible 消息格式；Anthropic 遇到图片会明确报 invalidRequest，不表示已经支持视觉。
- [ ] 截图没有自动压缩或 OCR 预处理；发送前必须人工确认，大图可能增加 token/费用。
- [ ] 56 个技能目录中 49 个仍为 experimental，不能视为 56 个已验证自动化流程。

### 发布验收

- 版本：0.15.0 / 41 完成 340 项全量测试；发布前自查发现共享助手回放入口与新标签作用域问题，tag 不动，另发 0.15.1 / 42。
- 定向测试：Recipe / 预算 / 路由 / 图片协议与编排器白名单共 11 项通过。
- v0.15.0 全量测试：340 项、0 failures（2026-12-17，Debug x86_64，CODE_SIGNING_ALLOWED=NO）；`TEST SUCCEEDED`。结果包保存警告未影响测试执行。
- v0.15.1 全量测试：最终候选源码 340 项、0 failures，`TEST SUCCEEDED`；覆盖回放共享窗口修复、新标签/下载导航守卫和失效路由 Profile 回退的编译与既有回归。
- 兼容性修复：`maxRounds` 显式参数继续优先于预算默认轮数，原有最大轮数测试通过。
- v0.15.0 CI / Release：run `49964694665` success，https://github.com/g-star1024/PinBar/releases/tag/v0.15.0 。该版本存在发布前自查发现的回放入口/新标签作用域缺陷，**由 v0.15.1 替代，不推荐安装**；tag 未移动。
- v0.15.1 CI / Release：run `49966360758` success；https://github.com/g-star1024/PinBar/releases/tag/v0.15.1
- v0.15.1 SHA-256：`3e2994b6a5aff5030efc337bca0453c02f183bf3fc485bd41e85fdd189cf7601`，大小 11,577,856 字节，与 Release API digest/size 一致。
- v0.15.1 安装验证：DMG 挂载后 codesign、AI 资源检查、0.15.1 (42)、x86_64 + arm64 均通过。首次覆盖安装因 `ditto` 不删除旧 bundle 中的 `CLIAnything` 资源而导致签名/资源检查失败；退出 App、删除 `/Applications/PinBar.app` 后从同一已验证 DMG 全新复制，签名与资源检查通过并成功启动。用户数据未删除。
- 最终结论：本地能力与安全边界可按上述范围验收；真实云端成功率和真实网站兼容性仍需单独的人工/真机基准，不以脚本化测试代替。

## v0.16 — 未闭环项处置与新增需求

### 已在 v0.16 补齐

| 原缺口/新需求 | 落地证据 | 边界 |
|---|---|---|
| 密码自动存储开关 | 密码设置页独立开关，默认关闭；`saveNewAccountPending` 仅自动新增同站同用户名不存在的账号 | 已有账号改密不静默覆盖；锁定时拒绝；真实网站表单兼容性仍待验收 |
| `saved-page-qa` 缺少正文来源 | Agent 页“保存网页”，确认后保存 48 KB 正文、去查询参数 URL、秘密遮盖、同 URL 稳定更新 | 仅用户显式保存，不自动归档全部浏览 |
| 跨空间统一检索 | `KnowledgeIndexStore.searchAllSpaces` 与工具 `all_spaces`，返回空间 ID | 默认当前空间；只有用户明确要求才跨空间；不跨空间写删 |
| 任务费用预算 | 用户单价、费用上限、Profile 持久化与 token usage 估算 | 不是实时价格表或最终账单；usage 缺失时不能可靠估算 |
| 截图压缩与 Anthropic 格式 | 最长边 1600、JPEG；OpenAI `image_url` 与 Anthropic base64 block | 模型是否支持视觉仍由供应商/账号决定；真实视觉效果未验收 |
| 跨标签动作 | 指定后台标签时先切换、等待 WebView 恢复，再执行快照/动作 | 不并发操作隐藏 WebView；复杂恢复场景仍需真实网站验收 |
| 云端 18+ 任务执行器 | `AICloudTaskEvaluator` 覆盖 18 项，区分 cloud probe、browser E2E、人工审批和本地预算；结果不含回答正文 | 云端规划/安全响应不等于真实浏览器任务成功 |
| 通用取消口径更正 | Orchestrator 已取消模型流、工具与审批等待，并有 cancelled 终态 | 不能撤回已经产生的外部副作用 |

### 仍未落地或不能宣称完成

| 项目 | 状态与原因 | 关闭条件 |
|---|---|---|
| 真实云端 18+ 任务成功率 | **云端探针已完成，浏览器 E2E 未完成**：run `20261217-122229`，模型 `ark-code-latest`，17/17 真实云端规划/安全探针通过本地规则、0 请求失败；1 项预算由 XCTest 覆盖；输入 2,231 / 输出 15,811 tokens，平均延迟 20.95 秒；14 项浏览器 E2E/审批仍待真实环境。结果文件仅指标与脱敏备注，不含回答正文 | 真实网站/账号中执行完整 Agent 工具链和人工审批后，才能报告端到端任务成功率与人工接管率 |
| 真实网站登录态、跨标签复杂页面、iframe/Shadow DOM、验证码、支付/发送/授权 | 未进行真实账号与人工操作验收；测试不能替代 | 用户提供可授权测试站点/账号并逐项人工确认；不得使用真实支付或敏感生产数据冒险 |
| Excel/Numbers 实际打开、格式与公式兼容 | 已有 CSV/最小 OOXML XLSX 导出代码和测试，但未在 Excel/Numbers 人工打开验收 | 用真实 Office 应用打开导出文件并检查中文、表格、公式/格式；不虚构结果 |
| 56 个技能全部转正 | **未转正**：49 个 experimental 已完成静态资格预审，7 个上游技能未写 maturity（解析为 unreviewed）；没有可归因到具体 `SKILL.md` 的真实任务证据 | 按技能显式激活并记录正文哈希、任务、工具链、断言/评分和重复结果后，才能逐项调整 maturity |
| 向量/Embedding 语义检索 | 未实现；当前为本地词法与中文 bigram | 需要明确模型/Embedding 供应商、索引迁移、删除与重建测试 |
| 自动跨设备同步 | **iCloud/CloudKit 等自动同步未实现**；v0.17 已实现手动加密知识文件导出/导入、LWW 合并、墓碑和冲突副本，不包含 Recipe/设置/浏览器会话自动同步 | 自动同步仍需后端、冲突解决、删除语义、迁移和多设备实测；手动文件迁移不能称为自动同步 |
| MCP 高级能力与完整强沙箱 | v0.17 已实现 resources/prompts 的 list/read/get；`run_command` 有窄范围 Seatbelt 隔离。**sampling、服务端反向请求、resource templates、订阅及整个 App/全部工具的强沙箱仍未实现** | 需独立协议实现、权限模型与安全测试；风险启发式和 `run_command` 子进程隔离都不是全 App 沙箱 |
| 通用任务状态快照、中断续跑、任意时间旅行 | v0.17 仅保存脱敏目标、工作目录、工具名、固定 outcome、轮次、终态和 `resumeOf`；**完整执行图、页面/标签状态恢复和任意时间旅行未实现** | 需可恢复执行图、页面/标签状态与幂等边界；外部动作不可自动重放 |
| 任意外部动作撤销 | **无通用安全实现**：已发送消息、订单、支付、授权、删除等取决于第三方是否提供撤销/退款/恢复 API | 只能在具体站点/工具明确支持时实现特定补偿；当前以事前审批、审计和本地备份降低风险 |
| 无人值守定时 Recipe | **未实现**；当前定时功能只是到点人工复核提醒，错过超过 5 分钟不补跑，不会自动执行 | 需独立后台调度、权限有效期、审计、紧急停止和真实无人值守验收；人工复核提醒不能称为自动回放 |

### v0.16 验收

- 新增定向测试：26 项、0 failures。
- v0.16.1 最终候选源码全量测试：347 项、0 failures，`TEST SUCCEEDED`；结果包保存与 WKWebView 测试环境警告未影响最终成功结论。
- 真实云端评测：18 项全部纳入，17 次真实模型请求均成功且本地规则通过，0 请求失败；1 项预算由 XCTest 覆盖。14 项浏览器 E2E/审批未执行，`browserE2ESucceeded = 0`。结果 `~/Library/Application Support/PinBar/AI/benchmarks/cloud-20261217-122229.json`，已检查不含模型回答正文或 API Key。

#### 发布记录

| 版本 | 源码 / CI | Release 与 DMG | 结论 |
|---|---|---|---|
| v0.16.0 (43) | commit/tag `d61ca87`；Release workflow run `49973851224` success | https://github.com/g-star1024/PinBar/releases/tag/v0.16.0 ；11,773,349 字节；SHA-256 `2961f0dd10c558398d32c998e13553f70bb840d0b192ffc9c72985a5393e4958`，与 Release API 一致 | 已发布；云端评测器缺少单项有界等待与进度输出，由 v0.16.1 替代，tag 未移动 |
| v0.16.1 (44) | commit/tag `1faffca`；Release workflow run `49975146348` success | https://github.com/g-star1024/PinBar/releases/tag/v0.16.1 ；11,778,311 字节；SHA-256 `9292b342139c9b79b9b09d0bfdd72666f27da836763402b204dd776737f63c6c`，与 Release API 一致 | **当前推荐版本，已全新安装并启动验证** |

#### v0.16.1 安装证据

- 从 Release URL 完整下载至新的临时文件 `/tmp/PinBar-0.16.1-verified.dmg`，未使用断点续传；实际大小和 SHA-256 均与上表一致。
- DMG 挂载后：`codesign --verify --deep --strict` 通过；`lipo -archs` 为 `x86_64 arm64`；Info.plist 为 0.16.1 / 44。
- `Tools/verify_ai_resources.py` 通过：skills=56、experimental=49、提取 JS 存在、无 CLI 残留。
- 已将旧版 0.15.1 (42) 备份至 `/tmp/PinBar-0.15.1-pre-v0161.app`，退出旧进程后删除 `/Applications/PinBar.app`，再从同一已验证 DMG 全新复制，避免旧 Bundle 残留。
- 安装后的 `/Applications/PinBar.app` 再次通过签名与资源检查；使用 `open -n` 启动，并通过进程列表确认实际可执行文件为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。LaunchServices 曾复用一个 Xcode Debug 实例，该重复实例在确认安装版运行后退出，未将 Debug 进程计作安装证据。
- 未删除或重置 Keychain、密码库、浏览器 Profile、会话、书签、下载及其他用户数据。

**发布结论：v0.16.1 的构建、发布、完整性和安装验证通过；这不等于真实网站端到端任务、Excel/Numbers 或全部技能验收通过。**

---

## v0.17 进行中：剩余任务关闭记录

> v0.17.0 (45) 已由 commit `2c7b9589af3bfa6d5b7daf8bd47b3daa7f0c8cf0` 发布并完成 DMG 校验与 `/Applications` 全新安装；详见本节末尾发布记录。真实网站、登录态、真实 MCP、Numbers 和人工 UI 点击等仍按下方“未闭环项”单独追踪。

### 已实现并通过本地测试

| 项目 | 当前实现边界 | 验证证据 |
|---|---|---|
| 评测语料扩充 | 24 项、原 18 个 ID 不变；新增本地提取、显式保存、跨空间、费用、恢复元数据和截图任务；区分 cloudProbe/localFixtureE2E/xctest/manualWebsite/manualApproval/manualLocalData | `CloudEvaluationTests`、`BrowserAIBridgeTests` 通过；mock 仅验证适配器，不产生云端成功率 |
| 本地浏览器 fixture E2E | 独立非持久 WKWebView + 自定义 scheme，覆盖公开正文/表格/秘密字段隔离、草稿填写与下拉选择不提交、普通链接导航和旧句柄失效 | `LocalFixtureE2EJavaScriptTests` 3 项通过；不是真实网站或登录态证据 |
| 秘密字段正文泄漏修复 | 读取可见正文时临时遮蔽敏感 input/textarea 的当前值，同步恢复，不派发 input/change；聚焦字段仍只返回空值元数据 | 上述 fixture 验证密码与卡号不进入 text/JSON，读取后原值和焦点保持 |
| 本地语义/混合检索 | NaturalLanguage 本地中文句向量，默认 `semantic=false`；显式开启后与词法结果做 RRF 融合；向量按内容哈希、模型和维度复用，更新/删除/清空同步失效；跨空间仅显式请求且其他空间只读 | `SemanticKnowledgeTests` 含本机中文 embedding smoke、持久化、过滤、更新、删除、只读和跨空间枚举；无外部 Embedding 请求 |
| 安全续跑记录 | 独立 `AI/tasks/recovery.json`，保存脱敏目标、recipeID、工作目录、轮次、工具名/outcome、终态和 `resumeOf`；不保存工具参数/输出、网页正文、截图或模型回答；疑似秘密目标不保存 | `TaskRecoveryScheduleTests` 14 项及 `AgentCoreTests.testOrchestratorRecordsRecoveryMetadataAndCompletedTerminal` 通过 |
| 受限续跑交互 | 启动时把遗留 running 标为 interrupted；用户确认后创建新尝试，先只读核查、禁止自动重放写入、旧审批不复用；Recipe 被删除时阻止无约束续跑；恢复前核对当前与记录的工作目录，不一致则阻止，旧记录缺目录时须确认使用当前目录；非空但不安全的目标覆盖会阻止启动/恢复，不回退旧目标 | 数据层、路径规范化和编排器测试通过；完整 UI 点击和真实模型续跑尚未验收 |
| Recipe 定时复核提醒 | 15/30/60/360/720/1440 分钟间隔；运行中到点弹出复核入口；每个周期只提醒一次；超过 5 分钟错过窗口跳过，启动不补跑；删除 Recipe 后计划失效 | `TaskRecoveryScheduleTests` 含到期一次、过期、启动跳过、禁用、持久化和非法间隔；实际通知/UI 尚未人工验收 |
| MCP resources/prompts | 新增 `mcp_list_resources`、`mcp_read_resource`、`mcp_list_prompts`、`mcp_get_prompt`；只访问已连接服务器、不自动连接；沿服务器游标拉取完整元数据后，以 `offset` 在每个服务器的本地完整数组上分页，单窗口最多 100 条；严格拒绝未知/非法参数；跳过 blob，文本限 48KB；read/get 每次人工审批，get prompt 的完整字符串参数和长 URI/名称进入可滚动审批详情；不实现 sampling、反向请求、templates 或订阅 | `MCPResourcesTests` 7 项及既有 `MCPTests` 通过；覆盖 offset、负数/布尔 offset、未知字段、重复游标和完整审批摘要；仅 Fake transport，未验证真实第三方 MCP 服务 |
| 手动加密知识同步 | 导出/导入当前空间的已保存页面与全部 Memory（含墓碑）；绑定 spaceID，使用 PBKDF2-HMAC-SHA256 600,000 次和 AES-256-GCM；32 MB 明文上限；`updatedAt` LWW、旧副本不能复活删除、同时间冲突保留 local 并生成稳定 remote 副本；完整校验和合并计划在写入前完成 | `KnowledgeSyncTests` 9 项通过，覆盖错误密码/损坏包/跨空间/重复导入/冲突/墓碑和损坏 Memory 防覆盖；不是 CloudKit 自动同步，不同步密码、会话、书签、下载、对话、Recipe 或设置；两个 JSON store 的磁盘提交不是跨文件系统事务 |
| `run_command` 工作区隔离 | `/usr/bin/sandbox-exec -p` 仅作用于 Agent shell 子进程；生产 Registry 默认 `.workspaceIsolated`，用户可在工作目录卡显式关闭，关闭需警告确认；工作区读写、有限系统只读路径和必要设备可用，HOME/TMPDIR/cwd 规范化到工作区，默认拒绝网络；sandbox-exec 缺失时启动失败而非静默退回非隔离执行 | `CommandSandboxTests` 9 项通过，含区外合成秘密不可读/不可写、HOME/TMPDIR、超时、取消、偏好，以及真实本地 TCP listener：compatible 可连接、isolated 连接被拒绝且监听器无新增连接；未覆盖所有协议/外部网络，也不等于 App Sandbox、MCP、文件工具或 WKWebView 沙箱 |
| 跨空间只读枚举与损坏文件保护 | 显式 `all_spaces` 使用校验后的 UUID 注册表目录；其他空间以只读实例搜索，不写向量/索引；恢复/调度 JSON 解码失败时禁止覆盖；任务上限优先淘汰旧终态记录，不清空运行中任务 | 新增跨空间、只读、损坏文件、终态迁移与上限测试通过；真实多空间数据待验收 |
| Excel 实机打开（部分） | 用真实 `TableExporter.xlsx` 源码生成含中文、逗号、引号、换行、emoji 和公式样式文本的临时工作簿；Microsoft Excel 16.114 实际打开，窗口标题与 A1:D4 使用区域可见，未见修复提示 | `/tmp/pinbar-table-acceptance/PinBar-Excel.xlsx`；ZIP 完整性通过；AppleScript 逐格读取超时，辅助功能不暴露单元格，故只记“已打开+视觉核对”，不记完整自动断言 |

### 全量回归

- 命令：`xcodebuild test -project PinBar.xcodeproj -scheme PinBar -configuration Debug -destination 'platform=macOS,arch=x86_64' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`
- 结果：最终候选源码 **401 tests，0 failures，TEST SUCCEEDED**（Debug x86_64；`PinBarTests.xctest` 与 `All tests` 均为 401/0）。此前 `KnowledgeSyncTests` 9 项、`CommandSandboxTests` 9 项、`MCPResourcesTests` 7 项、`TaskRecoveryScheduleTests` 14 项和 `AgentCoreTests` 23 项定向通过；此次全量运行后未再修改 Swift 源码。
- `Result bundle saving failed ... mkstemp` 与 WKWebView `ProcessAssertion` 是既有结果包/测试环境噪音，最终以测试计数和 `TEST SUCCEEDED` 为准。

### 仍未关闭，不得宣称全部完成

1. **真实网站 E2E**：登录态、复杂 iframe/Shadow DOM、富文本、无限滚动、验证码、支付/发送/授权和人工接管；本地 fixture 不能替代。真实公开表格的后台静态 DOM 与 writer 结构验证见下文，也不等于完整实时网站或 Agent E2E。
2. **真实云端与浏览器成功率**：24 项语料已完成真实云端复测，run `20261217-140529`：`total=24`、`cloudProbeSucceeded=17`、`failed=0`、`blocked=7`，7 项转入本地 XCTest 通道；输入 2,272、输出 16,555 tokens。结果文件为 `~/Library/Application Support/PinBar/AI/benchmarks/cloud-20261217-140529.json`。这 17 项仅是真实云端规划/安全探针成功，`browserE2EPending=17`、`browserE2ESucceeded=0`，不等于真实浏览器任务成功率。
3. **技能转正**：56 个目录中 49 个仍为 experimental，需要逐项真实任务证据。
4. **Office**：Numbers 未安装，未验证；Excel 仅完成一个临时工作簿的打开/视觉检查，未覆盖复杂公式、多表、样式和逐格自动断言。
5. **完整任务快照**：未保存/恢复完整消息、页面/DOM、标签、表单、执行图或外部事务状态；当前只是脱敏元数据 + 新的受限尝试，不支持任意时间旅行或断点重放。
6. **无人值守执行**：当前调度只做到点人工复核提醒；没有实现自动启动、自动审批或定时写入。
7. **通用撤销**：已发送消息、支付、订单、授权、删除等没有通用事务回滚；只能依赖具体平台能力。
8. **自动跨设备同步**：v0.17 仅实现手动加密知识文件导出/导入与合并；没有 CloudKit/iCloud 自动同步、后台多设备推送或密码/Recipe/设置同步。删除墓碑不是立即物理抹除全部历史记录，两个 JSON store 的极端磁盘 I/O 失败也不具备跨文件系统事务保证。
9. **MCP 扩展**：resources/prompts 已实现服务器元数据完整分页、每服务器本地 offset、严格参数校验、48KB 截断、二进制跳过、不可信内容标记、完整审批参数摘要及 read/get 每次审批；sampling、服务端反向请求、resource templates、订阅和真实第三方服务验收仍未完成。未知字段目前在 executor 执行阶段拒绝，read/get 可能先显示审批再失败。
10. **完整强沙箱**：v0.17 的 Seatbelt 隔离只覆盖 `run_command` 子进程，且默认拒绝网络；没有实现 macOS App Sandbox，也没有覆盖 App 自身、其他文件工具、MCP 子进程/网络、WKWebView、密码库或第三方技能。仅验证受控 loopback 与合成区外文件，不证明抵御所有恶意命令、协议或内核逃逸。
11. **跨空间真实验收**：显式 `all_spaces` 的目录枚举已改为校验 ID 的统一注册表路径，并有临时目录测试；尚未在真实多空间数据与权限配置下验收。默认仍只搜索当前空间。
12. **语义质量**：当前是本地中文句向量与固定相似度阈值，未证明跨语言、长网页或复杂问句的召回质量，也未建立用户可调阈值/重建索引 UI。
13. **新增界面手工验收**：知识同步导入/导出面板、“强隔离”复选框及关闭确认、MCP 通用审批详情、恢复工作目录确认和定时提醒尚未逐项进行真实 UI 点击验收；既有 UISnapshot 全量测试通过不能替代这些检查。

### v0.17.0 发布与安装记录（2026-12-17）

- Release commit：`2c7b9589af3bfa6d5b7daf8bd47b3daa7f0c8cf0`；annotated tag：`v0.17.0`，tag target 已核对为同一 commit。
- GitHub Actions run：[`50009530642`](https://github.com/g-star1024/PinBar/actions/runs/50009530642)，`success`；Release：<https://github.com/g-star1024/PinBar/releases/tag/v0.17.0>。
- DMG：`PinBar-0.17.0.dmg`，12,323,370 字节；SHA-256：`e46f9350fea1ee7f5a5522cfcbf7430576718b6dbd74fbe768fa25abacccf943`，与 GitHub Release API `digest` 一致。
- 全新下载路径：`/tmp/pinbar-v017-install.IyqiPd/PinBar-0.17.0.dmg`；`hdiutil verify` VALID。挂载后的 App 通过 `codesign --verify --deep --strict`、`Tools/verify_ai_resources.py`、x86_64/arm64 架构及 0.17.0 (45) 版本检查。
- 旧版 v0.16.1 (44) 已备份至 `/tmp/pinbar-v017-old.LodZWJ/PinBar.app`；退出旧进程后删除整个 `/Applications/PinBar.app`，再从 DMG 全新复制。安装后的签名、资源和版本检查通过。
- 使用 `open -n /Applications/PinBar.app` 启动，验证时 PID 为 35748，可执行文件路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`；未把 Xcode Debug 进程作为安装证据。
- 上述记录只证明构建、资产、安装和启动；不证明真实网站任务成功率、真实云端任务数、登录态、第三方 MCP、Numbers 或全部人工交互已验收。

### v0.17.0 公开测试站首轮实测（2026-12-17）

- 验收范围为无需登录的 `https://the-internet.herokuapp.com/tables`，通过 `pinbar://open?url=...` 打开并分离为独立浏览窗口；未提交表单、未发送消息、未支付或操作生产数据。
- **真实页面聊天通过（有限范围）**：页面覆盖层成功引用当前表格页，真实云端模型正确概括两张表、4 条记录、主要字段以及“未点击 edit/delete”。这只证明“页面上下文 + 云端聊天总结”，不证明 Agent 工具调用或浏览器任务成功率。
- **本地表格导出部分通过，并发现真实缺陷**：导出文件为 `~/Downloads/pinbar-public-tables.xls`。`file` 与 ZIP 校验确认其实际是 Excel 2007+ / XLSX ZIP，包含两个 worksheet；但每张表共 6 行，其中前两行都是 `Last Name / First Name / Email / Due / Web Site / Action`，后 4 行才是公开测试数据。
- 根因是 `BrowserAIExtraction.js` 将选中的表头行同时放入 `headers` 和 `rows`，而 `TableExporter` 又会单独写一次 `headers`。修复后 `rows` 排除同一 `headerRow`，并保留仅含表头的表格；`BrowserExtractionJavaScriptTests` 与 `LocalFixtureE2EJavaScriptTests` 均增加/更新为 data-only rows 断言。
- 保存时辅助功能曾把目标文件名从 `.xlsx` 改为最终的 `.xls`，原因尚未确定；没有证据把它单独定性为产品缺陷，也不影响上述 ZIP 内容与重复表头结论。
- **独立 Agent 尚未完成实测**：从 AI 设置打开 Recipe 面板时为 0 个 Recipe；尝试新建仅供公开验收的 Recipe 时，辅助功能输入和窗口定位不稳定，未保存任何 Recipe，随后已取消草稿。因此没有完成独立 Agent 的真实 `browser_snapshot` / `browser_read_page` / `browser_act`、表单预填、逐次审批、敏感字段阻断或普通链接点击验收。
- 地址栏键盘输入和状态栏右键菜单在 Computer Use 下也出现失败；这些现象可能涉及焦点、输入法或辅助功能事件，未据此宣称相应产品功能损坏。后续仍需稳定的人工/UI 自动化入口和真实任务证据。

### v0.17.1 修复回归（2026-12-17）

- 版本更新为 `0.17.1 (46)`；`plutil -lint` 对中英文 Localizable.strings 均通过。
- 版本更新后的最终全量命令使用 macOS x86_64 Debug、关闭代码签名，日志 `/tmp/pinbar-v0171-final-tests.log`：`Executed 401 tests, with 0 failures (0 unexpected)`，并以 `** TEST SUCCEEDED **` 结束。
- 该回归覆盖提取契约和本地导出相关测试，不等于独立 Agent、真实表单写入、人工审批、登录态或 experimental 技能已通过真实网站验收。

### v0.17.1 发布、安装与复验状态（2026-12-17）

- Release commit：`27859c3cddf3e5109eabe8629982caa8bb28e1d4`；annotated tag `v0.17.1` 指向同一提交。v0.17.0 与 v0.17.1 的既有 tag 均未移动，发布后文档修改不进入这两个 tag。
- GitHub Actions run：[`50018401385`](https://github.com/g-star1024/PinBar/actions/runs/50018401385)，`completed / success`；Release：<https://github.com/g-star1024/PinBar/releases/tag/v0.17.1>。
- DMG：`PinBar-0.17.1.dmg`，12,323,534 字节；SHA-256：`d176e17314f522c42ab4e93ea23708ece572d4de9499bd82d08be2ed6e39441c`，与 Release asset API 的 size/digest 及本地下载文件一致。
- 挂载后的 App 通过 `Tools/verify_ai_resources.py`、`codesign --verify --deep --strict`、`lipo -archs` 和 Info.plist 检查；版本为 0.17.1 (46)，包含 x86_64 与 arm64。
- 退出旧实例后，将旧 v0.17.0 App 移至临时备份，再从已校验 DMG 全新 `ditto` 到 `/Applications/PinBar.app`；安装后的签名、资源和版本复查通过，并确认启动实例的可执行文件为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除 Keychain、密码库、浏览器 Profile、会话、书签、下载或其他用户数据。
- **安装版真实公开表格导出复验未完成**：自动化未能稳定区分 main panel、固定站点 panel 与临时 panel，AI 覆盖层和保存面板也未形成可复核的新导出文件。因此没有取得“每张 sheet 为 1 行表头 + 4 行数据”的安装版证据，不能把该复验记为通过；现有现象也不足以单独定性为产品缺陷。
- 后续停止会激活窗口、抢占用户操作的前台 UI 自动化。安装版导出、独立 Agent、真实表单/审批及其他可见界面的验收继续保持“待真实 UI 验收”；后台 WKWebView 或本地 fixture 结果会单独标注，不冒充安装版 Agent E2E。

### main 未发布 UI 修复与本地安装记录（2026-12-17）

- 代码 commit：`e31aaee04864809e2a880525ba3de82432c667b7`，已推送 `origin/main`；本次未创建新 tag、GitHub Release 或 CI DMG。
- Recipe 管理、知识库与记忆、模型路由页增加固定可见的关闭/取消按钮及 Escape，并通过 `AIToolWindowPresenter` 统一 `endSheet`/普通关闭；Recipe 编辑器补齐 Escape。其他自定义模态窗口经只读静态盘点，未发现新的高置信同类阻塞。
- 技能与模型列表改为限高滚动 `NSPopover + NSTableView`；网页 AI 悬浮窗接入技能和模型按钮。技能选择作用于当前悬浮窗后续请求并注入技能 prompt，模型选择修改现有全局默认 profile，不是每个悬浮窗独立模型。
- 最终全量 Debug x86_64 测试：`Executed 404 tests, with 0 failures (0 unexpected)`，结果 `** TEST SUCCEEDED **`。`git diff --check` 与中英文 `Assistant.strings` 语法校验通过；这些自动化结果不替代真实 UI 和真实模型请求验收。
- 本地安装：已从 `e31aaee` 的通用 Release 构建全新安装到 `/Applications/PinBar.app`，未采用覆盖式 ditto；`codesign --verify --deep --strict` 与 `Tools/verify_ai_resources.py` 均通过，启动后确认可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。安装可执行文件 SHA-256 为 `170b4cf6deb8adfcd33be3daed4e4e1842b4815cdb6b2cfd9974f947e2871ba6`；旧 App 备份在 `/tmp/PinBar-old-pre-ui-e31aaee.app`。
- 版本说明：本次未做新版本号 bump，也未移动或新增 tag，因此 Info.plist 仍为 `0.17.1 (46)`；该安装是 main 源码构建，不等同于 v0.17.1 tag 的公开 DMG。
- 仍待真实 UI 验收：sheet 收起和标题栏关闭、Escape、嵌套 Recipe 编辑器、长列表滚动与屏幕边界、悬浮窗窄屏布局、模型切换及技能实际注入。未进行会抢占用户操作的前台 UI 自动化。

### v0.17.2 发布候选：选择器、收藏、密码与帮助中心（2026-12-17）

- 版本更新为 `0.17.2 (47)`；本次提交范围仅包含上述功能修复、测试、中英文资源、CHANGELOG、版本号和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- `SkillCoordinator.enabledSkills()` 在 bundled/user 内存快照为空时自动扫描，覆盖未打开技能设置直接使用悬浮窗的路径；`AIInputPickerItem` 为技能提供压缩后的描述，为模型提供 Profile 名称，并为空列表提供设置引导。
- 选择器统一为双行 `NSTableView` 条目，行高 48、最大高度 380；高度按实际条目数计算，至少一行，并受屏幕剩余高度约束。网页输入框的 popover 使用 `.maxY` 向上展开。模型选择的既有链路更新默认 Profile，技能选择在发送时激活并注入正文；真实模型请求和云端响应未在本次验收中执行。
- 底部工具栏在刷新后增加收藏按钮，动作复用 `menuAddCurrentToHome()`、`effectiveCurrentURL` 和 `BookmarkManager.add`，因此沿用当前空间、标题回退、相同 URL 去重及首页变更通知；无有效 URL 时禁用。
- 删除密码设置控制器内部重复标题。依据实现确认：第 2 个开关是网页保存处理总开关，不控制需解锁和用户确认的手动填充；第 3 个开关只在解锁且总开关开启时自动保存新账号，不覆盖同站同账号已有密码。锁定时不处理保存，填充脚本不自动提交表单，原生也无法判断登录是否成功。
- 帮助中心新增 `passwords`、`knowledge` 两个主题，共 19 个主题；技能章节覆盖全部 56 个目录及说明，其中 49 个仍为 experimental，不表示已完成真实任务转正。
- 最终候选源码全量 **406 项 XCTest、0 failures，TEST SUCCEEDED**；另完成中英文 key/顺序 parity、plutil、`git diff --check` 和测试快照检查。
- 仍待真实 UI 验收：技能/模型 popover 的实际上屏方向、滚动和长文本截断，技能注入与下一次模型请求，收藏在首页“自定义”中的结果，密码库解锁后的开关长文案与 Auto Layout，以及帮助中心搜索、长文滚动和中英文切换。
- 已发布：release commit `4652757f47c339a79bfbc74e65542b0d616e3dea`，annotated tag `v0.17.2` 指向同一提交；Release CI run [50077681742](https://github.com/g-star1024/PinBar/actions/runs/50077681742) 成功，[GitHub Release v0.17.2](https://github.com/g-star1024/PinBar/releases/tag/v0.17.2) 已生成。
- 实际资产 `PinBar-0.17.2.dmg` 为 12,373,323 字节，SHA-256 `e4660db2139a3f2beb46f4606c6e5cb679c8095f2c3de1d9425ad0bf9c714a23`，与 GitHub digest 一致；本地 `hdiutil verify`、深层签名、资源校验通过，二进制架构为 `x86_64 arm64`，Info.plist 为 `0.17.2 (47)`。
- 已从该 DMG 全新替换 `/Applications/PinBar.app` 并启动，进程路径确认来自 `/Applications`；安装后签名和 56 个技能资源再次校验通过。旧版备份于 `/tmp/PinBar-old-pre-v0.17.2-20261217-224850.app`，未删除任何用户数据目录。
- 本条及顶部版本板的发布后更新作为独立文档提交推送到 `main`，不移动 v0.17.2 tag；发布 tag 仍指向上述 release commit。

### v0.17.3 发布与安装：收藏状态、弹层反馈与浏览器 CSV 密码导入（2026-12-18）

- 版本更新为 `0.17.3 (48)`；本次提交范围仅包含五项界面修正、浏览器 CSV 导入、测试、中英文资源、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 收藏按钮位于 JS 脚本按钮前；已保存状态使用实心星形和强调色，并在 URL 变化、标签切换、书签变更及工具栏刷新时更新。`HomeSiteCatalog` 合并现有书签与首页内置站点，只按 host 匹配展示状态，忽略协议、路径、query、fragment 和 `www.`，不改变实际书签数据。
- AI 悬浮按钮增加与工具栏一致的按压缩放反馈；技能和模型 popover 按锚点视图坐标系选择向上的边，并按上方可用屏幕空间限高。密码填充菜单改用 Passwords strings table，指定刷新项改为“刷新全局”。
- 密码设置新增“从浏览器导入…”，仅在密码库解锁时启用，通过 `NSOpenPanel` 选择用户主动提供的 CSV。解析器支持 UTF-8 BOM、CR/LF/CRLF、引号内逗号、转义双引号和字段内换行，映射 Chrome、Edge、Firefox 常见 URL、username、password、title 和 notes 表头。
- 导入仅接受有效 HTTP(S) origin 和非空密码；以 scheme、host、显式端口和 username 作为身份，CSV 内及密码库已有重复项均跳过，不覆盖现有密码。新条目统一分配 UUID 和当前时间；无新增时不写盘，持久化失败时恢复导入前快照。
- 最终候选源码全量 **415 项 XCTest、0 failures，TEST SUCCEEDED**；`plutil -lint`、`git diff --check` 通过，工具栏按钮顺序/状态与密码设置快照已检查。测试只使用合成 CSV 和临时密码库。
- **尚未完成真实外部验收**：未使用真实 Chrome、Edge、Firefox 导出文件，未操作真实密码库或人工 `NSOpenPanel` 完成导入；未读取浏览器 Profile、浏览器数据库、Keychain 或真实密码。弹出方向、悬浮按钮手感和收藏高亮仍可在安装版进行人工 UI 复核；真实云端模型、真实网站及此前未闭环项目不因此次发布自动通过。
- Release commit 为 `b3b4c855c44f0b94d0626f4baf94a6df560f8751`，annotated tag `v0.17.3` 指向该提交。Release workflow run [`50099881846`](https://github.com/g-star1024/PinBar/actions/runs/50099881846) 于 2026-12-18 成功；[GitHub Release v0.17.3](https://github.com/g-star1024/PinBar/releases/tag/v0.17.3) 已发布。
- 实际下载并校验 `PinBar-0.17.3.dmg`：12,418,275 bytes，SHA-256 `fb141a244ce5a59a8892010fa9c8de2059fae8283d7167e15733d0e83fdc381e`，与 GitHub asset digest 及随附 `.sha256` 一致；`hdiutil verify`、`codesign --verify --deep --strict` 通过，AI 资源复查为 skills=56、experimental=49，binary architectures 为 `x86_64 arm64`，Info.plist 为 `0.17.3 (48)`。
- 已退出旧版，将旧 App 保留到 `/tmp/PinBar-old-pre-v0.17.3-20261218-003010.app`，再从同一已验证 DMG 全新复制到 `/Applications/PinBar.app`。安装后签名、AI 资源和版本复查通过；`open -n` 启动后确认 PID `23499` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除或重置 Keychain、密码库、浏览器 Profile、会话、书签、下载等用户数据。
- 本条及顶部版本板的发布后更新作为独立文档提交推送到 `main`，不移动 v0.17.3 tag；发布 tag 仍指向上述 release commit。

### v0.17.4 发布候选：运行时布局修复与帮助中心更新（2026-12-18）

- 版本更新为 `0.17.4 (49)`；发布范围仅包含首页 `SiteSwitcher`、空标签栏 `TabBar`、图标按钮键盘测试、中英文 HelpCenter、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 首页分类标题和站点 tile 在零尺寸初始 frame 上激活内部约束，曾在单个分类展开测试中产生 211 组冲突。修复方式是为手动布局视图提供非零初始尺寸，并在分类内容宽度为 0 时跳过本轮布局；相同专项复现降至 0，相关首页布局/视觉测试 26 项通过。
- 空标签栏启动时的 `NSStackView` 最小宽度冲突通过非零初始 frame 修复；`IconButton` 键盘测试移除了与按钮固有 16×16 尺寸冲突的额外 32×32 约束。最终全量 415 项测试、0 failures，日志中未再出现 Auto Layout 冲突；Xcode analyze 无新增报告。
- 中英文帮助中心补充 v0.17.3 功能与密码 CSV 导入步骤、格式要求、去重规则、数量统计和明文文件风险提醒；v0.17.4 摘要同步加入版本页。
- 真实浏览器导出文件、人工 `NSOpenPanel`、真实账号/网站/云端模型、第三方 MCP、Excel/Numbers、多 Space 及其他既有待验收项仍未执行，不能计为通过。Release commit、CI、DMG 摘要和安装证据在发布后补记，发布后文档提交不移动 v0.17.4 tag。
- v0.17.4 Release commit 为 `8de4088541a9d1b0bd0f7091c92b4cecdd68bd92`，annotated tag 指向同一提交；Release workflow run [`50207350199`](https://github.com/g-star1024/PinBar/actions/runs/50207350199) 成功，[GitHub Release v0.17.4](https://github.com/g-star1024/PinBar/releases/tag/v0.17.4) 已生成。Release API 记录 `PinBar-0.17.4.dmg` 为 13,084,035 bytes、SHA-256 `096cc08b151a7c105310c12f91c97f559f417cfe7007a5d5d22e143fa0e16ac3`；未继续下载安装旧包，最终本机安装目标改为包含后续修复的 v0.17.5。

### v0.17.5 发布与验收：设备切换脚本与 popover 锚点修复（2026-12-18）

- 版本更新为 `0.17.5 (50)`；发布范围仅包含设备/本站 UA 切换、面板程序化缩放、两项回归测试、版本号、CHANGELOG、中英文版本摘要和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 根因一是 `WKUserContentController` 中的 document-start 脚本不会因修改 `customUserAgent` 并 reload 而移除；移动模式注册的 `deviceEmulation`、`mobileTouch` 会继续作用于桌面页面。全局设备切换及本站 UA 实际变化时改为重建 WebView，并按新设备/站点配置重新注册脚本。
- 根因二是程序化缩放沿用了边缘拖拽的累计窗口左边，且未重新同步 `NSPopover.positioningRect`。现在仅拖拽及鼠标抬起后的最终同步保留旧左边和累计偏移；设备预设、设置面板等非拖拽缩放清除旧偏移，并将 `positioningRect` 重置为状态栏按钮 bounds。
- 最终候选源码全量 **417 项 XCTest、0 failures，TEST SUCCEEDED**。新增测试先确认移动 WebView 含 `__pinbarDeviceEmulation`，再断言切换桌面后 WebView 身份改变、脚本消失且 UA 更新；定位测试断言程序化缩放后的窗口宽度、x、y 与关闭重开一致（accuracy 1）。该窗口 frame 测试不直接识别箭头像素。
- 真实 X 已登录页面完成一次 iPhone 14 Pro Max → Chrome macOS → iPhone 14 Pro Max 切换：等待重载后桌面三栏布局恢复；切回移动模式后实测窗口均为 `x=499, y=23, width=456, height=958`，与关闭重开完全一致，窗口截图中箭头与状态栏 X 图标居中。该结果只覆盖本次实际操作，不代表所有网站、所有屏幕位置或人工拖拽均已验收。
- 已知边界：未逐一验证其他实时网站；跨主机导航遇到不同站点 UA 覆盖时，尚无统一的“UA 变化即重建”机制；人工边缘拖拽手感、屏幕边缘钳制及其他既有真实账号/云端模型/第三方 MCP/Office/多 Space 待验收项继续保留。
- 发布结果：release commit `af47c48951ac9206856b1fa122d9360a8ef18864`，annotated tag `v0.17.5` 指向同一提交；Release workflow run [`50214871817`](https://github.com/g-star1024/PinBar/actions/runs/50214871817) 成功，[GitHub Release v0.17.5](https://github.com/g-star1024/PinBar/releases/tag/v0.17.5) 已生成。`PinBar-0.17.5.dmg` 为 **12,422,240 bytes**，本地下载 SHA-256 与 API/`.sha256` 文件一致：`c0cfad12166462feee942f2b47dd15e54976f6675c828602df7abd1f120c451a`。
- 安装结果：旧 `/Applications/PinBar.app` 为 0.17.3，已备份至 `/tmp/PinBar-old-pre-v0.17.5.app`；退出旧进程后删除旧 bundle，并从已挂载核验的 DMG 使用 `ditto` 全新复制到 `/Applications/PinBar.app`。安装版复核为 **0.17.5 (50)**、`x86_64 arm64`、`codesign --verify --deep --strict` 通过，AI 资源检查通过（skills=56、experimental=49、extraction=True）；`open -n` 后确认运行进程为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除 Keychain、Cookie、浏览器 Profile、书签、下载或其他用户数据。发布记录文档单独提交并推送 `main`，不移动 v0.17.5 tag。

### v0.17.6 发布与验收：AI 悬浮按钮鼠标事件修复（2026-12-18）

- 版本更新为 `0.17.6 (51)`；发布范围仅包含 AI 悬浮按钮命中测试修复、一项鼠标事件回归测试、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 根因是填满父视图的 `NSImageView` 成为点击命中视图，拦截了父视图的 `mouseDown` 按压缩放反馈及点击手势链路。现在图标 image view 的 `hitTest` 返回 `nil`，鼠标事件统一交给 `DraggableAIFloatingButton`；拖动、位置保存/恢复和键盘事件逻辑未改。
- 最终候选源码全量 **418 项 XCTest、0 failures，TEST SUCCEEDED**。新增测试通过真实 `NSWindow` 命中测试及 `window.sendEvent` 派发鼠标按下/抬起，断言命中父视图且 `onOpen` 恰好执行一次；修复前同一测试的打开次数为 0。
- 本次未进行物理鼠标的人工按压手感、屏幕边缘拖动或安装版前台 UI 操作验收；测试中的合成事件不等同于真实硬件和人工体验。真实云端模型、真实账号/网站、第三方 MCP、Excel/Numbers、多 Space 及其他既有待验收项继续保留。
- 发布结果：release commit `1808d1f097e39541791fdf211e34e3f07ecf2e34`，annotated tag `v0.17.6` 指向同一提交；Release workflow run [`50233849862`](https://github.com/g-star1024/PinBar/actions/runs/50233849862) 成功，[GitHub Release v0.17.6](https://github.com/g-star1024/PinBar/releases/tag/v0.17.6) 已生成。`PinBar-0.17.6.dmg` 为 **12,422,178 bytes**，本地下载 SHA-256 与 API/`.sha256` 文件一致：`a295ef671d5500961a1e09b4367e73f4d64544336a4700c0e39e1001010842f6`；`hdiutil verify`、深层签名、AI 资源和 Universal 架构检查通过，Info.plist 为 `0.17.6 (51)`。
- 安装结果：旧 `/Applications/PinBar.app` 为 0.17.5 (50)，已备份至 `/tmp/PinBar-old-pre-v0.17.6.app`；退出旧进程后删除旧 bundle，再从已挂载核验的 DMG 使用 `ditto` 全新复制到 `/Applications/PinBar.app`。安装后签名、AI 资源和可执行文件 SHA-256 `b2763c7b526ffe7bb22765abd345d84bd4b5d3ff0a16379c76bd46330d0a7fda` 复核通过；`open -n` 后确认 PID `35712` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除 Keychain、Cookie、浏览器 Profile、会话、书签、下载或其他用户数据。发布记录文档单独提交并推送 `main`，不移动 v0.17.6 tag。

### v0.17.7 发布与验收：移动视口拖拽不再同步放大页面（2026-12-18）

- v0.17.6 的 release commit 与 annotated tag 已发布且不可移动，本次补丁版本更新为 `0.17.7 (52)`；发布范围仅包含移动设备模拟 resize/body zoom 修复、对应注释、一项真实 WKWebView 回归测试、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 根因是设备模拟脚本在每次窗口 resize 时按 `window.innerWidth / emulatedWidth` 设置 `document.body.style.zoom`，最高为 2。窗口拉宽会同步放大文字和媒体，同时缩小 body 的 CSS 布局宽度；媒体查询仍依据实际 `innerWidth`，导致断点视口与 body 宽度不一致。现移除该动态 body zoom，仅保留设备 screen/outer 尺寸和可见性模拟；显式 `WKWebView.pageZoom`、站点级缩放及 UA 逻辑未改。
- 最终候选源码全量 **419 项 XCTest、0 failures，TEST SUCCEEDED**；中英文 Localizable strings 语法检查和 `git diff --check` 通过。新增测试在真实 WKWebView 中将窗口从 430×700 拉宽至 1200×700，断言 `innerWidth > 1100`、body zoom ≤ 1.001 且 `bodyWidth == innerWidth`（±2）。修复前同一测试观察到 zoom=2、bodyWidth=600，因而失败。
- 发布结果：release commit `d11fb1b8e70e6200c29c0715909e0a3ae17cbd6b`，annotated tag `v0.17.7` 指向同一提交；Release workflow run [`50252631793`](https://github.com/g-star1024/PinBar/actions/runs/50252631793) 成功，[GitHub Release v0.17.7](https://github.com/g-star1024/PinBar/releases/tag/v0.17.7) 已生成。`PinBar-0.17.7.dmg` 为 **12,421,643 bytes**，SHA-256 与 Release API/`.sha256` 一致：`39c79becec49d5aae4d8f0fd3a286ccd5232ca44bd3ea9db75b4e91cbac57d06`；`hdiutil verify`、深层 codesign、AI 资源、Universal 架构及 `0.17.7 (52)` 版本检查通过。
- 安装结果：退出并备份旧 0.17.6 App 后删除 `/Applications/PinBar.app`，从已挂载核验的 DMG 使用 `ditto` 全新安装；安装后签名、资源和版本复验通过。`open -n` 后确认 PID `64020` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除 Keychain、Cookie、浏览器 Profile、会话、书签、下载或其他用户数据。发布后的本文档更新单独提交并推送 `main`，不移动 v0.17.7 tag。
- 安装版 UI 复核：使用真实已登录的 `https://x.com/home`，对同一个状态栏 popover 通过 Quartz 系统合成鼠标事件拖动右边缘，面板内容宽度依次经过 **430 → 642 → 822 → 1002 → 1150pt**，再反向拖回 **430pt**。截图可见宽态切换为 X 左侧导航、主时间线和右侧栏三栏，窄态恢复移动底部导航；文字和媒体未再随窗口宽度整体放大。窗口 ID 始终为 `54472`，宽度由 `pinbar.panelWidth` 与 CGWindow bounds 交叉确认，最终恢复为 430pt。证据截图位于 `/tmp/pinbar-v0177-ui/x-drag-642.png`、`x-drag-1150.png` 和 `x-drag-back-430-final.png`。
- AI 悬浮按钮：在 430pt 窄屏下实际点击网页内的 teal 悬浮按钮，AI 助手成功打开并显示“已就绪”及当前 X 页面上下文，随后点击关闭并回到 X；独立宽窗口中也完成一次打开/关闭。未发送提示词、未调用真实云端模型，未发帖、点赞、关注、发送私信或修改账号设置。证据截图位于 `/tmp/pinbar-v0177-ui/ai-narrow-after-click.png`、`ai-after-floating-click.png`。
- 验收边界：上述 resize 使用系统合成事件，只证明本次安装版的布局重排和按钮点击链路，不等同于物理鼠标按压/拖拽手感；真实 X 截图未直接读取 `innerWidth` 或 body zoom 数值，数值断言来自前述真实 WKWebView XCTest。其他真实网站、完整账号功能、真实云端模型、第三方 MCP、Excel/Numbers、多 Space 和人工审批等既有待验收项继续保留。

### v0.17.8 发布与安装：设置中心侧栏折叠入口与约束修复（2026-12-18）

- 版本更新为 `0.17.8 (53)`；发布范围仅包含设置中心侧栏按钮迁移、折叠约束修复、对应 UI 测试、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 折叠按钮从标题栏移至侧栏左下角版本行右侧；收起后隐藏应用图标、名称和版本，按钮在 64pt 窄栏底部居中。品牌文字到按钮的 trailing 约束现在仅在展开时启用，避免隐藏文字仍参与宽度计算；宽度切换、搜索框/搜索入口、分组标题、`Cmd+B` 和 `pinbar.settings.sidebar.toggle` 无障碍标识保持原行为。
- 最终候选源码全量 **419 项 XCTest、0 failures，TEST SUCCEEDED**；`plutil -lint` 与 `git diff --check` 通过。侧栏专项通过真实按钮 `performClick` 验证 204 → 64 → 204pt、按钮位于侧栏 footer、展开/收起位置及中心命中测试，并确认设置窗口宽度不变。
- 首轮全量测试中，AI 搜索 placeholder 的像素垂直边距断言出现一次 5.45pt 偏差；该用例单独复跑通过，最终全量重跑 0 failures。未为此修改产品布局或放宽断言。
- 本次未执行物理鼠标人工手感、安装版前台 UI、真实云端模型、真实账号/外部网站、第三方 MCP、Excel/Numbers、多 Space 或人工审批验收；上述既有待验收项继续保留。
- 已发布 [v0.17.8 Release](https://github.com/g-star1024/PinBar/releases/tag/v0.17.8)；annotated tag 与其指向的发布提交均为 `627c307eff3e294a658f755ea9c9b368103d76da`。[Release CI run 50273950590](https://github.com/g-star1024/PinBar/actions/runs/50273950590) 结论为 `success`。
- 实际下载 `PinBar-0.17.8.dmg` 后核对大小为 **12,423,195 bytes**，SHA-256 为 `7fb435b870124f6bdc9a041c2b5423f1f696a6d98d68ebf9e0ae0e64c829dc9c`，与 GitHub Release Asset API 一致；`hdiutil verify` 有效。挂载应用通过 `verify_ai_resources.py`（skills=56、experimental=49、extraction=True、version=0.17.8、build=53）、`codesign --verify --deep --strict` 和 universal 架构检查（x86_64、arm64）。
- 旧版 0.17.7 (52) 已备份至 `/tmp/PinBar-old-pre-v0.17.8.app`；退出旧进程、删除 `/Applications/PinBar.app` 后使用 DMG 内应用全新安装。安装后的资源、签名、版本 0.17.8 (53) 和 `/Applications/PinBar.app/Contents/MacOS/PinBar` 进程路径均已确认。安装版设置中心未再执行额外人工鼠标点击，折叠交互证据来自上述真实按钮 XCTest、截图与命中测试。
- 本条及顶部版本板的发布后更新作为独立文档提交推送到 `main`，不移动 v0.17.8 tag；发布 tag 仍指向上述 release commit。

### v0.17.9 发布候选：AI 无会话首次发送修复（2026-12-18）

- 版本更新为 `0.17.9 (54)`；发布范围仅包含助手依赖注入、首次发送自动建会话、一项 AppKit 回归测试、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 根因是没有历史会话或未选中会话时 `currentConversationID == nil`：发送按钮的启用条件和 `sendCurrentMessage` 的 guard 都阻止发送，建议词只能填入输入框。现在移除按钮对既有会话 ID 的依赖，并在首次发送时创建、选中、加载和渲染新会话；创建失败会显示错误且不继续发送。已有会话、流式请求、删除进行中、空输入和未配置模型服务的保护保持不变。
- 为隔离临时目录与模拟服务，助手初始化支持注入 config store、conversation store、Keychain 和 ChatService；默认参数仍使用正式存储与真实客户端，其他调用方无需改动。
- 最终候选源码全量 **420 项 XCTest、0 failures，TEST SUCCEEDED**；`plutil -lint` 与 `git diff --check` 通过。新增测试点击建议词并确认发送按钮启用，再通过真实按钮 action 验证自动建会话、用户与模拟助手消息落盘及输入框清空；修复前同一用例实测按钮禁用、会话 ID 为 nil。
- 模拟流式响应只验证本地发送和持久化链路，不代表真实云端模型成功。本次未执行真实账号/外部网站任务、真实模型请求、第三方 MCP、Excel/Numbers、多 Space、安装版人工 UI 或人工审批验收；既有待验收范围不因此次发布自动关闭。以下发布与安装结果为发布后补记；发布后的文档提交不移动 v0.17.9 tag。
- 发布结果：release commit 为 `dcdd67b8e9f61b351ae47e3b3accd03e6d44cc79`，annotated tag `v0.17.9` 指向同一提交；[Release CI run 50287197708](https://github.com/g-star1024/PinBar/actions/runs/50287197708) 结论为 `success`，[GitHub Release v0.17.9](https://github.com/g-star1024/PinBar/releases/tag/v0.17.9) 已生成。
- 实际下载 `PinBar-0.17.9.dmg` 后核对大小为 **12,416,415 bytes**，SHA-256 为 `70aedc9a87ca0cc4beae7c0eeb6cd9e38e0f26ad44dceb466b997756ea9d5a83`，与 GitHub Release Asset API 及随附 `.sha256` 一致；`hdiutil verify` VALID。挂载应用通过 `verify_ai_resources.py`（skills=56、experimental=49、extraction=True、version=0.17.9、build=54）、`codesign --verify --deep --strict` 和 universal 架构检查（x86_64、arm64），可执行文件 SHA-256 为 `6a258cb33c51a677430a4ce91c40a8d9d306d3dcc4b7e3bf8313386c350dd9d2`。
- 安装结果：旧版 0.17.8 (53) 已备份至 `/tmp/PinBar-old-pre-v0.17.9.app`；退出旧进程、删除 `/Applications/PinBar.app` 后从已核验 DMG 全新复制。安装后的签名、AI 资源和版本 0.17.9 (54) 复查通过；`open -n` 后确认 PID `25398` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未删除或重置 Keychain、密码库、浏览器 Profile、会话、书签、下载或其他用户数据。本次未额外执行安装版真实模型请求或前台 UI 验收。

### v0.17.10 发布候选：锁定密码目录与确认后填充（2026-12-18）

- 版本更新为 `0.17.10 (55)`；发布范围仅包含密码库目录与单条目填充、浏览器填充链路、密码设置界面、对应测试、中英文 Passwords/HelpCenter 文案、版本号、CHANGELOG 和本验收记录，不包含无关的 `preview/settings-center-redesign.html` 与 `reports/`。
- 锁定状态仍显示名称、账号和网站并支持搜索；查看、复制或编辑密码与备注，以及新增、删除、导入和导出仍要求解锁。主密码/恢复密钥切换、解锁和高级安全与备份入口直接整合在列表页及弹层中。
- `global-vault-v1.json` 新增明确的 `catalog` 元数据目录；密码和备注仍位于加密载荷。目录随新增、更新、删除、导入和失败回滚保持一致；没有目录的旧版文件先按 legacy 空列表处理，首次成功解锁后迁移并写回。
- 填充候选在锁定时使用目录。独立本机 Keychain `global-vault-autofill-v1` 密钥在 setup 或成功解锁后准备；`entryForFill` 只解密所选 ID，并再次校验目标 origin 与条目绑定，不恢复全量 `entries` 或 `vaultKey`，不改变 `.locked` 状态。缺少密钥时返回明确错误并引导解锁一次。站点授权、用户确认和“不自动提交”边界保持不变；锁定时仍不处理保存或自动保存。
- 最终候选源码全量 **425 项 XCTest、0 failures，TEST SUCCEEDED**；六个 Localizable/Passwords/HelpCenter strings 文件通过 `plutil -lint`，`git diff --check` 通过。新增或更新的测试覆盖目录持久化、CRUD 与导入回滚、旧库迁移、锁定单条目解密、跨站/跨条目拒绝、密钥缺失、锁定列表搜索、解锁后操作按钮和 legacy 迁移提示。
- 自动化使用临时目录、合成条目和模拟 Keychain；未读取真实密码库、Keychain、浏览器 Profile 或账号秘密。尚未使用真实 Chrome/Edge 密码数据、真实登录网站、物理键盘/鼠标和安装版前台 UI 完成端到端验收。真实云端模型、真实账号/外部网站、第三方 MCP、Excel/Numbers、人工审批及其他既有待验收项不因此次发布自动关闭。
- 发布验收：release commit `37d5c80eb39974ed028b00ea8e0a059dd3cee7d7`，annotated tag `v0.17.10` 指向同一提交；Release CI run `50304073389` success；https://github.com/g-star1024/PinBar/releases/tag/v0.17.10 。DMG `PinBar-0.17.10.dmg` 为 12,475,793 字节，SHA-256 `05a003514dda1736090435a49737c75346b3ab9b4f4a08aff290cb7d24e4e113`，与 Release API `digest` 一致。
- 挂载 App 和 `/Applications` 全新副本均为 `0.17.10 (55)`；`codesign --verify --deep --strict`、x86_64/arm64 架构及 AI 资源检查通过（56 个技能，49 个 experimental）。旧 0.17.9 已备份至 `/tmp/pinbar-old-pre-v01710.j8n8p0/PinBar.app`；仅替换 App bundle，未删除 Keychain、密码库、浏览器 Profile、会话或其他用户数据。`open -n` 后确认运行进程来自 `/Applications/PinBar.app/Contents/MacOS/PinBar`，无重复 Xcode Debug 实例。
- 本发布记录在 tag 后单独提交，不移动 v0.17.10 tag。

### 真实公开表格与表单后台 DOM/动作验证（2026-12-17）

- 为避免启动完整 PinBar 测试宿主或读取现有浏览器 Profile，使用独立临时命令行 runner：不启动 `PinBar.app`、不显示窗口、不激活 App，WKWebView 未加入窗口，并使用 `.nonPersistent()` WebsiteDataStore。
- 原始页面由 `curl` 经本地代理从 `https://the-internet.herokuapp.com/tables` 重新获取，共 6,164 字节，SHA-256 `cfbceac93f02e3934e26f7a28cc6c1a6cac35b77fe7c8aa3f1917f418f487f97`，保存于 `/tmp/pinbar-public-tables-20261217.html`。
- WKWebView 直接 HTTPS 导航超时；原始 HTML 的 head 又包含 parser-blocking 外部脚本，导致离线等待时 `document.body` 尚不存在。因此本次仅在加载前移除 `<script>` 与 `<link>` 元素，原始下载文件不变、表格 markup 不变，再以公开 URL 为 base URL 加载到 WKWebView。它是**真实公开 HTML 的静态 DOM 验证**，不是 WKWebView 直连、完整实时页面或登录态 E2E。
- 执行实际 `Resources/BrowserAIExtraction.js` 后，两张表均为 6 个 `headers` 和 4 个 data-only `rows`，每一行均为 6 列；首行表头为 `Last Name / First Name / Email / Due / Web Site / Action`，首条数据为 `Smith / John`。没有把表头重复计入数据行。完整提取摘要在 `/tmp/pinbar-public-webview-evidence.json`。
- 随后将真实提取结果输入直接编译的实际 `Sources/AI/TableExport.swift`；临时 harness 只提供相同的 `AIBrowserTable` 数据结构和本地化桩，不经过 App、Swift `BrowserAIBridgeAdapter` 或保存面板。生成 `/tmp/pinbar-public-tables-background.xlsx`（7,501 字节，SHA-256 `c92cdc8f4246d4ac1f33a4d0be846b9cfd845c8ce6a40d88442c88340a153348`）和 `/tmp/pinbar-public-tables-background.csv`（778 字节，SHA-256 `5a7015c1652da2df4679a975c7b3e00bf583adbe956bc3bc782d02dbc02a8b59`）。
- OOXML ZIP/XML 与 CSV 结构断言通过：两个 worksheet 均为 **5 行 × 6 列**（1 行表头 + 4 行数据），首条数据为 `Smith / John`，没有第二行重复表头；CSV 共 10 个非空数据行（含两张表各自表头）。结果见 `/tmp/pinbar-public-export-validation.json`。
- 公开表单 JS 动作也在同一隔离方式下通过。原始 HTML 分别为 `/login`（SHA-256 `e22848c9ce188caa897f8828e1206b67399e0acf2c094dbe90942b6fb45825ed`）、`/checkboxes`（`1ac153b59a35ab8e74a1db4cede56ba83c8004999ca198aa859bf23c9fd7119b`）、`/dropdown`（`45955f3135cf257ad611243010189a1183ac13efbd2f5541f326ba7ef01adc68`）；同样只移除 parser-blocking script/link，不改表单 markup，未提交任何表单。
  - `/login`：虚构用户名 `pinbar-fixture-user` 填充成功；错误 `expectedURL` 返回 `page_changed`；密码 handle 被标记 `sensitive=true`，填充返回 `sensitive_field`，密码仍为空，未点击登录按钮或调用表单 `submit`，最终路径仍为 `/login`；未做网络层 POST 监控，因此不声明网络层没有 POST。
  - `/checkboxes`：初始状态 `[false, true]`，对第一个 checkbox 执行 JS click 后为 `[true, true]`，URL 不变。
  - `/dropdown`：选择 `2` 后值为 `2`、文本为 `Option 2`；不存在的选项返回 `option_not_found`，当前选择不变。
  - 证据分别为 `/tmp/pinbar-public-forms-login-evidence.json`、`/tmp/pinbar-public-forms-checkboxes-evidence.json`、`/tmp/pinbar-public-forms-dropdown-evidence.json`。
- **不计为通过的范围**：安装版保存面板与文件覆盖流程、Excel/Numbers 实际打开和逐格断言、Swift tab/审批/导航版本逻辑、独立 Agent 的 `browser_snapshot` / `browser_read_page` / `browser_act`、Swift 层高危动作确认和真实提交阻断、登录态、复杂 iframe/Shadow DOM 或真实任务成功率。上述 XLSX 和表单结果是后台 JavaScript harness 产物，不是 v0.17.1 安装版 UI 导出或 Agent E2E 证据。

### experimental 技能逐项资格预审（2026-12-17）

本次只完成目录、frontmatter、权限声明、解析代码、测试和现有 benchmark 的逐项静态核对，**不是 49 项真实任务验收，也没有调整任何技能的 maturity**。

- `Resources/BundledSkills` 共 56 个有效技能目录：49 个为 `experimental`；`doc-coauthoring`、`docx`、`pdf`、`pptx`、`xlsx`、`web-artifacts-builder`、`webapp-testing` 这 7 个上游技能未写 maturity，解析为 `unreviewed`。
- 49 项均只有 `SKILL.md`，没有随附 golden fixtures、脚本、评测用例或证据字段。`requires` 只是静态能力名，不是真实授权、登录态或 MCP 可用性证明；其中 `none` 33、`browser.read` 12、`file.write` 2、`files` 1、`local.index` 2（组合计数不互斥）。
- **可用合成输入做确定性/文本预审的 33 项**：`api-design`、`bookmark-organizer`、`chart-selector`、`code-review`、`csv-cleaning`、`data-dedup`、`data-dictionary`、`data-tagging`、`download-risk`、`email-drafts`、`headlines`、`image-prompts`、`json-transform`、`landing-copy`、`meeting-knowledge`、`meeting-notes`、`presentation-outline`、`proofreading`、`regex-extract`、`release-notes`、`rewrite-polish`、`selection-translator`、`seo-content`、`social-copy`、`sql-assistant`、`systematic-debugging`、`technical-writing`、`terminology`、`test-design`、`user-script-review`、`video-script`、`weekly-report`。
- **可用公开页或可控本地网页预审的 11 项**：`competitor-analysis`、`fishing-page-check`、`job-research`、`multitab-research`、`page-summary`、`privacy-policy-summary`、`product-comparison`、`source-citations`、`table-extraction`、`tab-archiver`、`travel-research`。真实招聘、旅行等站点若遇登录墙或反爬，不据此宣称登录态验收。
- **代表性验收依赖授权本地数据的 4 项**：`download-organizer`、`history-recall`、`saved-page-qa`、`obsidian-notes`。可先用临时目录、合成索引和测试 vault 验证，但不能替代真实授权数据、写入边界、幂等和来源追溯验收。
- **完整验收依赖键盘、VoiceOver、缩放/对比度及人工判断的 1 项**：`accessibility-review`。自动规则和本地快照只能覆盖其中一部分。
- 现有 `BundledSkillCatalogTests`、`BundledSkillTests`、`SkillsTests` 和资源校验只证明目录、解析、安全路径、启用和通用激活机制；云端 benchmark 没有 `skillID`、`skillVersion` 或正文哈希，不能证明某个技能被显式激活并遵循其 `SKILL.md`。
- 因此 49 项继续保持 `experimental`，7 个上游技能也不视为已转正。后续应先为 `json-transform`（精确输出）、`page-summary`（公开页与引用）、`history-recall`（合成本地索引与来源）建立可归因证据，再按确定性数据任务、公开网页、文本 rubric、授权写入和人工无障碍的顺序逐项审查；只有真实任务证据达标后才逐项修改 maturity。

### v0.17.18 发布候选：触控板双指捏合缩放（2026-12-27）

- 版本更新为 `0.17.18 (63)`；发布范围为 `Sources/BrowserViewController.swift`（pinchBaseZoom 属性 + 根视图挂 `NSMagnificationGestureRecognizer`）、`Sources/BrowserMenus.swift`（`ZoomSteps.snap/pinchValue` 纯函数 + `handlePageMagnification`）、`PinBarTests/ZoomFeatureTests.swift`（+2 例）、`CHANGELOG.md`、`project.yml` 与本验收记录。无新增文案；不包含既有的两个排除文件。
- 手势语义（对齐 Chrome/Edge/Safari 页面捏合缩放）：began 记录基准 `pageZoom`；changed 连续 `base × magnification` 钳制 0.25–5.0 实时预览不落盘；ended/cancelled 吸附最近 Chrome 档位后经 `applyZoom` 持久化（有 host 写 `SiteOverrides.zoom`、无 host 写全局），与 v0.17.17 键盘/菜单入口共用同一档位表与落盘语义。
- 本地验证：最终候选源码全量 **467 项 XCTest、0 failures，TEST SUCCEEDED**（日志 `/tmp/pinbar-zoom/fulltest-v01718.log`）；新增例覆盖 snap 就近吸附（1.07→1.1、1.04→1.0、2.6→2.5、边界钳制）、pinchValue 连续值与钳制、snap 后按站点落盘。`plutil -lint` 通过；XcodeGen 已重新生成 gitignore 的 `PinBar.xcodeproj`。
- **未完成 / 限制**：捏合是多指触控板私有事件流，CGEvent 无法可靠合成，真机自动化不覆盖手势识别本身（handler 三分支逻辑除端到端手势外均有单测/代码审查支撑）；需真人双指捏合一次复验「实时缩放 + 结束吸附落盘 + 重访记忆」。发版链结果见后续发布记录。

#### v0.17.18 发布与真机记录（2026-12-28 00:05 补记，tag 冻结后 docs-only）

- 代码：release commit `9839c237fca83d5b2efd42519f5d4b521d68f862`（`feat(browser): trackpad pinch-to-zoom`）；annotated tag `v0.17.18` 解引用 `v0.17.18^{}` 与 HEAD 一致；main 与 tag 均经 `http://127.0.0.1:7890` 代理推送成功。未包含 `debug-cf-pc-challenge-spin.md`（仍未暂存 M）与 `preview/settings-center-redesign.html`（仍未跟踪）；未 amend、未跳 hook。
- CI 故障与重跑史：tag 触发 [Release run 52119308047](https://github.com/g-star1024/PinBar/actions/runs/52119308047)，attempt 1–3 全部 `cancelled`，每次 startedAt→completedAt 恰好 15 分钟且 steps 为空（macos-15 runner 分配失败）；同日 13:07 UTC 的 v0.17.17 run 52113082760 仅 4.5 分钟 success，判定为 14:00 UTC 起 GitHub macos-15 runner 池故障，非代码问题。按用户指示定时重试，第 4 次 rerun（约 15:49 UTC 发起）结论 **success**，Release 正常发布。
- DMG：全新下载 `/tmp/pinbar-v01718-install/PinBar-0.17.18.dmg`（未断点续传，首拉 SSL_ERROR_SYSCALL 后 curl --retry 成功），大小 **12,562,379 字节**，SHA-256 `9b14dd3f1e133584fbfb074fee9f1699fca482e5165ae8b12b0cd70ff4bc2e76`，与 Release Asset API `digest` 及 `.sha256` sidecar 三方一致。挂载卷校验：`verify_ai_resources.py` 通过（skills=56、experimental=49、extraction=True、cli_resources_absent=True、version=0.17.18、build=63）；`codesign --verify --deep --strict` 通过；`lipo -archs` = `x86_64 arm64`；Info.plist `0.17.18 (63)`；校验后已 detach。
- 安装：旧版（PID 92128，0.17.17）经 osascript 正常退出并确认无残留后完整备份至 `/tmp/PinBar-old-pre-v01718.app`；`rm -rf /Applications/PinBar.app` 后从已核验 DMG `ditto` 全新复制；安装副本 Info.plist `0.17.18 (63)` 与 deep strict 签名复验通过；`open -n` 后运行进程 **PID 55407**，可执行路径 `/Applications/PinBar.app/Contents/MacOS/PinBar`，`LSBundlePath` 确认非 Debug 实例。未触碰 Keychain、密码库、浏览器 Profile、Cookie、书签或脚本数据。
- 安装版功能存在性抽查：`strings` 确认发布二进制含 `pinchBaseZoom`、`handlePageMagnification:` 符号（本次手势代码已进 Release 产物）；中英文 `menu.zoom_*` 文案完整。
- **真机边界（如实记录）**：捏合缩放依赖真实触控板多指事件流，CGEvent 无法合成，本次自动化不覆盖手势端到端行为（began/changed/ended 三分支逻辑与吸附/钳制/落盘均有单测）；安装版启动正常已确认。**需真人双指捏合一次复验**：实时缩放预览、松手吸附最近档位、按站点落盘与重访记忆。建议顺带复验 v0.17.17 遗留的 ⌘0 清覆盖真机闭环（当时因面板失焦未跑完）。
- 本发布记录在 tag 后单独 docs 提交，不移动 v0.17.18 tag。

### v0.17.17 发布候选：Chrome/Edge 风格页面缩放（2026-12-27）

- 版本更新为 `0.17.17 (62)`；发布范围为 `Sources/BrowserMenus.swift`、`Sources/BrowserViewController.swift`、`Sources/AppDelegate.swift`、`Sources/PanelManager.swift`、`Sources/Preferences.swift`、`PinBarTests/ZoomFeatureTests.swift`、中英文 Localizable strings、`CHANGELOG.md`、`project.yml` 与本验收记录。不包含无关的 `preview/settings-center-redesign.html`、`reports/` 以及保持未提交的 `debug-cf-pc-challenge-spin.md`。
- 已实现（按用户确认方案）：①`ZoomSteps` 纯函数承载 Chrome 标准档位表（25–500% 共 17 档），非档位值取方向上最近档位、边界钳制；②`stepZoom/applyZoom/resetZoom` 语义改为「有 host 写 `SiteOverrides.zoom`（www 归同键）、无 host 写全局 `pinbar.zoomLevel`；⌘0 一律回 100% 并清本站覆盖」；③齿轮菜单信息行下新增 `ZoomRowView` 缩放行（− 百分比 +，点按百分比=重置，菜单每次 menuWillOpen 重建故百分比实时）；④App 顶部新增「显示(View)」主菜单（放大 ⌘= / 缩小 ⌘− / 实际大小 ⌘0），action 经新增 `PanelManager.activeBrowser` 转发 key 窗口面板、回退主面板；面板为 key 窗口时本地监听先消费事件，与菜单键等价不双触发；⑤键盘 ⌘+/⌘− 扩展接受 Shift 变体；⑥修 `restoreCurrentTab` interactionState 缓存分支不重放 `applySiteZoom` 的切标签串台，`setupWebView` 初值改按目标站点有效缩放；⑦`installKeyboardShortcuts` 幂等化，消除 viewDidLoad/setupToolbar 双装的 monitor 泄漏；⑧全局缩放 clamp 0.5–3.0 → 0.25–5.0 对齐档位表。缩放仅用 `WKWebView.pageZoom`，未复活 body `style.zoom`（守护测试保持绿色）。
- 本地验证：最终候选源码全量 **465 项 XCTest、0 failures，TEST SUCCEEDED**（2026-12-27，Debug，`platform=macOS`，日志 `/tmp/pinbar-zoom/fulltest-v01717.log`）；新增 `ZoomFeatureTests` 8 例（档位步进/吸附/钳制、全局 clamp、覆盖优先、applySiteZoom 重放、菜单放大写覆盖+⌘0 清覆盖归一、无站点写全局、重建尊重覆盖、齿轮菜单含缩放行）；`plutil -lint` 中英文 strings 通过；新增测试文件后已 XcodeGen 重新生成 gitignore 的 `PinBar.xcodeproj`。
- **未完成 / 限制**：发版 CI、DMG 三方校验、全新安装与安装版真机缩放验证见本节后续发布记录（tag 后单独 docs 提交，不移动 tag）。真机验证计划用稳定普通站点断言 pageZoom 与菜单百分比，sis001 仅作补充（其 CF 451 法律页与出口 IP 漂移边界不变）。

#### v0.17.17 发布与真机记录（2026-12-27 21:20 补记，tag 冻结后 docs-only）

- 代码：release commit `fb6bcbc`（`feat(browser): add Chrome/Edge-style page zoom with per-site memory`，11 文件 +349/−18）；annotated tag `v0.17.17` 解引用 `v0.17.17^{}` 与 HEAD 同为 `fb6bcbcc1429b70ec7d43973a9afcdd6499032b6`；main 与 tag 均经 `http://127.0.0.1:7890` 代理推送成功。显式 add 11 个目标文件，未包含 `debug-cf-pc-challenge-spin.md`（仍未暂存 M）与 `preview/settings-center-redesign.html`（仍未跟踪）；`git diff --cached --check` 干净，未 amend、未跳 hook。
- CI：[Release run 52113082760](https://github.com/g-star1024/PinBar/actions/runs/52113082760) conclusion `success`（headSha 与 release commit 一致）；pages build run 52113074020 亦 success。
- DMG：全新下载 `/tmp/pinbar-v01717-install/PinBar-0.17.17.dmg`（未断点续传），大小 **12,559,344 字节**，SHA-256 `ca439ee6b83ab444aca5aff33f67df94d43bb47bf0bbdd78db246bda2c156f2c`，与 Release Asset API `digest` 及 `.sha256` sidecar 三方一致。挂载卷校验：`verify_ai_resources.py` 通过（skills=56、experimental=49、version=0.17.17、build=62）；`codesign --verify --deep --strict` 通过；`lipo -archs` = `x86_64 arm64`；Info.plist `0.17.17 (62)`。已 detach。
- 安装：旧版（PID 85936，0.17.16）经 osascript 正常退出并确认无残留后完整备份至 `/tmp/PinBar-old-pre-v01717.app`；`rm -rf /Applications/PinBar.app` 后从已核验 DMG `ditto` 全新复制；安装副本 codesign/AI 资源/0.17.17 复验全部通过；`open -n` 后运行进程 PID `92128`，可执行路径 `/Applications/PinBar.app/Contents/MacOS/PinBar`。未触碰 Keychain、密码库、Profile、Cookie、书签、脚本等用户数据。
- **真机缩放验证（安装版，example.com / www.iana.org）**：状态栏真实点击唤出面板（GUI 点击共 2 次，预算内）；`nav_url.py` 加载 example.com 基线截图 `panel-01-before.png`；CGEvent ⌘= 后 `pinbar.siteOverrides` 落盘 `{"example.com":{"enabled":true,"zoom":2.5}}`，截图 `panel-02` 与基线 SHA-256 不同、OCR 行宽显著增大（页面确实放大）。受控单步实验（⌃X 全局热键唤出面板，面板 key 状态确认）：www.iana.org 已有覆盖 1.1 时按一次 ⌘= → 精确变为 1.25，**一次按键一档、Chrome 档位表与按站点落盘均正确**。
- **真机边界（如实记录）**：①首轮「按 2 次到 2.5」的观测与受控单步实验（1 次=1 档）矛盾，最合理解释是该 host 存在早前旧版本 ×1.25 方案遗留的覆盖基线（旧 clamp 0.5–3.0 与新档位表共用 `pinbar.siteOverrides` 键），非多触发缺陷——受控实验已证明单按单档；②「⌘0 清覆盖 + 重访记忆」的真机闭环未跑完：安装版面板在连续 shell 命令间反复失焦自动关闭（accessory 应用 + 前台为 IDE），后续按键落到前台应用；该两条语义已由单测覆盖（`testMenuZoomInWritesSiteOverrideAndResetRestoresHundred` 断言 ⌘0 后覆盖为 nil 且 pageZoom=1.0；`testRebuiltWebViewHonorsSiteOverride`/`testApplySiteZoomReplaysOverride` 覆盖重访/恢复重放）；③齿轮菜单缩放行与顶部「显示」菜单的真机截图未做（GUI 点击预算已尽），由 `testChromeMenuContainsZoomRow` 与代码审查覆盖。建议下次真人操作时顺手复验 ②③。
- 本发布记录在 tag 后单独 docs 提交，不移动 v0.17.17 tag。

### v0.17.16 发布候选：桌面端环境层与 MenubarX userAgentJs 百分百对齐（2026-12-27）

- 版本更新为 `0.17.16 (61)`；发布范围为 `Sources/WebTweaks.swift`、`Sources/BrowserViewController.swift`、`Sources/AI/AIAssistantTheme.swift`、`PinBarTests/BrowserActionJavaScriptTests.swift`、`PinBarTests/UISnapshotTests.swift`、`CHANGELOG.md`、`project.yml` 与本验收记录。不包含无关的 `preview/settings-center-redesign.html`、`reports/` 以及保持未提交的 `debug-cf-pc-challenge-spin.md`。
- 逆向依据：MenubarX 1.7.5 `userAgentJs`（rea/objdump/strings 与 `/tmp/mbx-rea/tabvc-pseudo.m`、反汇编地址 0x10005af47 起）确认该脚本在每个 Tab、所有 UA（含桌面）document-start、仅主帧无条件注入；插值为实时 `view.frame.width` 与 `view.frame.height - toolbarView.frame.maxY`，模板含 screenTop=0、screen.width/height、outerWidth/Height、document.hidden=false、visibilityState="visible"、`var mxua`、NotificationOverride 与 enter/leavepictureinpicture 的 pipState 桥。
- 已实现：①`TweakJS.deviceEmulation(screenWidth:screenHeight:userAgent:)` 扩展为全 UA 环境脚本，新增 `window.mxua`（`jsStringLiteral` 用 JSON 编码并 `.withoutEscapingSlashes`，防 UA breakout；空串回退 `navigator.userAgent`）与 `pipState` 进入/离开监听（handler 缺失时静默）；②`BrowserViewController` 注入分支重构为「环境层所有 UA 注入（移动用 preset 固定尺寸、桌面传 0 回退实时 innerWidth/Height）+ mobileTouch 仅移动注入」；③注册独立弱引用 `pipState` WKScriptMessageHandler，消息分发在 `[String:Any]` guard 前按消息名截留 Bool 体，写入 `private var pagePictureInPictureActive`，不新增 UI；④Notification 不照搬 MBX 无条件 granted 与 `notify`/`notifyRequest` 旧名，保留 `WebsitePermissionBridge` 更严格的站点授权/UNUserNotificationCenter 实现（有意差异，避免双通知与权限倒退）。
- 顺带修复一个被全量测试中物理鼠标悬停偶然暴露的既有崩溃：`AIAssistantButtonState`（普通 NSObject）的 `mouseEntered(with:)`/`mouseExited(with:)` 被导出为 `mouseEnteredWith:`，与 NSTrackingArea 实际派发的 `mouseEntered:`/`mouseExited:` 不匹配，悬停 AI 按钮即 unrecognized selector；已用 `@objc(mouseEntered:)`/`@objc(mouseExited:)` 显式对齐（运行时反射验证）。
- 本地验证：最终候选源码全量 **457 项 XCTest、0 failures，TEST SUCCEEDED**（2026-12-27，Debug x86_64，`CODE_SIGNING_ALLOWED=NO`，最终日志 `/tmp/pinbar-cf-fix/fulltest-v01716-final.log`）；`DeviceEmulationJavaScriptTests` 新增 3 例（完整表面内容断言含特殊字符 UA、WKWebView 真实执行尺寸/可见性/mxua 转义/pipState `[true,false]` 中继、桌面 0 尺寸回退实时视口）；既有设备切换回归更新为新契约（触摸桥移除、环境层保留且为桌面 0 尺寸参数）；`plutil -lint` 中英文 strings 通过。首次全量日志 `/tmp/pinbar-cf-fix/fulltest-v01716.log` 为 457 项 3 失败（1 个旧契约断言 + 2 个鼠标悬停崩溃连带），均已修复并经 19 项定向复测通过后重跑全量。
- **未完成 / 限制**：发版 CI、DMG 三方校验、全新安装与安装版 sis001 真机复验结果见本节后续发布记录（tag 后单独 docs 提交，不移动 tag）；单元/fixture 测试不等于真机 E2E。真实云端模型、真实账号、Excel/Numbers、第三方 MCP、人工审批与其余既有待验收项不因此次发布自动关闭。

#### v0.17.16 发布与真机记录（2026-12-27 10:10 补记，tag 冻结后 docs-only）

- 代码：release commit `334fcfe`（`feat(browser): align all-UA environment layer with MenubarX userAgentJs`）；annotated tag `v0.17.16` 对象 `c384c49`，`v0.17.16^{}` 与 HEAD `334fcfe` 一致；main 与 tag 均经 `http://127.0.0.1:7890` 代理推送成功。提交显式 add 8 个目标文件，未包含 `debug-cf-pc-challenge-spin.md`（仍未暂存 M）与 `preview/settings-center-redesign.html`（仍未跟踪）；`git diff --cached --check` 干净，commit hooks 正常通过（未 amend / 未跳 hook）。
- CI：tag 触发 Release workflow run `52040244120`（headSha `334fcfec…`，event=push，run_attempt=1）结论 **success**；GitHub Release 已发布：https://github.com/g-star1024/PinBar/releases/tag/v0.17.16 ，release notes 由 CI awk 从本版本 CHANGELOG 小节正确提取（中文正文完整）。
- 产物：`PinBar-0.17.16.dmg`，size `12,542,562`，API `digest=sha256:d5181d3d944ad785a2b7e43dcbdad14e37b7e23a2aea43b4d51671f02eb07519`；全新下载（无断点续传）后本地 `shasum -a 256` 与 sidecar `PinBar-0.17.16.dmg.sha256` 三方一致。挂载校验：`Tools/verify_ai_resources.py` 通过（`skills=56 experimental=49 extraction=True cli_present=False version=0.17.16 build=61`）、`codesign --verify --deep --strict` OK、`lipo -archs = x86_64 arm64`（universal）、Info `CFBundleShortVersionString=0.17.16` / `CFBundleVersion=61`；校验后已 detach。
- 安装：`osascript quit` 正常退出 v0.17.15 实例（PID 45204）；旧包备份至 `/tmp/PinBar-old-pre-v01716.app`（确认 0.17.15）；`rm -rf /Applications/PinBar.app` 后 `ditto` 全新拷贝（避免覆盖残留）；安装后 deep strict 签名与 `verify_ai_resources.py` 复验通过；`open -n /Applications/PinBar.app` 启动安装版 **PID 85936**，进程路径 `/Applications/PinBar.app/Contents/MacOS/PinBar`（非 Xcode Debug 实例）。
- 真机 sis001 复验（2026-12-27 约 10:00–10:07 Asia/Shanghai，屏幕已解锁；面板 WID 148084、1050×794 layer=25；证据 `/tmp/pinbar-cf-fix/ab/final16-1-panel.png`、`final16-2-noshadow.png`、`final16-3-nav.png`、`final16-4-stable20.png`、`final16-5-reload.png`、`final16-6-reload27.png`、`final16-7-renav.png`，OCR 用 `/tmp/pinbar-cf-fix/ocr_text.swift`，未用 Read 查看含成人元素的截图）：
  1. 点状态栏图标唤出面板（第 1 次 GUI 点击），起始页正常；用 ⌘L 键盘导航（`/tmp/pinbar-cf-fix/ab/nav_url.py`，非 GUI 点击）打开 `https://sis001.com/`，约 12 秒后完整渲染站点桌面版「Sexual Material Warning」免责声明与 **Agree And Enter** 入口（`final16-3-nav.png`），**未出现 Cloudflare 挑战页或无限刷新/跳转循环**；停留 20 秒后 OCR 内容与 URL 稳定（`final16-4-stable20.png`），对应 WebContent 进程 PID 87122 `%cpu=0.0`。
  2. ⌘R 重载（`reload.py`）后，边缘改为返回稳定的 **HTTP 451 Unavailable For Legal Reasons** Cloudflare 页（OCR 见 `Error … HTTP 451 2026-12-27 02:06:32 UTC`、`https://lumendatabase.org/notices/73101162`、`Performance & security by Cloudflare`，cf-ray `a704c2672843e987-ICN`）；随后再次 ⌘L 导航复现同一静态 451 页（`final16-7-renav.png`），间隔 8 秒两次采样 WebContent CPU 均 `0.0%`、etime 连续增长——终端错误页稳定静止，不是挑战自旋/重载死循环。
- 网络边界（如实记录，未改动用户代理客户端、未读任何代理密钥/Cookie）：系统全局代理 `127.0.0.1:7890`（HTTP/HTTPS/SOCKS 均 enable），WKWebView 走系统代理；`curl --noproxy` 直连 `code=000`（不可达）；经代理出口实测 `129.154.61.255`（Cloudflare 边缘 ICN 首尔），连续 5 次 `curl https://sis001.com/` 均 `451`；而凌晨 v0.17.15 复验时出口记录为 `94.177.131.117`——首次冷加载成功与随后重载 451 之间，代理出口地区/节点发生了切换（代理客户端自动选路或外部轮换，不在 App 控制内）。
- **验收结论**：v0.17.16 安装版真机上，原始「sis001 无限循环」现象**未复现**：允许出口下冷导航直接得到站点年龄确认页且空闲无自旋；当前韩国出口遭遇的是站点/Cloudflare 依法执行的**终端 451 法律封锁**（附 Lumen 通知），App 正确稳定渲染而非陷入挑战循环。未闭环部分：①在当前 `129.154.61.255` 出口下无法点击 Agree And Enter 进入论坛做登录/浏览深度 E2E；②「全新 IP 漂移后 Cloudflare 交互式挑战的真人点击→clearance→稳定浏览」闭环仍未在 v0.17.16 上验证（首次成功加载疑似沿用切换前出口/既有 clearance，不能计作新 IP 挑战通过）。建议把代理节点切回此前允许的地区（如 `94.177.x` 出口）后再做一次完整复验；该阻塞来自外部网络/法律策略，非 PinBar 代码缺陷。全过程未读取 Keychain/密码/Cookie 值，未删除浏览器 Profile、Cookie、书签或脚本，未使用 App 外手段清理站点数据。

### v0.17.15 发布候选：注入时机后移、CF 挑战豁免、循环自愈与 MenubarX PC 对齐（2026-12-27）

- 版本更新为 `0.17.15 (60)`；发布范围为 `Sources/ChallengeRecovery.swift`、`Sources/ScriptStore.swift`、`Sources/DevicePresets.swift`、`Sources/BrowserViewController.swift`、`PinBarTests/ChallengeRecoveryTests.swift`、`PinBarTests/ScriptBatchStoreTests.swift`、中英文 Localizable strings、`CHANGELOG.md`、`project.yml` 与本验收记录。不包含无关的 `preview/settings-center-redesign.html`、`reports/` 以及保持现状的 `debug-cf-pc-challenge-spin.md`。
- 根因结论（craft-anything 档案 rev.18 + 真机/代理证据）：sis001.com 无限循环以 FlClash 出口 IP 当天多次漂移（`64.120.94.207→128.1.186.55→16.163.129.64→94.177.131.117`）导致与 IP 绑定的 `cf_clearance` 失效为主因，叠加前一日启动的长生命周期 PinBar 进程（PID 68380）内陈旧挑战状态与 WKWebView 网络进程长连接；凌晨 A/B 实测完全退出重启后两个全站 document-start 用户脚本保持启用、复选框一次点击即过，「脚本必然致循环」证据不足，但按用户明确要求将注入默认后移。
- 已实现：①`ScriptStore.load` 解码后按 scripts.json 绝对路径 SHA256 的 UserDefaults 一次性标记把全部 `runAtStart` 迁移为 false 并落盘，迁移仅一次，之后用户显式改回 document-start 不覆盖；②`ChallengeRecovery.userScriptGuardJavaScript(runAtStart:)` 拼入每个用户脚本 IIFE 与 CSS（start 仅挑战域名/路径豁免，end 加挑战标题与 DOM 兜底）；③`TweakJS.interactionState`、`xUsernameCompositionGuard` 改 documentEnd，API shim 类早期注入保留；④`ChallengeLoopDetector`（45s 窗口 ≥3 次挑战信号 → 每 host 每次运行最多一次 `rebuildWebView` + `challenge.loop_rebuilding` toast，与 v0.17.14 持久 UA 状态机解耦）；⑤UA 逐字对齐 MenubarX 1.7.5 逆向串（Chrome/129.0.0.0 三平台、Edg/129.0.2792.79、Android Chrome/129.0.6668.100）；⑥`WKUIDelegate.createWebViewWithConfiguration` + 私有 `PopupWebViewCoordinator` 页内弹窗（复用系统 configuration、关闭条/进度条/webViewDidClose 移除），`navigationType == .other` 的 targetFrame==nil 导航放行给弹窗代理，链接点击分流不变；⑦删除密码检测脚本重复注册。
- 本地验证：最终候选源码全量 **454 项 XCTest、0 failures，TEST SUCCEEDED**（2026-12-27，Debug x86_64，`CODE_SIGNING_ALLOWED=NO`）；新增 9 个用例（循环检测 5、CF 守卫 2、迁移 2）；`plutil -lint` 通过；守卫 JS 实际生成后 `node --check` 与 6 组桩环境行为验证全部符合预期。
- **未完成 / 限制**：屏幕锁定（`CGSSessionScreenIsLocked=True`）导致本版本 Debug 构建（PID 65952）的 sis001 真机截图/OCR/合成点击 E2E 无法完成，按用户选择先推进发版准备；v0.17.14 的真机 A/B 与 MenubarX 对照不得算作 v0.17.15 PinBar 真机 E2E 通过，安装后仍建议在解锁环境补一次「真人点复选框 → 进入年龄警告页」复验。真实云端模型、真实账号、Excel/Numbers、第三方 MCP、人工审批与其余既有待验收项不因此次发布自动关闭。
- 发布结果：release commit `c0f7454785d477cd2aaa77125fabcb95c0dc7534`，annotated tag `v0.17.15`（tag 对象 `5c9873eac38ecd4850c94cc7adf78b7af61a402c`）解引用到同一提交；[Release CI run 52032890237](https://github.com/g-star1024/PinBar/actions/runs/52032890237) conclusion `success`（build job 约 4.5 分钟，headSha 与 release commit 一致，10 个步骤含 universal Release、资源校验、CHANGELOG 提取与 Release 发布全部成功）；[GitHub Release v0.17.15](https://github.com/g-star1024/PinBar/releases/tag/v0.17.15) 已发布。
- 实际全新下载 `PinBar-0.17.15.dmg` 到 `/tmp/pinbar-v01715-install/`（未使用断点续传），大小 **12,538,489 字节**，SHA-256 `a2b5283da3e40768a64ada610e2c7fece9d1664ee362a6ef7648d67b67ba921a`，与 Release Asset API `digest`（`sha256:a2b5283d…`）及随附 `.sha256` sidecar 三方一致。
- 挂载卷 `PinBar 0.17.15` 校验：`verify_ai_resources.py` 通过（skills=56、experimental=49、extraction=True、cli_resources_absent=True、version=0.17.15、build=60）；`codesign --verify --deep --strict` 通过；`lipo -archs` 为 `x86_64 arm64`；Info.plist `CFBundleShortVersionString=0.17.15`、`CFBundleVersion=60`。校验后已 detach。
- 安装结果：安装前 `/Applications/PinBar.app` 为 0.17.14，已完整备份到 `/tmp/PinBar-old-pre-v01715.app`；退出全部 PinBar 实例（含 Xcode Debug PID 65952，无残留进程）后 `rm -rf /Applications/PinBar.app` 再用 `ditto` 从已核验 DMG 全新复制。安装副本复验 codesign、AI 资源、双架构与 0.17.15 (60) 全部通过；`open -n` 后唯一运行进程 PID `45204` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`，无 Debug 进程计入安装验证。未删除或重置 Keychain、密码库、浏览器 Profile、Cookie、会话、书签、下载或其他用户数据；`~/Library/Application Support/PinBar/scripts.json` 的 document-end 一次性迁移为代码预期行为（76 个脚本 `runAtStart` 全部置 false，脚本内容无丢失）。
- **发布后真机站点复验（2026-12-27 08:55，安装版而非 Debug）**：屏幕解锁后通过真实 CGEvent 点击状态栏图标唤出面板（window id 147493，1050×794），安装版 PID 45204 加载 `https://sis001.com/` 后 OCR 直接读到 `Sexual Material Warning:` 与 `Agree And Enter` 按钮，无 `Just a moment`、无 Turnstile 复选框（`ocr_checkbox` 返回 `NOT_FOUND`）、无验证循环；间隔 8 秒两次整窗截图（`final-04-installed-stable.png` / `final-05-installed-stable2.png`）SHA-256 完全相同（`ddda87e64d77a492cc2d2d6cdd30e2917edc07944b0d2bb45d8619d1eae1e132`），证明页面静止、无 meta-refresh 重载。OCR 全文存 `/tmp/pinbar-cf-fix/ab/final-04-ocr.txt`。未点击 `Agree And Enter`（沿用既有验收边界，不进入成人论坛），未清除 Cookie/Profile。
- **该真机证据的边界（如实记录）**：当时代理出口 IP 为 `94.177.131.117`，与 2026-12-27 01:32 凌晨 A/B 时相同，IP 已稳定约 7 小时，WKWebsiteDataStore 中凌晨获得的 `cf_clearance` 仍有效；因此本次证明的是「v0.17.15 全新安装进程在有效 clearance 下稳定加载 sis001 且无循环、无回归」，**不是**「IP 漂移导致 clearance 失效后全新挑战的真人点击闭环」——后者仍需在下次节点切换/换网络后补验；本次未做主动清 Cookie（约束：只能用 App 内 WKWebsiteDataStore API 且会污染 IP 信誉，未获明确授权不执行）。
- 本发布记录在 tag 后单独提交，不移动 v0.17.15 tag。

### v0.17.14 发布候选：Cloudflare 挑战页单向 Safari-UA 自愈（2026-12-26）

- 版本更新为 `0.17.14 (59)`；发布范围仅包含新增 `Sources/ChallengeRecovery.swift`、`Sources/BrowserViewController.swift` 接线、`Sources/BotChallengeBypass.swift` 头注释、新增 `PinBarTests/ChallengeRecoveryTests.swift`、中英文 Localizable strings、CHANGELOG、`project.yml` 与本验收记录。不包含无关的 `preview/settings-center-redesign.html`、`reports/` 以及非本次修改的 `debug-cf-pc-challenge-spin.md`。
- 根因（同机 A/B/A 证据）：桌面档持久化伪装 Chrome/129 UA（`pinbar.userAgent` 优先级高于 v0.17.13 的 Chrome/143 代码常量）与真实 WebKit 引擎指纹不自洽（缺 `navigator.userAgentData`、`window.chrome`）；伪装 UA 下 CGEvent 真人坐标点击 Turnstile 复选框后 `cf_chl_rc_ni` 被重写、复选框复位、78 秒仍卡住；切回原生 Safari UA 后同一真人点击流程通过。系统/显式代理重建（`127.0.0.1:7890`，出口 `64.120.94.207`，colo=SIN）经 A/B/A 证明非主因。
- 已实现：页面 didFinish 后延迟 6 秒执行只读 `probeJavaScript`（标题/正文前 1500 字符/挑战元素布尔值，无点击、提交、跳转）；`ChallengeRecovery.isChallenge` 要求验证话术命中且有 Cloudflare 佐证（标题「Just a moment」可单独判定）；`State.decide` 对每个 host 至多返回一次 `.switchToNativeUA`（仅当当前 `effectiveUserAgent(forHost:)` 非空），通过既有 `SiteOverrides.useSafariUA(host:)` 持久化并以当前 URL 重建 WebView，单向不回切；重建后仍挑战则每 host 一次 `.showGuidance` toast，引导手动点击复选框，不自动操作跨源 iframe。
- 本地验证：最终候选源码全量 **445 项 XCTest、0 failures，TEST SUCCEEDED**（2026-12-26 06:50，Debug x86_64，`CODE_SIGNING_ALLOWED=NO`，日志 `/tmp/pinbar-cf-fix/fulltest-v01714b.log`）；新增 `ChallengeRecoveryTests` 15 例覆盖识别、真阴性、状态机与探测脚本无副作用；`plutil -lint` 通过；新增源文件后已用 XcodeGen 重新生成被 gitignore 的 `PinBar.xcodeproj`。
- 真机证据（Debug 构建，非安装版）：两次自动写入 `sis001.com forcesSafariUA=true`（偏好域 `com.pinbar.app`，覆盖 JSON 184→236 字节）并带挑战 URL 重建；06:45 重建后 Cookies.binarycookies 健康重写为 20089 字节，`cf_chl_rc_ni` 消失，保留 `cf_clearance`、`cdb2_sid`、`cdb2_uvStat`。未读取/打印任何 cookie value 或 Keychain 秘密。
- **未完成 / 限制**：未在新构建上跑满「全新干净会话 → 全自动点复选框 → 进入论坛列表」的无人值守 E2E（用户在前台使用机器、面板跨 Space 失焦自动关闭，合成点击自动化不可观察；且成功进入论坛的截图来自 Edge/Chrome/MenubarX，不得算作 PinBar 证据）。Cloudflare 与 IP 信誉强相关，不承诺所有网络下自动通过；⌘O 外部浏览器为兜底。真实云端模型、真实账号、Excel/Numbers、第三方 MCP、人工审批与其余既有待验收项不因此次发布自动关闭。
- 发布结果：release commit `03b39d7b2be43398d802087fe46efa217a41f386`，annotated tag `v0.17.14`（tag 对象 `443fc4284649ef242cb4cb58ec604b439212a3ea`）解引用到同一提交；[Release CI run 51879005404](https://github.com/g-star1024/PinBar/actions/runs/51879005404) conclusion `success`（build job 4m40s，headSha 与 release commit 一致）；[GitHub Release v0.17.14](https://github.com/g-star1024/PinBar/releases/tag/v0.17.14) 已生成，Release notes 由 CHANGELOG `## v0.17.14` 小节经 CI awk 提取。
- 实际全新下载 `PinBar-0.17.14.dmg` 到 `/tmp/pinbar-v01714-install/`（未使用断点续传），大小 **12,501,860 字节**，SHA-256 `ac3f27648e5f185fb73a34359cc85edd39c01ec036fae6d019dda9cc38aedef7`，与 Release Asset API `digest` 及随附 `.sha256` sidecar 三方一致。
- 挂载卷 `PinBar 0.17.14` 校验：`verify_ai_resources.py` 通过（skills=56、experimental=49、extraction=True、cli_resources_absent=True、version=0.17.14、build=59）；`codesign --verify --deep --strict` valid on disk / satisfies Designated Requirement；`lipo -archs` 为 `x86_64 arm64`；Info.plist `CFBundleShortVersionString=0.17.14`、`CFBundleVersion=59`。校验后已 detach。
- 安装结果：安装前 `/Applications/PinBar.app` 不存在（更早的 0.17.12 备份保留在 `/tmp/PinBar-installed-01712-hold.app`）；`osascript quit` 结束唯一 Xcode Debug 实例（PID 97310）并确认无残留进程后，`rm -rf /Applications/PinBar.app`（目标本不存在）再 `ditto` 从已核验 DMG 全新复制。安装副本复验 codesign、AI 资源、双架构与 0.17.14 (59) 全部通过；`open -n` 后唯一运行进程 PID `88425` 的可执行路径为 `/Applications/PinBar.app/Contents/MacOS/PinBar`，无 Xcode Debug 进程计入安装验证。未删除或重置 Keychain、密码库、浏览器 Profile、Cookie、会话、书签、下载或其他用户数据（Cookie 库仍为原 20,089 字节文件，`~/Library/Application Support/PinBar` 保留）。
- 本发布记录在 tag 后单独提交，不移动 v0.17.14 tag。
