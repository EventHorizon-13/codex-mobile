# 原生 iOS 开发需求追踪

基线为 [v1.1 开发提示词](https://github.com/EventHorizon-13/codex-mobile/blob/master/Codex-Mobile-Development-Prompt.md)。表中「源码」表示已有实现，实际构建、端到端及真机结果另行记录。

## 最新修订：仅所有者登录

以下记录涉及多用户、角色管理的部分已由[单人所有者模式](account-gateway.md)取代。Bridge 协议仍为 1，能力新增 `ownerOnly: true`、`accounts: false`；新设备签发必须明确同意所有者权限。原生连接拒绝旧多账户网关，原网站的登录与配对不变。Linux 本地 25 项 Rust 测试、Clippy、模拟 WebSocket 鉴权与撤销、升级回滚测试通过；未连接用户主机或改变其部署。

## 当前总装与交付门禁

以下为本轮总装增量，覆盖下方早期记录中的同名条目；未列实测的项目不得据此判为通过。

| 范围 | 当前证据与限制 |
| --- | --- |
| iOS 界面及品牌 | 会话、侧栏、输入框、队列/审批、主题、管理入口和 Git/文件页已合入。用户选定 B · Prism；源码包括三套矢量及分层图标，B 已接入兼容资源、着色和深色资源、启动和应用内品牌图。Linux 上完成 Swift 语法解析及项目/本地化/资源检查；Icon Composer、Clear、Apple SDK 构建和真机外观不算通过。 |
| 会话和业务存储 | [本地数据库、队列和历史验证](business-storage.md) 记录分页导出、账户隔离、去重、恢复及模拟 RPC。可手动分批同步授权的常规与归档 CLI 历史，使用有界本地索引，并非服务端全文检索；队列支持文字、图片和技能，仅前台当前会话自动推进。原账户入口已由[单人所有者连接](account-gateway.md)取代。当前 21 项 Swift 本地测试通过，未实测 iOS Keychain、后台恢复、真实 TLS 或真实 Web 配对。 |
| Bridge 和第三方模型 | 已合入 Chat Completions 转换、设备管理、受限工作区 Git/文件、受信任供应商目录、配置备份/恢复、技能和 MCP 管理。多用户网关已退役，见[所有者迁移说明](../../server/ACCOUNTS.md)。Linux 29 项测试、发布编译及单用户模拟联调通过。[Bridge CI #2](https://github.com/EventHorizon-13/codex-mobile/actions/runs/48972146212) 在账户增量之前的 afd9ae9 通过了 Linux 和 macOS 的 ARM64/x86-64 构建及双架构 OCI 打包；未验实际供应商、双用户正向隔离或 24 小时并发。 |
| 交付 | [Xcode CI #25](https://github.com/EventHorizon-13/codex-mobile/actions/runs/48972146190) 的 CI 快照 afd9ae9 已编译并生成未签名 IPA，该次跳过模拟器，也未包含后续账户增量。未发布正式版；仍需复验增量、模拟器、真机、覆盖率、资源和平台兼容性。 |

## Build 15 外观修订

- Web 优先入口仍连接现有主机；样式只在本 App 的已确认同源、结构兼容的 Web 主文档生效。聊天内容、设备配对、主机模型和执行审批逻辑不变。iPhone 紧凑布局显示浮出侧栏；宽布局保留原本侧栏。
- 聊天内容保持可读，玻璃用于操作与导航层；侧栏拖动时才逐渐模糊背景，焦点与滚动位置不随侧栏位移。提高对比度或降低透明度时回退为清晰表面。原生用 iOS 26 系统玻璃，Web 是 WebKit 样式而不是苹果原生材质。
- 本地浏览器以公开页面外壳和合成内容验证了点开/点外关闭、拖动开合、模糊插值、44 点图标触控区、减少动效、提高对比度、宽布局以及跨源不应用样式。该验证不等同 iOS 真机材质、真实账户或远端部署验收。［[Apple 材质设计指南](https://developer.apple.com/design/human-interface-guidelines/materials)］

## 早期分支基线（历史记录）

| 章节 | 当前实现 | 待完成或验证 |
|---|---|---|
| 01 项目定位 | SwiftUI iOS/iPadOS，复用官方 App Server | 名称和商标核查 |
| 02 技术栈 | Swift 6，iOS 16 部署目标，Keychain，SQLite，原生玻璃及 Material 兼容 | 实际 iOS 版本矩阵及 Rust 服务端 |
| 03 整体架构 | 标准 App Server WSS 和现有 Codex-Mobile-Web Socket.IO，Web 设备配对及 Keychain 凭据 | Rust Bridge、进程调度、多用户进程隔离 |
| 04 模型供应商 | 使用服务端已配置模型，支持模型与推理强度选择 | Provider 配置管理、跨供应商切换、Responses/Chat Completions 转换与实测 |
| 05 视觉规范 | SwiftUI 系统导航、玻璃输入框、系统/浅/深/纯黑、强调色预设、紧凑模式 | 自定义色值及主题导入导出，真机辅助功能与视觉验收 |
| 06 布局 | 侧栏、对话、近期/归档历史、服务器、项目、模型和设置 | 独立文件浏览和 Git 状态、差异沿用 Web 网关，其他 Git 操作待补齐 |
| 07 Agent | 发送、追加指令、中断、流式文本、命令及文件审批、折叠工具条目、Markdown 表格、基础多语言词法高亮、基础 ANSI SGR 日志、Unified/Split Diff | LaTeX、Mermaid、隔离 HTML 预览、完整审批类型和队列；高亮和 ANSI 的完整语言/颜色覆盖待完善 |
| 08 会话 | CLI 会话列表、分页、标题查询、重命名、归档/恢复、分支、本机置顶与草稿、导出已加载消息 | 全文搜索、删除、从指定历史消息分支、跨设备同步、附件缓存 |
| 09 文件及 Git | 通过 Web 网关浏览文件和查看 Git 状态、差异；隐藏文件开关、PDF/图片预览、基础代码高亮和分栏 Diff | 工作区全文搜索、Git 写操作、文件引用与大文件分页；真机验证 |
| 10 MCP 和 Skills | 查询 MCP 状态和工具列表、查询并引用 Skills | 安装/卸载、编辑配置、工具调用记录、快捷命令、配置管理 |
| 11 安全 | 默认 WSS、系统 TLS 验证、Keychain、设备认证锁、手动审批，有限重连 | 多用户与管理员、远程设备撤销界面、证书指纹、服务端审计与权限隔离；待审批重连恢复需实测 |
| 12 性能 | 有界帧和请求、合并流式刷新、惰性滚动、分页、图片降采样 | 资源预算、1000 条消息、ProMotion 和长期运行实测 |
| 13 代码规范 | 独立 Xcode 工程、Swift Package 协议测试、中英文使用文档 | SwiftLint、Rust workspace、完整架构和跨端协议矩阵 |
| 14 测试 | 协议测试实现、XCTest 原生入门界面测试、macOS CI 工作流 | 测试运行结果、覆盖率、真实协议链路、所有系统与真机/性能验收 |
| 15 版本与发布 | 原生客户端版本以 Xcode MARKETING_VERSION 为准，模拟器 CI 和手动构建未签名 IPA 工作流 | 实际 IPA、签名、发布、更新/回滚、Rust 制品。现有仓库仍按 MIT 分发 |
| 16 图标 | Slate、Cobalt、Iris 三份可编辑向量草案 | 用户选择后制作 Icon Composer 工程、兼容 AppIcon 和系统外观验证 |

## 当前架构

```mermaid
flowchart LR
  UI[SwiftUI iPhone / iPad] --> State[WorkspaceModel]
  State --> Local[SQLite drafts and pins]
  State --> Keychain[Keychain bearer token]
  State --> WS[URLSession WebSocket and JSON-RPC]
  WS --> AppServer[Codex App Server]
  AppServer --> History[Native Codex history]
  AppServer --> Provider[Configured model provider]
```

- 客户端启动握手使用 `initialize` 与 `initialized`。JSON-RPC 请求和异步服务端请求可并行处理，服务端发来的审批 ID 保持原始数值或字符串类型。
- 读取历史优先采用 `thread/turns/list`，对返回方法不存在的版本回退到 `thread/read`。断线后读取服务端状态，客户端不会自动重新发送变更请求或审批。
- 服务器信息按配置 UUID 存储，凭证在 Keychain，草稿与置顶在 SQLite。连接切换会清空实时状态。旧服务器的异步响应不能修改新会话。
- 截至当前开发，协议方法和结构已与 OES 上 `codex-cli 0.172.0` 的生成 schema 核对。PWA 仓库基线为 0.155.1，原生连接在该版本上的兼容性尚未验证。
- iOS 本轮源码最低部署目标为 16.0。OES 是 Linux ARM64，缺少 Swift、Xcode 和 iOS SDK。iOS 编译、模拟器 UI、真机与签名尚无本地结果。

界面参考 Apple 的 Landmarks 示例中原生侧栏、层级留白和浮动控件的组织，并保留系统正文、辅助功能字号和对比度。对话正文采用普通背景，玻璃用于输入框和系统导航。 [Apple WWDC SwiftUI 设计示例](https://developer.apple.com/videos/play/wwdc2025/323/) · [Apple Liquid Glass](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)


## 渲染与文件浏览增量

- 新增纯 Swift 词法高亮、基础 ANSI SGR 和 Split Diff 解析器及回归测试。未知语言和超过 128 KiB 的代码使用纯文本回退；完整源码复制保留。ANSI 预览限制为 128 KiB，原始日志可复制；不执行终端控制指令。
- 文件浏览增加隐藏文件开关、PDFKit 预览和 ImageIO 2048 像素缩略图；未新增远程写权限。文件服务端授权仍由现有网关负责。
- CI 将 Swift Package 测试加入 IPA 构建门禁；模拟器及真机仍需独立验证。此变更不代表全量需求已完成，不触发正式发布。


## Rust Bridge 增量

新增 Cargo workspace、单可信系统用户的回环 stdio Bridge、Bearer 鉴权、请求 ID 隔离、断线后未决审批重放和有界队列。仅为单用户传输基础，不是多用户安全隔离；真实 Codex 联调、资源调度、SQLite 多用户权限、模型转换、设备撤销及部署仍未完成。CI 只执行关键鉴权/恢复测试、Clippy 和目标平台编译，不重复执行全量 iOS 测试。


## 0.5.3 界面和模型目录

- 对话顶部采用返回圆形按钮、会话标题与工作区/服务器副标题、新建和更多共享胶囊；输入框常驻双层布局，上下文显示剩余比例与真实 token 数。波形按钮为朗读最近回复，不冒充实时语音对话。
- 设置新增独立关于页，从 Bundle 读取实际版本及构建号。
- 模型目录增加隐藏模型开关、供应商来源提示、分页与缓存合并。Web 网关修正 cursor/limit 透传，并允许模型能力查询独立失败。服务端未返回的模型不会凭空添加；跨供应商切换仍需服务器支持。旧部署需更新网关才能获得服务端修复。


## 0.5.4 富文本预览

- Markdown 支持完整闭合的 `$$` / `\\[...\\]` 公式块和常见行内数学定界符；LaTeX、Mermaid、HTML 围栏块可进入独立原生导航预览页，保留源代码。行内公式目前通过预览按钮查看，不宣称原生行内排版。
- KaTeX 0.19.1 和 Mermaid 12.4.1 在构建期打包到 App，运行时无 CDN 依赖；Mermaid strict、KaTeX trust=false、限制输入及外部资源，HTML 采用禁用脚本的 sandbox iframe。Mermaid 12 上游面向 Safari 17.4+，旧 iOS 保留源码查看，渲染兼容性和真机视觉仍需验证。构建和单元测试以 Actions 实际结果为准。

### Native visual reference follow-up

The updated reference is a dark-first iPhone conversation with an edge-to-edge
transcript, floating compact header, bottom composer, and frosted anchored menus.
iPad keeps a real split layout. Navigation, composer, popovers, and model /
approval controls should use native iOS 26 glass where appropriate; older iOS
and Reduce Transparency retain readable controls. The supplied screenshots are
private references, not app resources or CI fixtures.

Acceptance checks for this pass (not completion claims):

- Phone: the history control is actionable and opens the real host conversation
  list; reopening a CLI conversation restores its transcript without inserting
  a duplicate. Scope, loading, genuinely empty results, and errors are distinct.
- Composer: pick a test photo and a file, show both in the draft, remove one or
  send both explicitly. Unsupported host workflows fail visibly and keep the
  draft. Nothing is uploaded merely by opening a picker.
- Dictation: microphone is an explicit action; test on a supported iPhone
  offline, verify editable transcript and stop/cancel, then deny permission and
  confirm typed composition still works. Simulator results do not prove this.
- Visual review: verify phone conversation/menus and tablet split with
  synthetic content before declaring the layout ready.

Model routes are part of the same acceptance pass. The host's built-in OpenAI
Codex authentication, OpenCode Go, and administrator-configured compatible
services must be distinguishable. Verify the chosen provider as well as model
ID: a configured provider's catalog, a new conversation using its selected
route, and streamed output through that route. Duplicate model IDs across
providers must not collapse into one route. Report explicit incompatibility
rather than silently falling back or assuming an existing session can resume
under a different provider. Synthetic traffic proves routing only; do not
claim that a real account, subscription, or model is available from that test.
References: [Codex App Server](https://learn.chatgpt.com/docs/app-server),
[OpenCode Go](https://opencode.ai/docs/go/).

## 0.5.6 截图主题重构

- 手机端改为覆盖全宽的主题抽屉：纯黑/主题背景叠加左侧渐变，主导航为 Home、Dot（进入项目/工作区）、Codex、图像、更多；置顶与聊天列表保持单行 18pt 排版，底部保留蓝色 New 胶囊及搜索/设置胶囊。历史筛选、主机加载/错误/空状态、本地消息搜索、分批历史同步、隐藏与永久删除等新能力保留在抽屉内。
- 对话页重做顶部与首页：左上为两行菜单玻璃按钮，右侧为 waveform 与 car 胶囊，已打开会话居中显示标题菜单；首页显示时段问候和 “How can I help you?”，连接/重连状态由底部控件承载。
- 底部控制条按截图拆为模型控制行和输入区：左侧 bolt 打开推理强度滑轨，中间显示推理强度与模型名称，右侧刷新模型；滑轨为 86pt 胶囊轨道、蓝色激活块、白色 54pt 滑块与刻度点。输入区继续保留附件（相机/照片/文件）、队列、提示词库、权限、上下文用量、听写、停止/发送与附件预览。
- 设置页重做为黑色分组卡片：服务器状态与延迟点阵图、Server Details（含 Bridge Server Management）、Appearance、Sessions、Voice、Notifications、Controls & Shortcuts、About、Send Feedback、Privacy Policy，并增加设备认证、缓存上限和清理本机缓存。
- Appearance 与 Themes 页提供 System / Light / Dark、Custom Accent、Conversation Background、Compact 和主题文件导入导出；Themes 提供 System、OpenCode、Tokyo Night、Catppuccin、Dracula、Rosé Pine 六套实际生效的明暗色板与代码高亮预览。
- 保留原有 Web 优先入口、Bridge 配对、供应商路由、会话与模型分页、流式消息、命令/文件审批、队列与本地历史、附件、听写、朗读、LaTeX/Mermaid/HTML 离线预览、文件/Git 查看，以及驾驶模式与图像入口。
- 验证范围：在 OES（Linux）完成源码级静态检查与本地化键检查；当前主机无 Swift/Xcode，真实编译与 unsigned IPA 以 macOS GitHub Actions `unsigned-ipa` 结果为准，未在本地执行 `swift test`、模拟器 UI 测试或真机签名构建。
