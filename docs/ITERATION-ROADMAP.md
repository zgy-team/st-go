# ST-Go 迭代开发与验收路线

> 版本：v1.0 · 2026-12-25
>
> 本文是执行优先级与交付清单；[app-design.md](app-design.md) 定义产品架构、协议和性能预算，[AGENTS.md](../AGENTS.md) 规定跨设备协作。发现矛盾时先核对实际实现与兼容契约，更新相关文档，不降低验收标准。

## 1. 目标与非目标

**核心体验：手机负责阅读、输入和楼层管理；电脑负责原生生成、柏宝绘及其他酒馆扩展；文字和图片自动同步，无需手动刷新或回到电脑操作。**

- 保持 Flutter + Dart 协议层 + 原生平台适配，Android 首发；Windows、Linux、macOS 可并行开发，后续扩展其他平台。
- 优先保证数据隔离、任务可靠性、免刷新、正文保真和长聊天性能。现有功能不因重构被删除。
- 酒馆仍是事实源，App 缓存不作为服务器聊天写入源；电脑仍走现有 st-remote 协议。
- 不在本轮重写 SillyTavern 核心、不实现手机本地酒馆、不引入大量无需求依赖、不基于 Linux 软件渲染数据提前切换 Kotlin。

## 2. 已核对的基线与待修问题

源码审查基线：[`88a9836`](https://github.com/zgy-team/st-go/commit/88a983616da57e415c78b6aa07d4d8063eddb371)，协议基线 ST 1.19.0 / st-remote-poc 0.1.22。以下为源码路径及审查结论，尚未由本轮独立 Android / Flutter 运行复现；执行者须在最新 SHA 上先构造回归，再修改。

| 编号 | 优先级 | 现象 / 根因证据 | 完成标准 |
|---|---|---|---|
| R01 | P0 | [本地数据按 URL 隔离](../app/lib/core/app_db.dart#L22-L85)、[repository 缓存键](../app/lib/core/repository.dart#L13-L75)，会话含 handle 但未传给仓库。同源不同账号存在跨账号读取缓存风险。 | 已认证账号 + 服务端身份隔离，旧无归属数据隔离；切账号、离线、注销不串数据。 |
| R02 | P0 | [会话存储](../app/lib/core/session_store.dart#L49-L69) 安全存储失败后可能回退未加密文件；[client URL](../packages/st_client/lib/src/client.dart#L59-L69) 未在公共网络层统一拒绝 HTTP。 | 跨平台凭据安全持久化，失败明确降级，不明文写盘；HTTPS / 证书与跨源凭据边界实测。 |
| R03 | P0 | [enqueue 异常](../app/lib/core/repository.dart#L126-L153) 将所有 StException 标为 failed；[待定恢复](../app/lib/features/reader/reader_page.dart#L432-L485) 自动只认 queued/sent；发送按钮未锁住未知任务。已提交但收不到回执可能被误分类。 | 请求 ID 持久化、明确拒绝/未知区分、按原请求对账，用户未知结果时不会制造重复任务。 |
| R04 | P0 | [reader 轮询](../app/lib/features/reader/reader_page.dart#L349-L375) 在 chatVersion 变化即停止；未开始任务时不持续观察聊天，后台切换也可能中断轮询。用户消息写入早于回复和后到图片。 | 任务生命周期与快照同步独立；无刷新接收用户楼、电脑回复、迟到图片及电脑主动更新。 |
| R05 | P1（发布阻塞） | [快照](../app/lib/core/app_db.dart#L117-L199) 基线全量读出并删除重写消息；2026-12-25 核对：v1.2.0+3（`9754cc5`）起 `AppDb.saveSnapshot` 已在事务内比较旧 payload、只 upsert 变化楼层并删除缺失楼，但读取仍全量、全量编码/比较仍在调用 isolate；[阅读器](../app/lib/features/reader/reader_page.dart) 原将全量列表驻留（v1.15.0+20 已接入缓存尾页与向上按需分页、在线全量替换/搜索导出补全并保留锚点），[显示](../app/lib/features/reader/reader_page.dart#L1026-L1028) 直接 Markdown。 | 窗口读取、按变更写入、独立渲染文档与缓存，正文标签/正则和图片保持保真。 |
| R06 | P1（发布阻塞） | [M0.5](performance/M0.5.md) 为 Linux host 软件渲染初测；[M2](performance/M2.md) 主机侧 12+17+58 项通过是历史报告，真实设备未测。 [基线 CI](https://github.com/zgy-team/st-go/actions/runs/51735652262) format check 失败，后续测试跳过。 | 修复 CI；补测试矩阵及真机/隔离酒馆验收；严格区分主机、模拟器和真机。 |

严重程度由实际复现和影响范围校正。发现同根因的 Issue 或已有候选修复时优先复验，不重复实现；不同根因另行记录。

## 3. 执行顺序

```mermaid
flowchart TD
    A["I0 · 基线与CI"] --> B["M2.1 · 账号/凭据/回执安全"]
    B --> C["M2.2 · 免刷新同步协调器"]
    C --> D["M1.5 · 正文渲染与窗口化缓存"]
    D --> E["M0.5 · 真机性能和端到端门禁"]
    E --> F["M3 · 阅读体验与柏宝绘手动操作"]
    F --> G["M4 · 电脑后台接单"]
    G --> H["M5 · 多平台正式发布"]
```

中间阶段可在相互独立目录并行准备，但只允许在依赖满足且最终集成 SHA 复验后标记完成。不得为等待真机而停止无依赖的安全修复，也不得因提前落码就宣称通过门禁。

### I0：建立可复现基线（优先）

- 同步最新 main，查重当前 Issue/PR/提交；按 AGENTS 记录认领、目录与共享接口。保留协作者改动。
- 先跑格式、各 package 测试、Flutter analyze/test；针对 [CI](../.github/workflows/ci.yml) 的实际失败仅修相应格式/路径等问题，不删测试、不取消门禁、不混入业务变更。
- 建立独立 mock HTTP 服务、合成角色/聊天、两账号相同文件名、任务回执序列、2000 楼混合 fixture；测试临时目录和日志不带真实数据。
- 增加阶段回归的可重放脚本，记录开始 SHA、工具链、实测命令与结果。CI 不可用时运行本地等价命令并标注 CI 未通过。

**退出条件：** 基线报告、环境信息、可执行回归输入；格式、分析及可执行基础测试通过。如缺 Android 真机，记录并继续可做的 L1/L2。

### M2.1：账户安全与请求一致性（R01–R03）

**A. 账号与本地数据**
- 定义不可混淆的 `AccountScope(serverIdentity, authenticatedHandle)`；规范化 HTTPS origin，保留部署路径；同服务器不同账号、同名角色/聊天不得碰撞。
- 注入当前会话的 scope 与 generation token 到 repository、AppDb、kv、pending、draft、avatar/image、阅读偏好及运行时 provider。所有异步写回校验仍属于原会话；切换账号取消或隔离在途任务。
- SQLite 版本化迁移：旧记录若不具备可验证归属，保留隔离区，不自动认领到新用户。仅在确认所属且无冲突时迁移；保存前后条数、字段与完整性对照。默认不清历史、草稿或未对账请求。
- 登录失败、401/403、主动注销要明确当前会话有效性，不能借用上一账号的缓存降级显示。安全存储失败采取仅本会话内存使用或清晰阻断持久化；不允许静默写明文。清理历史明文会话须谨慎处理迁移和失效，不能自动删除无备份的用户数据。
- 网络层统一 HTTPS、证书与 Cookie/CSRF 作用域；同源资源、重定向及 Web 兜底都遵守认证边界。

**B. 待定请求与幂等**
- 明确设计状态：已持久化待提交、已确认入队、明确被拒绝、等待核对、终态、无法确认。落盘包含原始 action/text/ref/destination/target/epoch/requestId 和账号；失败状态不等于可重试。
- enqueue 之前持久化并锁住同账号/目标的未解决互斥操作；收到明确拒绝才释放。网络超时、连接中断、非预期响应、App 崩溃视为结果未确认。恢复时只使用原 ID；先获取当前 epoch 和任务状态。
- 插件 0.1.22 的 `observe.jobs` 仅保留最近部分任务，且 [recovery-status](https://github.com/zgy-team/st-remote/blob/32c03c99b2a4e3dbbb8d033763e259e048cb9fcc/st-remote-poc/server/st-remote-poc.mjs#L99-L120) 明确拒绝 send。因此 send 通过 observe 对账，非 send 用 recovery-status；查不到、版本变化或 epoch 改变应进入无法确认，绝不自动生成新 ID。若后续要扩协议，先做契约与向后兼容设计；旧版安全降级，不阻塞客户端其他工作。
- 楼层变更校验原身份、swipe、正文 fingerprint，不以 index 代替身份。只读切换候选版本时不得误改另一 swipe；不适用动作明确禁用。

**验收：** A/B同服务器同角色同聊天隔离；401/断网/切账号期间旧请求迟到；旧库字段及草稿留存；安全存储异常、HTTP 及跨源拒绝；模拟服务已收请求却断开连接，恢复原 ID 只执行一次；明确 409/429、epoch 重启、任务列表截断、App 杀进程，重复点击、错误楼层/错 swipe 均安全。关键场景至少重复 3 次。

### M2.2：任务/快照双通道免刷新（R04）

- 将 page-local 定时器和任务状态提升至 account/target-scoped coordinator（Riverpod service/provider，状态机可单测）；统一网络生命周期、取消 token、single-flight、退避和恢复。
- 任务通道观察 requestId 到明确终态或 unknown；快照通道观察 chatVersion，变化只触发异步读取及增量合并，不停止任务通道。版本只是失效信号，不假装是递增计数；防止旧请求覆盖新快照。
- 当前阅读聊天即使没有手机下单，也应前台低频/事件驱动观察；电脑手动生成、编辑、柏宝绘晚到及其他设备操作都能自动更新。终态后继续阅读同步，不重复执行任务。
- 生命周期：锁屏/后台待回复使用统一调度与平台前台服务，通知点击回到原账号/聊天；无任务空闲停服；网络恢复立即完整对账，不无限轮询或创建重复 timer。
- 只刷新受影响楼层，保留阅读滚动锚点、搜索位置与输入草稿；新增内容提示由用户决定是否跳转。失败、阻塞、未知、离线缓存分别显示明确状态。

**验收序列（真实入口 + mock 可重放）**
1. 发送 → queued → claimed；电脑先保存用户楼（版本 V1） → 文本 replied（V2） → done/配图晚到（V3）。全过程无需刷新；任务最终到达正确终态，图片仍更新。
2. 没有 App 下单，电脑直接生成、编辑、追加图片；当前阅读器自动跟随。
3. 离线后恢复、切换聊天或账号、返回前台/重启、同一版本重复响应；旧快照不会覆盖新快照，无重复发送/定时器泄漏。
4. 开着其他页面、锁屏期间的任务恢复及通知跳转；Android 真机验收缺设备时保留明确待验状态。

### M1.5：原生阅读管线与数据窗口（R05）

- 显示模型与原始 DTO 分离：原消息/原始 swipe → 隐藏占位 → 自定义正文标签提取 → 酒馆显示阶段正则（角色/全局、placement、depth、swipe）→ Markdown / 白名单 HTML AST → 轻量 Flutter Widget。
- 默认支持指定正文标签，缺失时显示中性提示，不回退未过滤的思考或隐藏标签。可配置全局与角色级偏好；规则改变只失效对应派生缓存。源文件及手动编辑视图保留完整原文。
- 真实规则以 ST + 插件夹具对齐。JS 正则与 Dart RegExp 语义差异必须测试；QuickJS 或等价沙箱仅运行受限、可超时、可中止的规则，限制输入、输出、时间、内存，不提供文件/网络能力；恶意/不兼容规则不拖垮 UI。
- 渲染 key 绑定原内容、角色、楼层深度、swipe、正则版本、标签配置、渲染版本。计算和解析移出 UI isolate；仅窗口内与预取范围渲染。大楼层保护、图片按显示尺寸解码、屏外取消、限容量；搜索、滚动、输入不触发整聊天重算。
- SQLite 建立实际分页 API、稳定排序与索引；首次仍可从原生聊天 API 获取全量，之后比较版本及每楼稳定身份，差量写入/合法删除/变更提交原子化。不假设 ST 1.19.0 已有增量聊天 API；先减少本地工作，再评估协议增量，避免改核心。
- 图片依据真实协议合法同源路径、当前 swipe 和 ready 状态加载，会话认证不得跨域泄漏；区分正在生成、已经生成但加载失败、没有图，不展示上一 swipe 的媒体。
- 以有标签/无标签、嵌套/未闭合/转义、Markdown 代码围栏、显示正则 HTML、美化卡片、迟到图、长楼层等金样验证正确性。不要为了性能牺牲视觉和正文保真。

**验收：** 显示内容与合成的酒馆真实输出对比；2000/10000 楼窗口读取与差量更新，读取/写入次数、冷/热首屏、滚动 p95/p99 与峰值内存；变更一楼只重新渲染受影响楼层；同一规则、主题与不同 swipe 缓存不串。至少做一次降级路径、异常规则及回收测试。

### M0.5：真实性能门禁（R06）

保留现有预算，不以主机测试或 APK 空壳代替真机。

| 指标 | A档 / B档 |
|---|---|
| 冷启动可交互 | ≤1.8s / ≤3s |
| 2000楼本地缓存首屏 | ≤200ms / ≤500ms |
| 滑动 p99 | ≤12ms / ≤24ms；A 慢帧率 <1% |
| 2000楼常驻 PSS | ≤220MB / ≤300MB |
| 10k 消息分页读取 | ≤50ms / ≤150ms |
| 单楼投影与显示正则 p95 | ≤5ms / ≤15ms |
| 图片缓存 | ≤64MB |
| 10 分钟前台等待耗电 | ≤3% / ≤5% |
| 后台待回复 CPU | <1% / <2% |
| arm64 split release APK | ≤25MB |

- 用同一合成 fixture、同一设备、同一 profile/release 模式比较 Markdown / HTML / 混合与预解析 AST；普通滚动、快速滚动、首次/返回聊天、长文本、20 张大图、10 次进出分别记录数据。先优化渲染与缓存再决定 UI 技术；替换技术必须带对比与兼容路线。
- 分阶段补充 Windows/Linux/macOS 主机测试、Android 模拟器与真机测试、隔离 ST 1.19.0 + 插件实际注册入口。机型、OS、工具链、分支、实际 SHA、原始日志、p50/p95/p99、次数与缺测项都记录到 performance 文档。
- 设备不在当前环境时继续做 L1/L2 与可移植测试脚本，标记 L3 blocker，不谎称通过也不等待每一步审批。已完成代码可独立提交；发布门仍保持不通过。

### M3：完善高频功能与体验

- 柏宝绘手动 tag（按楼层、原始正文与当前 swipe，能力门 + 不自动重试）、图片查看/保存/失败重试；只使用电脑插件原生按钮/契约，不模拟生成完成事件。
- 角色/聊天导航、最近使用、选定账号/服务器、连接原因、草稿、搜索、楼层操作等流程，优先适合手机单手操作与阅读空间；危险动作确认由 App 用户操作界面完成。
- 视觉：统一字体、层级、间距、按钮状态、主题色和反馈，深浅色、横竖屏、320/390dp、字体放大测试。无意义高亮或状态术语不暴露给用户；大图、正文与键盘适配。
- 导出、诊断、通知、多服务器管理及其他低频功能逐项补齐，保证账号隔离、隐私边界、兼容与错误提示。

### M4/M5：电脑后台接单与多平台

- 先以独立 st-host sidecar 验证无头浏览器运行原生 ST 与现有插件、单 worker 所有权、停止/恢复、账号、性能和故障边界；不重复接单，不在用户生产环境自行启动。
- iOS / Windows / macOS 等平台按实际产品需求独立验收：安全存储、后台限制、窗口与输入、通知、签名、构建。共享协议与业务层不复制；不把某个平台能力强塞给其他平台。
- 发布采用实际标记版本、签名、校验和、更新兼容、许可证说明、CI 与完整验收。无正式版时 README 继续标识开发预览。

## 4. 每轮交付纪律

1. 对照最新 SHA、现有工作、接口与路线编号，自主确定可逆范围；先复现，再最小修复，测试必须能抓住旧问题。
2. 普通实现、修复、离线测试、可逆迁移测试、文档、版本与提交不需要逐项询问维护者。安全范围内自主解除阻塞；权限缺失、实际设备不可用、跨仓库依赖等未解决时，记录 blocker 并继续独立任务。不得绕过授权、生产数据或发布门禁。
3. 依据 [AGENTS](../AGENTS.md) 多设备流程使用独立工作区；每完成一项可独立验收的变更提交一个语义明确的 commit，功能迭代同步版本与变更记录，文档-only 不 bump。不要在共享分支覆盖别人未提交改动、强推或删减测试求绿。
4. 适用时增加/更新 Issue 与关联已有根因；修改前查重，记录优先级、复现、预期、实际和验收项。外部发布、生产配置及其他仓库变更遵循维护者授权。
5. 每个阶段提供 L0/L1/L2/L3 证据矩阵，逐项状态为「通过 / 失败 / 未跑 / 阻塞」，不把自测当独立复验。附实际命令、数据、变更路径、commit、回滚方案和生效条件；更新本路线的进度记录及对应性能文档。
6. 每次验收最后同步远端最新分支，在最终集成 SHA 上再次运行受影响回归。正常迭代继续，不等待维护者逐阶段批准；没有可安全推进的工作才交接阻塞及下一步。

## 5. 进度记录

| 阶段 | 状态（2026-12-25） | 证据 |
|---|---|---|
| I0 | 本机等价检查三轮通过；format 修复 `b23a01d`；M2.1 提交 `e881e51` 的 CI run `51746832073` 已成功 | [I0 基线报告](performance/I0-baseline.md)；[原 CI format check 失败](https://github.com/zgy-team/st-go/actions/runs/51735652262) |
| M2.1 | 主机侧 L1/L2 通过（R01–R03）；L3/真机阻塞，阶段未通过 | [M2.1 验收记录](performance/M2.1.md)：app 75 项、client 21 项、protocol 12 项 |
| M2.2 | R04 核心链路主机侧 L1/L2 通过：协调器 8 项、阅读器/电脑页真实入口 Widget 各 1 项，全量 app 85 项；后续 v1.9.0+12 补「新内容累计提示」（电脑追加新楼计数、不强制跳底、点击定位最新），全量 app 128 项；v1.10.0+14 补网络状态监听（`connectivity_plus` → `NetworkStatusSource`：离线暂停空闲轮询并显示阅读器离线横幅、保留待定请求，恢复联网立即 `observe`、强制完整快照刷新并用原 `requestId` 对账，提交 `612a76b`，CI run `51781717014` 成功），全量 app 132 项、protocol 19 项，关键回归三轮每轮 15 项；逐楼 Widget 复用与普通正则 depth 缓存键归一化由 v1.22.0+27 补主机 L1/L2（未变化楼层不重建、追加场景主机微基准约 -95.6%；列表容器/SPL `itemBuilder` 仍全量，v1.25.0+30 补逐楼请求/key memo 复用减少列表重建时的重复哈希），L3/真机仍阻塞，阶段未通过 | [M2.2 验收记录](performance/M2.2.md)：版本 `1.2.0+3`，基点 `e881e51`；三轮关键回归每轮 19 项；新内容提示见第 8 节、网络监听见第 9 节 |
| M1.5 | 部分通过（L1/L2）：正文标签/显示正则/白名单清洗/窗口 LRU/超长折叠已落码，阶段基线 app 88 项、render 包 34 项、client 24 项通过，关键回归三轮；同源图片加载/查看/保存由后续 v1.5.0+6 补主机侧 L1/L2；v1.12.0+16 补全局 + 角色级正文标签（角色覆盖优先、恢复默认回落全局，键按服务器 + 账号 + 角色隔离，旧全局键不自动认领；提交 `707b87f`，CI run `51787477399` 成功），v1.12.1+17 修全局标签初始加载晚到覆盖刚保存/恢复默认偏好的竞态（回归测试先失败后通过；提交 `c39877a`，CI run `51788467640` 成功），v1.13.0+18 补快照 keyset 分页查询 API（`AppDb.loadSnapshotWindow`/`MessageWindow`/`StRepository.cachedChatWindow`，单次读事务按账号作用域查询、复用 `messages(snapshot_id, idx)` 复合主键索引，`limit+1` 取窗反转升序；新增 4 项回归覆盖 2000 楼 25 页不重不漏、多服务器/账号/角色/聊天隔离、差量更新删除后窗口与旧 `loadSnapshot` 一致、空快照/越界/非法 limit），全量 app 147 项、render 34 项、client 33 项、protocol 19 项通过，关键回归三轮每轮 4 项（当时阅读器 `ReaderPage` 仍全量读取缓存、窗口按需加载未接入）；提交 `498c92d`（基点 `a4bab4a`），CI run `51789936904` success，推送后全量 app 147 项与关键回归三轮复跑通过；v1.15.0+20 将快照分页接入 `ReaderPage`（低档 80/标准 160 楼尾窗首屏、向上进入占位才按需前插一页、旧页 `fetchedAt/totalCount/相邻下标` 与 generation 校验拒绝迟到、在线权威快照全量替换并保留锚点、搜索/导出/长按楼层/旧楼深链按需补全缓存，`MessageWindow.totalCount` 在同一读事务 COUNT），新增 6 项真实入口 Widget 回归（首项 2000 楼尾窗不预取，其余 5 项 120 楼）+ 1 项主机 DB 微基准；全量 app 155 项三轮通过，关键窗口回归三轮 `+6`；主机 2000 楼 DB 读取 p50 全量 9.29–11.97ms vs 窗口 20/80/160 楼 1.15–1.54 / 1.46–1.82 / 1.81–2.20ms（仅 L1 主机、非真机）；提交 `323c2d5`（基点 `567bc14`），CI run `51799674510` success，推送后实际 SHA 复跑 app 155 项、关键窗口 10 项三轮、packages 19/33/34 通过；v1.16.0+21 将渲染请求/缓存 key 的 FNV-1a 从逐字符 BigInt 改为原生 64 位回绕实现，输出金样逐位一致，主机 10k 正文哈希约 0.74ms→0.012ms、RenderCache 命中约 0.74ms→0.017ms，render 包新增 3 项回归共 37 项、app 155 项通过（仅 L1 主机微基准，非真机），提交 `3e4b66a`（基点 `bd105d9`），CI run `51802808384` success；v1.17.0+22 修复离线期间在飞 observe 成功回执清除 `OFFLINE` 错误的竞态（`sync_coordinator_test.dart` 原间歇失败 `Expected: 'OFFLINE' Actual: <null>`；新增确定性回归在旧代码失败、新代码通过，联网后重新 observe+快照对账），app 新增 1 项共 156 项、`sync_coordinator_test.dart` 12 项三轮通过，提交 `5b0fe57`（基点 `3e4b66a`），CI run `51803297085` success，推送后实际 SHA 复跑全量 app 156、sync 12 项三轮、packages 19/33/37、analyze 0、format 0 changed；v1.18.0+23 预编译 HTML 清洗/显示管线静态 RegExp 并为无属性标签跳过空属性解析，10k 混合正文 renderDisplay 冷 miss 3.1648–3.2438ms→2.7535–2.7781ms（约 13–14%，L1 主机，非真机），输出/渲染 key 不变，新增 3 项源码约束与清洗回归、render 包 40 项、旧源码 2 项回归失败且新源码三轮通过，提交 `77d5266`（基点 `d30fa32`），CI run `51805457561` success，推送后实际 SHA 复跑 app 156、render 40、client 33、protocol 19、analyze 0、format 0 changed；v1.19.0+24 新增真实用户向上滚近窗口顶部（距顶部≤2 楼）时在占位 loader 进入视口前预取更早一页（以 `ScrollStartNotification/ScrollUpdateNotification` 的 `dragDetails != null` 判定真实滚动，保留一页大小、锚点恢复、`fetchedAt/totalCount/相邻下标/generation` 校验、在线权威全量替换与搜索/导出/楼层操作补全，不改变离线语义），旧仅 loader 触发逻辑回归失败、新代码通过，`reader_window_test.dart` 7 项三轮、全量 app 157 项三轮、analyze 0、format 0 changed；提交 `eb107c9`（基点 `f3373b8`），CI run `51807942864` success，推送后实际 SHA 复跑 reader_window 7 项三轮、全量 app 157、render 40、client 33、protocol 19、analyze 0、format 0 changed；v1.20.0+25 为显示正则新增以宏替换后最终 pattern 文本为键的 128 条有界 LRU 编译缓存（保留 flags 隔离、非法 pattern 缓存跳过、测试诊断计数），旧代码每次 apply 重建 RegExp；新增 3 项确定性回归三轮通过、render 包 43 项、全量 app 157 项三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed；主机 L1 短正文 4 万次调用 13.3→9.7µs/轮（约 -27%），2000 楼冷渲染中位 903.2→866.5ms（约 -4%，小幅），输出/key 语义不变；提交 `a6891fc`（基点 `b851785`），CI run `51810309163` success，推送后实际 SHA 复跑全量 app 157 项三轮、cache 回归三轮 `+3`、render 43、client 33、protocol 19、analyze 0、format 0 changed。；v1.21.0+26 静态化正文标签逐标签/动态 unwrap 正则（32 条标签集 LRU）与清洗危险容器/被动正文/围栏关闭路径，修复 `projectDocuments` 开围栏漏判 CRLF 导致显示正则注入的交互文档未隔离为占位；`render_test.dart` 真实入口回归旧开围栏正则失败、新代码三轮通过，`render_hotpath_hygiene_test.dart` 7 项源码约束/关闭语义/嵌套一致、render 包 49 项三轮、全量 app 157 项三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed；主机 L1 2000 楼冷渲染中位 866.5→778.6ms（约 -10%，window_misses 约 -8%，非真机）；提交 `63ca746`，CI run `51813014084` success，推送后实际 SHA 复跑 app 157 三轮、render 49 三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed；v1.22.0+27 新增 `ReaderPage._tileCache` 按真实楼层复用未变化 Widget（可视 ±2 裁剪，切账号/聊天/repository/正则 scope/内存压力清空）与 `_hasEffectiveDepthFilter` 深度缓存键归一化（普通正则/系统消息无效 depth 不参与 `_inputFingerprint`，显示输出与 `rendererVersion` 不变；`fnv64_test` 有意更新进程内 key 金样），真实 Widget 回归旧行为分别失败 `Expected: <0> Actual: <1>` / `Expected: <1> Actual: <4>`，render 包 50 项三轮、app 全量 158 项、live 5 项三轮、protocol 19、client 33 通过；主机 L1 10 次追加整窗微基准总耗时中位 34.1→1.5ms（约 -95.6%，22.7×，misses 132→22 hits 0→110），冷渲染/滑窗持平；列表容器/SPL `itemBuilder` 仍全量，isolate/QuickJS、真机性能与真实酒馆金样仍未完成，阶段未通过 | [M1.5 验收记录](performance/M1.5.md)：版本 `1.3.0+4`，基点 `9754cc5`；角色级标签见第 6 节（`v1.12.0+16`，host L1/L2）、全局标签加载竞态见第 7 节（`v1.12.1+17`）、快照分页查询 API 见第 8 节（`v1.13.0+18`，host L1）；[主机微基准](performance/raw/m1.5-host-2026-12-25.txt)（非真机）；清洗热路径见第 12 节（v1.18.0+23，host L1）、窗口顶部预取见第 13 节（v1.19.0+24，host L1/L2）、显示正则编译缓存见第 14 节（v1.20.0+25，host L1）、正文标签/清洗热路径正则与 CRLF 围栏见第 15 节（v1.21.0+26，host L1/L2）、逐楼 Widget 复用与 depth 归一化见第 16 节（v1.22.0+27，host L1/L2）；v1.23.0+28 显示正则对照真实 SillyTavern 1.19.0 公开源码生成 13 项 L1 源码契约金样并修复 unicode/边界/替换/`substituteRegex` 语义（旧实现 10 项失败、新实现 render 63 项三轮通过，真实运行酒馆 L3/真机待验，见第 17 节）；v1.24.0+29 修复真实 ST 1.19 `/api/settings/get` settings JSON 字符串解析并补隔离真实 ST L3 客户端显示正则与插件浏览器 native 回归（L1/L2/L3 主机隔离部分验证，Android 端到端/真机仍阻塞，见第 18 节）；v1.25.0+30 新增阅读器逐楼请求/key memo（`_requestCache` + `RenderCache.renderWithKey`），未变化楼层在滚动通知/列表重建时复用 `DisplayRequest` 与 `computeRequestKey`，新增 1 项真实 Widget 回归（禁用 memo 旧行为失败 `Expected: <12> Actual: <84>`，恢复后通过），render 包 64 项、app 160 项三轮通过，主机 L1 5 个长正文楼层×300 次重建 key 路径中位 19.498→4.561ms（约 -76.6%，非完整渲染/非真机，见第 19 节） |
| M0.5 / L3 | 部分验证（模拟器冒烟，非真机；体积子门禁通过，阶段未通过） | 2026-12-25 Pixel9_API36 模拟器：debug/release 构建安装启动成功；release x86_64 早期冒烟冷启动 1148/1073/1119ms、登录页 PSS 100,107KB；320dp+200% 登录页无溢出日志；独立 bench 2000 楼 fixture（md/mixed 各 3 轮冷启动，profile）build p50 4.8–5.5ms、raster p50 27.7–31.1ms（SwiftShader 软件光栅）、PSS 158.7–159.6MB；v1.14.0+19（`packaging { jniLibs { useLegacyPackaging = true } }`）同代码同版本 arm64 release split 受控由 28,474,812 bytes（27.16MiB，脚本判定未压缩且超门禁）降至 13,736,572 bytes，v1.14.0+19 终包 13,736,552 bytes（13.10MiB，-51.76%），≤25MiB 体积子门禁通过，`tooling/check_apk_size.py` 三轮 PASS；模拟器 v1.14.0+19 arm64（2019）/x86_64（4019）split 干净安装并各 3 次冷启动登录页正常（arm64 3467/3857/3391ms 转译、PSS 190,310KB；x86_64 2148/1250/1195ms、PSS 94,078KB，软件渲染冒烟非性能基线），logcat 无 FATAL/MissingPlugin/UnsatisfiedLink；生产阅读器 2000 楼（DB/图片管线）/输入/耗电、参考真机 A/B、正式签名、真实 ST+插件 L3 仍未验收；交付提交 `9626a42`，CI `51793394512` success，实际 SHA 复跑协议19/客户端33/渲染34/应用148通过；详见 [M0.5 记录](performance/M0.5.md) 第 9 节与 [raw](performance/raw/M0.5-apk-compress-2026-12-25.txt)；2026-12-26 v1.24.0+29 主机隔离真实 SillyTavern 1.19.0 + st-remote 0.1.22 已补 L3 客户端读路径与插件浏览器 native 回归（非 Android 端到端/真机，见 M1.5 第 18 节） |
| M3 | 部分通过（L1/L2）：柏宝绘手动 tag（能力门/确认/不自动重试）、同源聊天配图（白名单路径、会话同源加载、LRU 降采样、免刷新、全屏查看/保存/失败重试）、滚动离屏取消在途配图下载（取消令牌与流订阅取消、缓存可见引用计数、Widget 销毁即取消）、设备内存档位分级缓存（低档 32MiB/128 条图片与 80 楼窗口、标准 64MiB/256 条与 160 楼，探测失败回退标准）、长按楼层复制当前版本原始正文（纯本地、不依赖电脑状态/不触发写操作）、系统内存压力回调清理图片/渲染缓存、全屏图片按屏幕宽度降采样与 320dp/200% 字体楼层操作面板滚动修复、登录页最近服务器地址安全记忆（最多 5 条，仅存安全存储，不含账号/凭据）已落码，v1.11.0+15 后全量 app 140 项、render 34 项、client 33 项、protocol 19 项通过，关键回归三轮；2026-12-25 在 Android 模拟器（Pixel9_API36，非真机）补验 debug/release APK 构建、安装与登录页启动（320dp+200% 字体无溢出日志），v1.11.0+15 重建 release arm64 split 28,474,812 bytes（27.15 MiB）仍超 ≤25MB 门禁（模拟器初始无最近服务器，仅验证空态登录页启动）；真机低内存档表现、楼层管理进一步强化、真机视觉/单手与真实插件 L3 未完成；v1.14.0+19 原生库压缩后 arm64 release split 13.10MiB ≤25MiB 体积子门禁已通过（见 M0.5 第 9 节）；v1.26.0+31 补阅读器底部输入栏按楼层号跳转（窗口旧楼先补全缓存并定位高亮、非法/越界与并发缩短/替换处理、只读无写请求、草稿保留、320dp+200% 字体回归；主机 L1/L2，真机视觉/真实插件 L3 仍待验）；v1.27.0+32 修复编辑楼层弹窗生命周期（独立 `_EditFloorDialog` State 持有/释放 controller，去除发送后固定 250ms 延时；提交立即核对/入队，取消零写请求且保留原文/草稿，320dp+200% 字体回归通过；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.28.0+33 修复导出确认弹窗健壮性与确认内容一致性（不可变快照 + 内容缓存、复制忙态/失败内联提示、在途阻止遮罩/返回关闭并保留完成提示；旧实现 4 项新回归失败 `+2 -4`，新实现 export 6 项三轮、全量 app 170 项三轮通过；提交 `717e685`（完整 SHA `717e6854ba066853851d4f16ac3f120717389cf3`，基点 `09f7ed9`），CI run `51834765944` success，推送后实际 SHA 复跑 protocol 19/client 36/render 64/export 6/app 170 均三轮、analyze 0、format 116 files 0 changed，post raw `docs/performance/raw/v1.28-validation-post-2026-12-26.txt`；主机 L1/L2，真机与真实酒馆 L3 待验）；v1.29.0+34 修复电脑页切换聊天旧任务生命周期（换目标/离页后旧切换尝试不再弹旧提示、改新目标或清忙碌态，finally 安全收尾不访问已销毁 ref；旧代码新回归 `+0 -2` 捕获，新代码 remote 定向 2 项三轮、remote 组合 19、全量 app 172 三轮，protocol 19/client 36/render 64 各三轮，analyze 0、format 117 files 0 changed；提交 `c5f4d77`（完整 SHA `c5f4d773736ec3b537ff489bde1bd285b4b0bf53`，基点 `69355d1`），CI run `51837012944` success，推送后实际 SHA 复跑 protocol 19/client 36/render 64/全量 app 172 三轮、remote 组合 19、analyze 0、format 117 files 0 changed，post raw `docs/performance/raw/v1.29-validation-post-2026-12-26.txt`；主机 L1/L2，真机与真实酒馆 L3 待验），阶段仍未通过 | [M3 验收记录](performance/M3.md)：当前版本 `1.11.0+15`（登录页最近使用服务器安全记忆，提交 `5440ddf`；CI `51784755323` 成功，见 M3 记录第 9 节）；前轮 `1.10.0+14`（M2.2 网络状态监听，提交 `612a76b`，CI 成功）与 `1.9.1+13`（Android 独立基准入口支持 dart-define）与 `1.9.0+12`（新内容累计提示，基点 `f4f0cf0`；CI `51767854008` 成功）；前轮 `1.8.0+11`（楼层本地复制正文，基点 `656acde`）；前轮 `1.7.0+10`（设备内存档位分级缓存，基点 `fd4cd94`；CI `51766279996` 成功）、前轮 `1.6.0+9`（配图离屏下载取消，基点 `ff5b676`）、`1.5.2+8`（320dp 大字体面板溢出修复，基点 `c6352bc`）、`1.5.1+7`（内存压力清理，基点 `5f53304`）、`1.5.0+6`（配图，基点 `3953912`）、`1.4.0+5`（手动 tag，基点 `96b1c0e`）；搜索、只读 swipe、头像、导出与分享已有实现 |
| M4/M5 | 规划 | 未实现 |

本表由执行者持续更新，提交代码不等于阶段通过。不得删除旧报告中的失败或未测记录。
> M1.5 阅读器快照窗口接入（2026-12-25，v1.15.0+20）：`AppDb.loadSnapshotWindow` 同事务补 `totalCount`；`ReaderPage` 缓存首屏只读最新一页（低档 80/标准 160 楼），向上滚到占位才按需前插并保留可见真实楼层锚点，校验 `fetchedAt/totalCount/相邻下标/generation` 拒绝迟到旧页，在线快照仍全量替换并保留锚点，搜索/导出/长按楼层/旧楼深链按需补全缓存。新增 `reader_window_test.dart` 6 项真实入口 Widget 回归 + `reader_window_bench_test.dart` 主机 DB 微基准；全量 app 155 项三轮通过、关键窗口回归三轮 `+6`、analyze 0、format 0 changed；2000 楼 host DB p50 全量 9.29–11.97ms vs 尾窗 20/80/160 楼 1.15–1.54/1.46–1.82/1.81–2.20ms（仅 L1，非真机）；提交 `323c2d5`（基点 `567bc14`），CI run `51799674510` success，推送后该实际 SHA 复跑通过。**真机窗口性能/耗电、真实酒馆 L3、isolate/QuickJS 仍未验收，M0.5/M1.5 阶段门禁不变**（详见 `docs/performance/M1.5.md` 第 9 节）。

> M1.5 渲染 key FNV-1a 原生 64 位优化（2026-12-25，v1.16.0+21）：`fnv1a64` 由逐 UTF-16 字符 BigInt 无符号回绕改为 Dart VM 原生 64 位整数回绕，高位/低位分别转 8 位 hex；`fnv64_test.dart` 用旧 BigInt 实现作参考逐位校验标准向量/Unicode/长正文/金样并守住 10k 正文哈希与缓存命中 <0.25ms 阈值（旧实现约 0.7ms 失败，新实现约 0.012/0.017ms 通过），3 项三轮通过、render 包 37 项；主机 L1 三轮原始数据见 `docs/performance/raw/m1.5-render-key-2026-12-25.txt`（非真机，不改变 Android 门禁）；提交 `3e4b66a`（基点 `bd105d9`），CI run `51802808384` success；无 schema/协议/依赖变更，可 `git revert` 回滚。

> M2.2 离线/在飞 observe 竞态修复（2026-12-25，v1.17.0+22）：`SyncCoordinator._observeOnce` 在 `remoteObserve` 返回后及异常分支重查 `_online`，离线时忽略迟到的成功回执、保留 `OFFLINE` 错误且不应用新快照，恢复联网后立即重新 observe 并完整对账。`sync_coordinator_test.dart` 新增“离线后迟到的 observe 成功回执不清除离线错误，联网后重新对账”，用 `Completer` 挂在飞 observe 确定性复现；旧协调器代码该测试失败（`Expected: 'OFFLINE' Actual: <null>`），新代码通过。`sync_coordinator_test.dart` 12 项三轮、全量 app 156 项三轮、analyze 0、format 0 changed；提交 `5b0fe57`（基点 `3e4b66a`），CI run `51803297085` success，推送后实际 SHA 复跑全量 app 156 项、sync 12 项三轮、packages 19/33/37、analyze 0、format 0 changed；无 schema/协议/依赖变更，可 `git revert` 回滚。

> M1.5 渲染清洗热路径正则预编译（2026-12-25，v1.18.0+23）：`html_sanitizer.dart` 与 `display_pipeline.dart` 将逐标签/逐次路径内的静态 RegExp 提升为文件级 final（close/open/attr/文档识别/围栏投影/配图提示替换），`_sanitizeAttrs` 对空原始属性直接返回，跳过无属性标签的 StringBuffer 与属性正则。主机 L1 三轮（同 fixture、旧/新源码切换对比）：10k 混合正文 renderDisplay 冷 miss 3.1648–3.2438ms→2.7535–2.7781ms（约 13–14%），3000 无属性标签约 46.0/42.7/42.0ms→41.1/37.4/36.7ms，带属性标签降幅较小；输出与渲染 key `06fd738e628757c6` 不变。新增 `render_hotpath_hygiene_test.dart` 3 项（源码约束 + 无属性快路径清洗语义），旧源码 2 项失败、新源码三轮通过；全量 app 156 项三轮、render 40、client 33、protocol 19、analyze 0、format 0 changed；提交 `77d5266`（基点 `d30fa32`），CI run `51805457561` success，推送后实际 SHA 复跑 app 156、render 40、client 33、protocol 19、analyze 0、format 0 changed。**仅 L1 主机微基准，不改变 M0.5/M1.5 真机门禁；isolate/QuickJS、整列表重建与持久化渲染缓存仍未完成**（详见 `docs/performance/M1.5.md` 第 12 节）。
> M1.5 阅读器窗口顶部预取（2026-12-25，v1.19.0+24）：`ReaderPage` 在真实用户向上拖动/滚动接近窗口顶部（距顶部≤2 个真实楼层）时，在占位 loader 进入视口前提前读取更早一页并保留可见楼层锚点；真实滚动以 `ScrollStartNotification/ScrollUpdateNotification.dragDetails != null` 判定（`ScrollablePositionedList` 不派发 `UserScrollNotification`）。保留原有仅 loader 触发兜底、低档 80/标准 160 楼窗口、一页大小、迟到页 generation/`fetchedAt`/`totalCount`/相邻下标校验、在线权威全量替换、搜索/导出/长按楼层/旧楼深链补全与离线错误语义。新增 1 项真实入口 Widget 回归：旧仅 loader 触发逻辑确定性失败（`Expected: <1> Actual: <0>`），新逻辑三轮 `+7` 通过，全量 app 157 项三轮通过、analyze 0、format 0 changed。仅主机 L1/L2，不代替真机首屏/滚动性能、耗电与真实酒馆 L3，M0.5/M1.5 阶段门禁不变。提交 `eb107c9`（基点 `f3373b8`），CI run `51807942864` success，推送后实际 SHA 复跑 reader_window 7 项三轮、全量 app 157、render 40、client 33、protocol 19、analyze 0、format 0 changed。；详见 `docs/performance/M1.5.md` 第 13 节。

> M1.5 显示正则编译 LRU 缓存（2026-12-25，v1.20.0+25）：`applyDisplayRegexScript` 不再每次调用 `_parseRegexLiteral`/新建 RegExp，改为按宏替换后的最终 pattern 文本查找 128 条有界 LRU 编译缓存（命中刷新 LRU，宏角色/用户名与 flags 文本隔离，非法 pattern 也缓存 null 跳过，`debugDisplayRegexParseCount/debugDisplayRegexCacheSize/debugResetDisplayRegexCache` 仅测试诊断）；替换模板展开、非全局首匹配、markdownOnly、placement 与输出语义不变。新增 `display_regex_cache_test.dart` 3 项回归（静态复用、宏/flags 隔离、LRU 与非法跳过）三轮 `+3` 通过，render 包 43 项、全量 app 157 项三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed。主机 L1 短正文 4 脚本×10000 轮（4 万次）旧中位 130ms→新中位 97ms（-25.4%，每轮 13.3→9.7µs），2000 楼冷渲染 `bench_render.dart` 中位 903.2→866.5ms（约 -4%，JIT 噪声内小幅改善），完整原始数据见 `docs/performance/raw/m1.5-render-regex-cache-2026-12-25.txt`（非真机，不改变 Android 门禁与 M1.5 未通过状态）；提交 `a6891fc`（基点 `b851785`），CI run `51810309163` success，推送后实际 SHA 复跑 app 157 项三轮、cache 回归三轮 `+3`、render 43、client 33、protocol 19、analyze 0、format 112 files 0 changed；详见 `docs/performance/M1.5.md` 第 14 节。

> M1.5 正文标签/清洗热路径去逐次 RegExp 与 CRLF 交互围栏隔离（2026-12-26，v1.21.0+26）：`reader_tags.dart` 将标签空白/raw 关闭/清理/开闭标签正则提升为静态 final，并为 `unwrapReaderTags` 增加按大小写归一标签集的 32 条有界 LRU 编译缓存；`html_sanitizer.dart` 预编译危险容器与被动正文 RegExp、`_skipElement` 查表、`projectDocuments` 关闭围栏手工等价判定并把开围栏改为显式兼容 `\r`（`^( {0,3})(`{3,}|~{3,})([^\r\n]*)\r?$`）。修复前 CRLF 交互围栏经显示正则注入脚本时不会被隔离；临时切回旧开围栏正则时新 `renderDisplay` 回归确定性失败（缺少 `此楼含交互网页，手机未运行其脚本。` 占位），修复后 `st_render_assets` 三轮 `+49` 全部通过，含源码约束 7 项、unwrap LRU 与 CRLF 真实入口回归；全量 app 157 项三轮、client 33、protocol 19、analyze 0、format 112 files 0 changed。主机 L1 三轮 2000 楼冷渲染中位 866.5→778.6ms（约 -10.1%，p95 2.981→2.789ms，p99 3.648→3.215ms，totalChars 3410490 两侧一致），window_misses 中位 725.1→664.2ms（约 -8.4%）；仅主机纯 Dart 微基准，不替代真机性能/耗电与真实酒馆 L3，M0.5/M1.5 门禁不变。无 schema/协议/依赖变化，无需升级 st-remote，提交 `63ca746`（基点 `66564e1`），CI run `51813014084` success，推送后实际 SHA `63ca746ab1bc730f06225372ed1da222bec3a754` 复跑 format 112 files 0 changed、analyze 0、全量 app 157 三轮、render 49 三轮、client 33、protocol 19 通过；可 `git revert` 回滚；详见 `docs/performance/M1.5.md` 第 15 节。

> M2.2/M1.5 逐楼 Widget 复用与缓存 depth 归一化（2026-12-26，v1.22.0+27）：`ReaderPage` 新增 `_tileCache`/`_TileSignature`，快照编辑或尾部追加时未变化楼层复用同一 Widget 实例、不重新投影/清洗/重建，仅保留可视真实楼层 ±2，内存压力/切账号/聊天/repository/正则 scope 重载时清空；`onShiftSwipe` 按当前 index 取消息。`display_pipeline.dart` 新增 `_hasEffectiveDepthFilter`，仅非系统消息且存在覆盖当前 placement 的启用深度正则才把真实 depth 计入 `_inputFingerprint`，普通正则/系统消息归一化为 `-`；显示输出与 `rendererVersion='m1.5.0'` 不变，`fnv64_test.dart` 金样有意更新 request key `f93296dace89a40b` / render key `b2967afc87887d5c`（仅进程内缓存 key，无持久化/协议变更）。新增真实 Widget 回归与 render depth 语义回归；临时禁用复用失败 `Expected: <0> Actual: <1> 第一楼内容未变，不应重建`，临时恢复旧 depth key 失败 `Expected: <1> Actual: <4> 追加新楼不改变普通正则下旧楼输出，只有新楼需要渲染`，修复后三轮 render 50、app live 5、全量 app 158、protocol 19、client 33 通过，analyze 0 issue、format 112 files 0 changed。主机 L1 三轮 2000 楼冷渲染/滑窗持平（冷中位 740.7→744.5ms，window_misses 中位 631.4→636.2ms，totalChars 3410490 两侧一致）；10 次尾部追加整窗更新总耗时中位 34.1→1.5ms（约 -95.6%，22.7×，p95 5.900→0.208ms，misses 132→22、hits 0→110，含初始预热 12 miss）。仅主机 L1/L2，不替代真机滚动/PSS/耗电与真实酒馆 L3；列表仍整体 `setState`、SPL `itemBuilder` 仍全量调用，容器级 diff 渲染、isolate/QuickJS 与持久化渲染缓存未完成，M0.5/M1.5/M2.2 阶段门禁不变。原始数据见 `docs/performance/raw/m1.5-render-depth-tile-2026-12-26-{before,after}{1,2,3}.txt` 与 `docs/performance/M1.5.md` 第 16 节；提交 `48e6e10`（`perf(render): reuse unchanged reader tiles and normalize depth cache key`，基点 `aac39aa`，完整 SHA `48e6e102ea53404d99a6039907ee1c7134178206`） 已推送 `origin/main`，CI run [`51815895897`](https://github.com/zgy-team/st-go/actions/runs/51815895897) success，推送后在该实际 SHA 复跑 format 112 files 0 changed、protocol 19、client 33、render 三轮 50、live 三轮 5、app 三轮 158、analyze 0 issue，工作树干净。

> M1.5 显示正则真实 SillyTavern 1.19.0 源码契约对齐（2026-12-26，v1.23.0+28）：`display_regex.dart` 按 ST 1.19.0 公开 `engine.js`/`utils.js` 重写解析与替换语义（`regexFromString` 空/未知 flags 与 `/foo/`、`//` 边界、unicode `u`、`$12` 贪婪编号、`$<missing>`、`$$`/`$&` 字面、`substituteRegex` 1/2/其他、`sanitizeRegexMacro` 含 `/` 与控制字符、`{{match}}` 大小写不敏感、trim 与最终 `substituteParams`、depth=null 不过滤）；`display_regex_st119_golden_test.dart` 13 项 L1 源码契约金样旧实现 `+3 -10`、新实现全通过，render 包 63 项三轮、app 158 项三轮通过；主机 2000 楼冷渲染中位 732.7→735.0ms（噪声内，正确性修复非性能优化）；提交 `468ab1d`（`fix(render): align display regex semantics with SillyTavern 1.19`，基点 `eed1242`，完整 SHA `468ab1dead7b6a8d4746521bd11b239002c247dc`），CI run `51819216019` success；推送后实际 SHA 复跑 `st_protocol` 19、`st_client` 33、`st_render_assets` 63 项三轮、`display_regex_st119_golden_test.dart` 13 项三轮、全量 app 158 项三轮，`flutter analyze --no-pub`/`dart analyze` 0 issue，format 113 files 0 changed，`app/pubspec.lock` 未改写，工作树干净。

> M1.5/M2.1 真实 SillyTavern 1.19.0 settings 解析修复与隔离 L3 验证（2026-12-26，v1.24.0+29）：`packages/st_client/lib/src/client.dart` 的 `settingsGet()` 修复真实 ST 1.19 `/api/settings/get` 返回 `settings` JSON 字符串时旧实现只认 Map 导致 `DisplayRegexConfig` 静默读到空正则的问题；统一解码 `settings`/`data.settings` 的 Map 或 JSON 字符串，非对象/非法 JSON 显式抛 `BAD_RESPONSE(detail=settings)`。旧客户端上新增 `settings_test.dart` 三项确定性 `+3 -3` 失败；修复后 `settings_test.dart` 6 项三轮、`app/test/settings_display_regex_test.dart`（真实 `SillyTavernClient` + `DisplayRegexConfig` 显示阶段）通过，全量 protocol 19/client 36/render 63/app 159 三轮、analyze 0、format 114 files 0 changed。隔离真实 SillyTavern 1.19.0（06bde939f）+ st-remote 0.1.22（32c03c99b2a4e3dbbb8d033763e259e048cb9fcc）环境：插件浏览器 native 回归一次通过（`l3-real-st-native-render-2026-12-26-run1.json`），客户端真实读取隔离 settings/8 条聊天并应用合成显示正则三轮通过（`l3-real-st-stgoclient-settings-2026-12-26-run{1,2,3}.txt`，输出 `REAL_STYLE_OK`）；全部为合成 fixture/临时隔离数据根，未触碰生产数据。未验：Android 真机/模拟器冒烟与 APK 重建、ST-Go Android 端到端 L3、复杂卡片、isolate/QuickJS、真机性能/耗电与后台通知；M0.5/M1.5 阶段门禁仍未通过。无 schema/协议/DTO/依赖/锁文件变更，无需升级 st-remote；回滚 `git revert <提交>` 会恢复字符串设置被当空。提交 `400fd97`（`fix(client): parse SillyTavern 1.19 stringified settings`，基点 `64810fb`，完整 SHA `400fd97d938dac3f0443973adea8f6b3c0990128`），CI run `51822875563` success；推送后实际 SHA 复跑 protocol 19/client 36/render 63/app 159 三轮、analyze 0、format 114 files 0 changed、`app/pubspec.lock` 无差异，隔离真实 ST L3 settings probe 再次通过（输出 `REAL_STYLE_OK`/`CHAT_PROJECTED_HAS_STYLE=true`、stderr 0 字节），raw `docs/performance/raw/v1.24-validation-post-2026-12-26.txt`。

> M1.5 阅读器逐楼请求/key memo 复用（2026-12-26，v1.25.0+30）：`RenderCache.renderWithKey(request, key)` 复用调用方已算出的请求 key，`render(request)` 委托 `computeRequestKey`；`ReaderPage` 新增逐楼 `_requestCache`（消息对象身份、swipe、depth、标签值、正则对象身份为命中条件，切账号/聊天、窗口加载/前插/补全、快照重载、正则 scope 重载与内存压力清空），滚动通知、输入与搜索开关触发的列表重建不再对未变化长正文重复做 FNV。新增 `renderWithKey` 单元测试与真实 `ReaderPage` Widget 回归；临时禁用 memo 旧行为确定性失败 `Expected: <12> Actual: <84>`，恢复后 render 包 64 项三轮、app 160 项三轮、protocol 19、client 36 通过，analyze 0、format 115 files 0 changed；主机 L1 5 个长正文楼层×300 次列表重建 key 路径中位 19.498→4.561ms（约 -76.6%，totalChars 1128272 一致，仅 L1 微基准，不替代真实滚动/完整渲染/真机）。未跑：真机/模拟器 APK 重建与性能、真实酒馆 L3、isolate/QuickJS、列表容器级全量 itemBuilder、持久化渲染缓存；M0.5/M1.5/M2/M3 阶段门禁不变；无 schema/协议/DTO/依赖/锁文件变化，无需升级 st-remote，可 `git revert` 回滚。提交 `0f9146d`（`perf(reader): memoize per-floor display requests and cache keys`，基点 `764a656`，完整 SHA `0f9146dacb5762c5cc99dba785491ae72143fb59`），CI run `51825913361` success；推送后在该实际 SHA 复跑 protocol 19、client 36、render 64 三轮、app 160 三轮、analyze 0、format 115 files 0 changed，原始日志 `docs/performance/raw/v1.25-validation-post-2026-12-26.txt`；详见 `docs/performance/M1.5.md` 第 19 节。

> M3 阅读器按楼层号跳转（2026-12-26，v1.26.0+31）：`ReaderPage` 底部输入栏新增「跳转到楼层」按钮与独立 `_JumpToFloorDialog`（1-based 预填当前可视顶楼、数字过滤、回车/取消/提交、错误内联文案）；窗口化旧楼先走 `_ensureFullMessages` 补全完整缓存并保留锚点，重新按最新 `_messages` 校验目标，在线快照缩短时提示当前总楼数、加载期间快照替换使旧目标失效不误跳；只读定位并高亮目标、零服务器写请求、保留草稿与输入，取消/退场修复按钮禁用状态复位。`reader_window_test.dart` 新增 4 项真实入口 Widget 回归（窗口旧楼 #51 定位/草稿/无写请求；非法/越界与首尾边界；快照缩短越界提示；补齐缓存期间快照替换作废旧目标），`reader_accessibility_test.dart` 扩展 320dp+200% 字体弹窗与跳转后无溢出。旧 `reader_page.dart`（120f8ca）上回归 +7 -5 失败，修复后 window 11 项三轮、a11y 1 项三轮、全量 app 164 项三轮、render 64、client 36、protocol 19 三轮、analyze 0、format 115 files 0 changed；raw `docs/performance/raw/v1.26-floor-jump-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.26-validation-pre-2026-12-26.txt`。仅主机 L1/L2，未重建 APK、真机视觉/大字体/单手与真实酒馆+插件 L3 未验；M0.5/M1.5/M2/M3 阶段门禁不变，无 schema/协议/依赖/锁文件变更，无需升级 st-remote，可 `git revert` 回滚。提交 `775549162e7890f42db9d122507d45220ace4e1d`（`7755491`，基点 `120f8ca`），CI run `51829255304` success；推送后实际 SHA 复跑 protocol 19/client 36/render 64/app 164 三轮、window 11/a11y 1 三轮、analyze 0、format 115 files 0 changed，raw `docs/performance/raw/v1.26-validation-post-2026-12-26.txt`（M3 记录第 10 节）。

> M3 编辑楼层弹窗生命周期修复（2026-12-26，v1.27.0+32）：`ReaderPage._promptEdit` 不再在外部创建 `TextEditingController` 后固定 `await Future.delayed(250ms)` 再释放，改为 `showDialog` 返回 `_EditFloorDialog(initialText: msg.mes)`，由弹窗 State `initState/dispose` 持有与释放 controller，去除固定延时；提交后立即调用既有 `_runFloorAction`（保留当前楼层 `FloorRef` 复核、版本门、ready/权限门与幂等入队，不新增/放宽任何写语义），取消不产生远程核对/写请求且保留原文与草稿。新增 `app/test/reader_edit_dialog_test.dart` 2 项真实入口 Widget 回归（390×844 提交路径断言 `pump(120ms)` 时已入队/确认、pending 持久化动作 edit 与楼层 ref 正确且退场无异常；320dp+200% 字体取消路径零 observe/写请求、零异常、原文保留）；旧 `reader_page.dart`（738efce）上提交用例确定性失败 `Expected: <1> Actual: <0>`，修复后通过。提交前 `st_protocol` 19/`st_client` 36/`st_render_assets` 64/全量 app 166 均三轮通过、`reader_edit_dialog_test.dart` 2 项三轮、`flutter analyze --no-pub`/`dart analyze` 0 issue、format 116 files 0 changed、`app/pubspec.lock` 无 diff；原始日志 `docs/performance/raw/v1.27-validation-pre-2026-12-26.txt` 与 `v1.27-edit-dialog-fail-first-2026-12-26.txt`。仅主机 L1/L2，未重建 APK/模拟器、真机视觉/大字体/单手与真实酒馆 L3 未验；M0.5/M1.5/M2/M3 阶段门禁不变，无 schema/协议/DTO/依赖/锁文件变化，无需升级 st-remote，可 `git revert` 回滚。提交 `944527e74da0e87f02d8f20ded976cc383ace615`（`fix(reader): own edit dialog controller lifecycle without fixed delay`，基点 `738efcec78a27344fb51c13e313363915a2878e4`），已推送 `origin/main`，未强推；CI run `51832078317` success（headSha 一致）。推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/app 166 均三轮、`reader_edit_dialog_test.dart` 2 项三轮、analyze 0、format 116 files 0 changed、`app/pubspec.lock` 无 diff，raw `docs/performance/raw/v1.27-validation-post-2026-12-26.txt`；详见 `docs/performance/M3.md` 第 11 节。

> M3 导出确认弹窗健壮性与确认一致性（2026-12-26，v1.28.0+33）：`showExportDialog` 对传入消息列表创建不可变快照，`_ExportDialog` 按格式/时间戳选项缓存 `buildExport` 字符串，避免确认期间外部列表追加混入最终文件及每次重建/操作重复生成整段导出文本；`_copy` 加入忙态防重复提交、捕获剪贴板异常并内联显示「复制失败：…」可重试；`AlertDialog` 由 `PopScope(canPop: !_busy)` 包裹，复制/保存/分享在途时阻止遮罩/返回关闭，完成后仍关闭弹窗并展示提示，取消/空闲遮罩关闭不受影响。`export_dialog_test.dart` 新增 4 项真实 Widget 回归（复制失败重试、复制在途禁重复与阻止遮罩、分享在途阻止遮罩、弹窗快照隔离外部列表追加），旧 `export_sheet.dart` 上 `flutter test test/export_dialog_test.dart` 确定性失败 `+2 -4`，修复后 6 项三轮通过、全量 app 170 项三轮通过、protocol 19/client 36/render 64 各三轮、analyze 0、format 116 files 0 changed、`app/pubspec.lock` 无 diff。仅主机 L1/L2，未重建 APK/模拟器，真机视觉/键盘与真实酒馆 L3 未验，M0.5/M1.5/M2/M3 阶段门禁不变；无 schema/协议/DTO/依赖/锁文件变化，无需升级 st-remote，可 `git revert` 回滚。提交 `717e6854ba066853851d4f16ac3f120717389cf3`（`fix(reader): harden export dialog lifecycle and confirmation snapshot`，基点 `09f7ed9a2dbe062024daf9becda1bdde8d19e0e6`），已推送 `origin/main`，未强推；CI run `51834765944` success（headSha 一致）。推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/export 6/app 170 均三轮、analyze 0、format 116 files 0 changed、`app/pubspec.lock` 无 diff，raw `docs/performance/raw/v1.28-validation-pre-2026-12-26.txt`、`docs/performance/raw/v1.28-validation-post-2026-12-26.txt` 与 `docs/performance/raw/v1.28-export-dialog-fail-first-2026-12-26.txt`；详见 `docs/performance/M3.md` 第 12 节。

> M2.2/M3 电脑页切换聊天旧任务生命周期修复（2026-12-26，v1.29.0+34）：`RemotePage._runSwitch` 在等待切聊回执期间允许用户「更换目标」，旧实现循环/异常分支只校验当前 repository，会向目标选择页弹旧任务提示，done 分支还可能 `select(dest)` 改写用户新选择；页面销毁后 finally 仍调用 `_loadPending`/`ref.read` 并可能清掉新尝试的忙碌态。新增单调 `_switchAttempt`（目标/协调器绑定变化时递增并复位 busy）与 `_isCurrentSwitch(repo, coordinator, target, attempt)` 守卫（mounted、repository、协调器实例、观察目标、尝试序号），覆盖入队后、轮询、终态处理与两类异常；finally 仅在 mounted 且 repository 未换时安全收尾，仅当前尝试清忙碌态后 `_loadPending()`。不改变原 requestId 幂等入队、observe/recovery-status 对账、ready/权限/能力门与成功后的目标选择。`app/test/remote_switch_lifecycle_test.dart` 2 项真实 `RemotePage` Widget 回归（等待回执时更换目标、等待回执时销毁页面）；旧代码确定性 `+0 -2`（选择页出现旧任务提示 / `Bad state: Using "ref" ... unmounted is unsafe`），修复后定向 2 项三轮、remote 组合 19、全量 app 172 三轮，protocol 19/client 36/render 64 各三轮、各 analyze 0、format 117 files 0 changed、`app/pubspec.lock` 无 diff；raw `docs/performance/raw/v1.29-remote-switch-fail-first-2026-12-26.txt`、`docs/performance/raw/v1.29-validation-pre-2026-12-26.txt`。仅主机 L1/L2，未重建 APK/模拟器、真机与真实 SillyTavern 1.19 + st-remote 0.1.22 端到端 L3 未验，M0.5/M1.5/M2/M3 门禁不变；无 schema/协议/DTO/依赖/锁文件变化，无需升级 st-remote，可 `git revert` 回滚。已推送 `origin/main`，未强推；提交 `c5f4d77`（完整 SHA `c5f4d773736ec3b537ff489bde1bd285b4b0bf53`，基点 `69355d18cbab0d6b593390b233e672d15555fc6c`），CI run `51837012944` success（headSha 一致）；推送后在该实际 SHA 复跑 protocol 19/client 36/render 64/全量 app 172 均三轮、`remote_switch_lifecycle_test.dart` 2 项三轮、remote 组合 19、各包 analyze 0、format 117 files 0 changed、`app/pubspec.lock` 无 diff，post raw `docs/performance/raw/v1.29-validation-post-2026-12-26.txt`。本次 docs follow-up 提交后再次推送并等待 CI。

> M3 设置页诊断弹窗复制健壮性与在途保护（2026-12-26，v1.30.0+35）：设置页诊断复制失败不再抛未处理 `PlatformException`，改为弹窗内提示「复制失败：…」并保留正文可重试；`_DiagnosticsDialog` 为独立 StatefulWidget，复制在途禁用按钮并用 `PopScope(canPop: !_copying)` 阻止遮罩/返回关闭，成功后关闭并提示；`SettingsPage` 改为 ConsumerStatefulWidget，`_diagnosticsBusy` 同步防连点重复打开/重复查询。新增 `app/test/settings_diagnostics_dialog_test.dart` 3 项真实 Widget 回归（复制失败重试、复制在途防重复/防关闭、统计读取连续点击只开一个弹窗），旧 `settings_page.dart` 上确定性 `+1 -2`（`PlatformException(clipboard-unavailable)` 泄漏、在途按钮仍可点/遮罩可关），新代码 diagnostics 定向 3 项三轮、与 `settings_display_regex_test.dart` 组合 4、全量 app 175 三轮；protocol 19/client 36/render 64 各三轮、analyze 0、format 118 files 0 changed、`app/pubspec.lock` 无 diff。提交前全量验证第 3 轮曾捕获 `sync_coordinator_test.dart` 旧快照用例自身的时序竞态（累计 observeCalls 提前满足；生产丢弃逻辑未改），失败 raw 保留；测试改为显式等待读到 v3 的 observe 完成后再放行旧快照，sync 12 项三轮通过，失败/修复证据见 `docs/performance/raw/v1.30-validation-pre-failed-2026-12-26.txt`、`docs/performance/raw/v1.30-sync-flake-before-2026-12-26.txt`、`docs/performance/raw/v1.30-sync-fix-verify-2026-12-26.txt`。仅主机 L1/L2，未重建 APK/未跑 Android 模拟器/真机与真实 SillyTavern L3 未验，M0.5/M1.5/M2/M3 门禁不变；无 schema/协议/DTO/依赖/锁文件变化，无需升级 st-remote，可 `git revert` 回滚。提交 a9a824f1a42069a7d55922ee74769cf982119914（CI run 51839623555 success，headSha 一致）已推送 origin/main；推送后实际 SHA 复跑 protocol 19/client 36/render 64 各三轮、全量 app 175 三轮、format 118 files 0 changed、lock 无 diff（post raw `docs/performance/raw/v1.30-validation-post-2026-12-26.txt`），详见 M3 记录第 14 节。
