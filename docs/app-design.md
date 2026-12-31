# 独立客户端设计 v2.2（st-go）

> 状态：实施中；v2.0 产品定位与云优先架构已在 **S0（2026-12-28）** 通过 [ADR-0001](adr/0001-cloud-first-v2.md) 与 [Issue #10](https://github.com/zgy-team/st-go/issues/10) 对齐。v1.121.0+126 已落码 **S1 主机侧 Cloud Runner PoC**（`runner/`，隔离真实 ST 原生发送 L3 三轮通过），但 Flutter 独立聊天入口/登录与账号隔离/单同源 WebView 兼容/云部署/流式/停止/重生成/切聊天/免刷新与 Android 真机 G-A 3/3 未实现或未验收，S1 阶段未通过；S2–S4 未实现。以 §13 阶段进度与 §14 验收为准，执行顺序见 [迭代开发路线](ITERATION-ROADMAP.md)，主机 PoC 证据见 [S1 记录](performance/S1-v2.0.md)。
> 兼容基线：SillyTavern 1.19.0 + st-remote-poc 0.1.22（精确 send 回执路径兼容 0.1.23；架构 PoC 引用 0.1.24，不是当前发布依赖）。
> 迁移：2026-12-24 从 st-remote 仓库独立出来；电脑端协议由 st-remote-poc 插件继续提供。
> 目标：独立 Flutter App，Android 首发；**默认直连云酒馆完成聊天**，专业部署由 Cloud Runner + 持久任务协调器自动运行原版 ST 生成；无部署权限时规划单个同源 ST WebView 前台兼容；电脑仅在用户显式选择时作为可选增强，不创建副本聊天。

## 0. 一页结论

- **产品定位（S0 已定）**：ST-Go 是能够独立使用的 SillyTavern 原生手机客户端。用户不需要电脑或电脑接单即可连接云酒馆聊天；阅读层独立于任何生成端并优先保障保真、续读、书签和性能。
- **专业部署**：云酒馆旁运行受控的 Cloud Runner（常驻/按需原版 ST 前端运行时），配合独立于页面的持久任务协调器；自动执行原生 Generate、流式、停止、重生成，复用角色/世界书/预设/宏/扩展，不修改酒馆核心。
- **无部署权限**：保留单个、按需、同源的 ST WebView 前台兼容模式，复用原版生成；阅读与高频交互仍为 Flutter 原生。锁屏/杀进程可能中断生成，须如实提示；不是每楼 WebView，不是已发布功能。
- **电脑是可选增强**：用户主动选择「电脑生成」或对指定楼选择柏宝绘 Tag/生图时才要求电脑在线；同一 requestId 固定执行端，已受理/未知时绝不自动换端重发。
- **不重写酒馆**：不在 Dart 重新组装完整提示词/世界书/预设/宏；直接调用模型代理不等价原生生成。ST 仍是唯一聊天事实源，手机 SQLite 仅缓存、派生阅读状态、草稿和待定请求。
- **一致性分级**：MVP 明确托管写者串行及其外部写者限制；专业部署须通过权威写入闸门覆盖真实 save/编辑/删除/swipe/迟到媒体边界。不宣称数学上的 exactly-once 或全局强一致，沿用已确认终态/unknown 保护。
- **既有与规划分开**：当前可运行 App 仍是原生阅读器 + 既有 st-remote 电脑协同；v1.121.0+126 新增主机侧 `runner/` Cloud Runner S1 PoC（仅本机回环、单预置账号、仅 `send`，非手机入口/非正式云服务），v1.137.0+142 新增纯 Dart `CloudRunnerClient` 客户端基础库（无 UI/任务调度/Android 接入）。Flutter 任务/聊天 UI 对接、持久协调器、权威写入闸门、兼容 WebView 适配器及独立云端聊天 UI 尚未实现/发布，S1–S4 逐阶段门禁见 §13/ADR。
- **性能第一约束不变**：§8 发布硬预算继续有效；消息列表原生渲染、正文投影/解析逐步离 UI isolate，M0.5/M1.5/M2/M3 真机与真实酒馆欠账不清零。

## 1. 产品范围与实现取舍

| 能力 | ST-Go 路线 |
|---|---|
| 跨平台界面 | Flutter 共享 UI，Android Kotlin 宿主首发，iOS / 桌面预留 |
| 应用分层 | 纯 Dart 协议与客户端，独立渲染资源和平台适配 |
| 导航 | 对话 / 角色 / 电脑 / 我的四栏 |
| 连接 | 多服务器；可选 SSH 隧道（P2）；按实际需求评估 relay |
| 生成 | 默认云酒馆执行端（规划）；专业部署 Cloud Runner 自动原生生成；无部署权限用单个同源 ST WebView 前台兼容；电脑仅用户显式选择时可增强 |
| 独立聊天 | S1 起验证无电脑/无接单的原生发送、流式/停止/重生成、切换与免刷新；现有开发版仍只落码电脑协同路径 |
| 一致性 | 托管写者串行（MVP，显式外部限制）→专业部署权威写入闸门；固定 requestId/执行端，沿用终态单调与 unknown 阻断 |
| 配置 | 高频原生交互；世界书、预设和扩展管理等复杂设置用 Web 兜底 |
| 多媒体 | P2 系统 TTS，P3 语音输入、立绘、主题包等按需评估 |
| 更新 | zh/en 可扩展；正式签名、GitHub Release、SHA-256 校验 |
| 本机酒馆 | P3 可行性研究，v1 不做 |
| 工程验收 | 协议金样、契约测试、Widget 测试、隔离真机集成和性能数据 |

第三方依赖遵循其许可证；只通过明确 HTTP 契约连接酒馆，不复制其他项目源码。

## 2. 产品目标与原则

1. **酒馆是唯一事实源**：手机不攒本地聊天状态；所有突变都以插件收据 + 重新拉快照为准。
2. **幂等优先**：`requestId` 先落盘再发；超时只查 `recovery-status`，不自动重发；`unknown` 必须用户去电脑核对后手动重试。
3. **能力按协议门降级**：`serverVersion`、`tagProtocol`、`recoveryProtocol`、`canSwitch` 任何一项不匹配，只禁用对应入口并提示，不猜语义。
4. **完整但不臃肿**：高频做原生；低频复杂配置用内嵌酒馆 Web；不重写一个酒馆。
5. **失败可解释**：每个错误码都有中文文案和下一步动作；离线和电脑阻塞状态一眼可见。
6. **离线可读、在线可控**：最近聊天有本地快照；无网时可以翻看，不能发送。
7. **数据最小化**：不接统计 SDK；正文、cookie、密码、模型密钥不进日志和诊断导出；云端 Runner 凭据不复用到手机或其他账号。
8. **阅读独立于生成端**：阅读文档、正文投影、配图渲染、续读/书签不依赖云或电脑状态；执行端选择不创建新聊天、不复制历史。
9. **用户显式选择执行端**：默认云端；电脑不默认抢占、不因离线污染云端可用状态；已受理或结果未知的任务同一 requestId 固定执行端，绝不自动换端重发。

## 3. 功能地图（v1.0 目标）

| 用户面 | App 呈现 | 优先级 | 说明 |
|---|---|---|---|
| 云酒馆独立聊天（S1） | 原生聊天/阅读 + 统一 GenerationAdapter | P0（规划） | 默认无需电脑；专业部署由 Cloud Runner 自动原生生成，兼容模式单个同源 ST WebView 前台兜底；未发布 |
| 执行端选择与能力状态（S1–S3） | 原生顶部/电脑页状态 | P0（规划） | 「云端 · 可发送」与「电脑 · 在线/离线」独立；用户显式选择，任务固定 route；PC 离线不影响云端 |
| 持久任务与写入一致性（S2–S3） | 协调器/任务状态 + 部署门禁 | P0（规划） | 先持久化后派发、租约/fencing、取消与精确回执；MVP 限制托管写者，专业部署须权威写入闸门 |
| 多服务器、登录、会话续期 | 原生 | P0 | HTTPS 默认；自签证书按指纹信任；会话失效回登录 |
| 角色列表 / 详情 / 开场白 | 原生 | P0 | 搜索、收藏、最近使用、标签（本地） |
| 聊天列表 / 新建 / 重命名 / 删除 | 原生 | P0 | 删除需二次确认；草稿按聊天隔离 |
| 聊天阅读（Markdown、正则、Reader 标签、代码块） | 原生列表 + 内置渲染页 | P0 | 与现有手机面板观感一致；长聊天虚拟滚动 |
| 楼层管理（编辑/删除/重 roll/复制） | 原生 | P0 | 走插件 `edit/delete/roll`，楼层引用校验 |
| swipe 切换 | 原生只读切换 | P1 | 不改酒馆当前 swipe，写回能力留服务端 v0.2 |
| 带图楼层、图片查看/保存/重试 | 原生 | P0 | 只认同源合法路径；区分「电脑未写入」与「加载失败」 |
| 遥控发送 / 草稿 / 恢复 / 切换电脑聊天 | 原生 | P0 | 状态卡展示阻塞原因；前台服务保活 |
| 柏宝绘手动 tag | 原生 | P1 | 依赖 `tagProtocol`；永不自动重试 |
| 后台通知 / 点击深链 | 原生 | P1 | 回复到达、错误、阻塞；Android 14 前台服务类型 |
| 搜索聊天内消息 | 原生 | P1 | 本地快照搜索当前显示正文（含标签投影/显示正则/清洗）；查询内部空白按任意空白分词匹配，高亮并跳楼 |
| 导出 / 分享（TXT/MD/JSON、分享卡片） | 原生 | P1 | 导出前脱敏确认；分享卡片 P2 |
| 外观（主题、字号、行高、背景、图标） | 原生 | P1 | Material 3 动态色 + 主题包；深色模式必选 |
| 语音朗读 / 语音输入 | 原生 | P2/P3 | 系统 TTS 先上；ASR 后置 |
| 世界书 / 预设 / 正则 / 扩展管理 | 内嵌酒馆 Web | P2 | 复用登录 cookie；非原生重写 |
| 酒馆全站设置、API key、模型连接 | 内嵌酒馆 Web 或电脑 | P2 | App 只读展示关键状态，不承载密钥 |
| 应用内更新 / 诊断 / 连接日志 | 原生 | P1 | 更新需 SHA-256 校验；诊断导出脱敏 |
| st-host（电脑免开浏览器） | 电脑端组件 + App 状态展示 | P2 | 见 §11 |
| 本机酒馆（手机本地跑 ST） | 仅研究 | P3 | 不承诺时间；单独评估 |

## 4. 技术架构

```text
┌──────────────────────────── Flutter App ────────────────────────────┐
│  app/lib  (widgets/pages/shell/router/theme/l10n)                    │
│        │ Riverpod controllers；ReaderPage 只承载阅读/输入/楼层 UI     │
│  GenerationAdapter + 任务协调（独立于 ReaderPage；S1–S3 规划）        │
│        ├─ 默认：Cloud Runner（原版 ST 运行时，受控/按账号隔离）       │
│        ├─ 显式选择：既有电脑 st-remote 执行端（可选增强）             │
│        └─ 无部署权限兼容：单个同源 ST WebView 前台运行时（规划）      │
│  repositories ──► packages/st_client ──► packages/st_protocol        │
│        │                                                             │
│  local_store(SQLite) = 缓存/派生阅读/草稿/待定记录，不是聊天真源      │
│  platform channel st/* ◄──► Android Kotlin 宿主                     │
│   前台服务/通知/媒体/安全存储；渲染 worker isolate（后续演进）        │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ HTTPS 同源会话/版本化快照（按账号隔离）
┌──────────────────────────────▼──────────── 云酒馆 + SillyTavern ──────┐
│ 唯一聊天事实源、角色/世界书/预设/扩展与原生保存                         │
│ 专业部署：Cloud Runner + 持久 Coordinator + 写入闸门（S1–S4 规划）     │
│ 既有开发版：/api/plugins/st-remote-poc 电脑页面 worker 执行生成/柏宝绘  │
└──────────────────────────────────────────────────────────────────────┘
```

### 4.1 仓库布局

```
app/
  lib/
    main.dart
    app/                路由、外壳、主题、依赖装配
    l10n/               ARB：zh / en
    core/               通用组件、错误、格式化
    state/              Riverpod providers
    features/
      hosts/            服务器档案、登录、连通性
      characters/       角色列表/详情
      chats/            聊天列表
      reader/           阅读区、楼层操作、搜索
      remote/           遥控状态机、草稿、待定请求
      media/            图片、语音、导出分享
      web/              内嵌酒馆 Web 兜底
      diagnostics/      诊断与日志
      settings/         外观、阅读、安全、关于/更新
  android/              宿主工程（Kotlin 插件、签名、Manifest）
  ios/                  预留
packages/
  st_protocol/          纯 Dart：DTO、digest、contentVersion、错误码、状态机、引用校验
  st_client/            纯 Dart：认证、Cookie/CSRF、REST、插件 API、轮询与恢复
  st_render_assets/     渲染资源（JS 引擎脚本、清洗规则、HTML 白名单、金样）
tooling/                版本戳、构建、发布清单脚本
docs/
```

依赖规则：`app/features → app/core`，feature 之间不直接 import，跨页走路由；`st_client → st_protocol`；平台能力只经 `st/*` 通道；纯 Dart 包不依赖 Flutter。

### 4.2 技术选型

| 层 | 选型 | 理由 |
|---|---|---|
| UI | Flutter（stable）、Material 3、go_router | 共享界面和平台适配；以本项目真机验收为准 |
| 状态 | flutter_riverpod，手写 Notifier | 减少代码生成依赖 |
| 网络 | dio + 自管 Cookie 存储 + CSRF 拦截器 | Cookie 加密落盘、可控重试 |
| 本地 | sqlite3（WAL）、flutter_secure_storage | 快照/草稿/待定请求/偏好/凭据分离；缓存与偏好按服务器身份 + 已认证账号隔离（schema v5，v1.73.0+78） |
| 渲染/运行时 | 后台 isolate（QuickJS 正则 + 原生 Markdown/HTML 组件）；webview_flutter 仅用于规划中单个同源 ST 兼容运行时/低频配置兜底，禁止逐楼常驻 WebView | 性能优先、对齐显示语义；兼容运行时不替代原生阅读 |
| 图片 | 复用网络栈的自定义缓存加载 | 必须带会话 cookie |
| 后台 | Android 原生前台服务 + 本地通知；MethodChannel/EventChannel | 秒级轮询不交给 WorkManager |
| 平台 | minSdk 26、target/compile 35；ABI：arm64-v8a 为主，x86_64 仅调试 | 现代设备；模拟器可跑 |
| 其他 | crypto、connectivity_plus、url_launcher、share_plus、image_picker、file_picker、local_auth、flutter_local_notifications、dynamic_color | 按需，版本锁进 lockfile |
| 构建 | Flutter 构建 + Gradle；versionName 语义化，versionCode 用统一生成策略保证单调递增 | 多设备并行构建需防止撞号 |

DI 用 Riverpod provider；不引入服务定位器。l10n 用 `flutter gen-l10n`。

框架结论：选 Flutter。同一套性能纪律（后台 isolate、原生渲染、虚拟化、缓存）下它能达到 §8 预算，同时保留 iOS/桌面扩展路径；不选「全部 WebView」路线（内存与帧率不可控），也不选纯 Kotlin（失去跨平台，而性能收益不足以抵消维护成本）。退路闸门是 M0.5：中端机基准不达标，渲染与 UI 层切 Kotlin/Compose，`st_protocol`/`st_client` 契约不变。

### 4.3 生成执行端与云优先 v2.0（S0 决策；S1 仅主机 PoC 已落码，S1–S4 尚未通过）

详见 [ADR-0001](adr/0001-cloud-first-v2.md)。手机 UI 通过独立于 ReaderPage 的 `GenerationAdapter` 提交/追踪任务；所有执行端共享同一聊天事实源与自动快照/配图同步，但**不共享跨账号凭据**。

- **默认云酒馆**：目标是无电脑独立使用。专业部署由 Cloud Runner 运行受控原版 ST 前端完成原生 Generate、流式、停止、重生成和原生保存；模型密钥/完整敏感配置留在服务端。v1.121.0+126 的 `runner/` 是主机侧 S1 PoC：真实隔离 ST 1.19.0 浏览器自动原生发送/ST 自身保存、请求幂等/冲突与重启 claimed→unknown 不重发已通过三轮集成；但仅本机回环/单预置账号/仅 `send`/单浏览器串行，不含登录、流式/停止/重生成、WebView 兼容、Flutter 入口或云部署，不能当作完整 Cloud Runner 产品。
- **无部署权限兼容**：单个、按需、同源 ST WebView 仅作为受控发送适配器；Flutter 阅读/楼层管理仍在原生层。不得把不受信任消息 HTML 注入原生 bridge，不转发凭据，不能承诺锁屏/后台可靠。
- **可选电脑协同**：保留 st-remote 0.1.22/0.1.23 精确回执路径与 0.1.24 架构实验结论；用户主动选择电脑文本、柏宝绘 Tag 或手动图时才需要电脑在线。已受理或 unknown 时同一 requestId 固定执行端，绝不自动改投。
- **任务/事实源分离**：先持久化 requestId/目标/动作/执行端/参数再派发；任务持续到明确终态，快照与迟到图独立刷新。JSON/错误不因执行端变化改变阅读投影。
- **写入边界**：原版 `saveChat` 全量提交会互相覆盖（E3 3/3），MVP 仅承诺同一 Coordinator 托管写者的串行与外部写者限制；专业发布须权威写入闸门覆盖实际写入口/迟到媒体/外部写者，未覆盖者明确标注，不宣传全局强一致。
- **现状声明**：仓库当前仍以原生阅读器与既有电脑遥控生成路径为 App 用户能力；v1.121.0+126 新增主机侧 Cloud Runner S1 PoC（L1 + 隔离真实 ST L3，非 Android/真机验收），v1.137.0+142 仅新增纯 Dart `CloudRunnerClient` 基础库与跨语言协议冒烟，没有独立聊天界面、任务协调器或 Android 接入。独立云端聊天 UI、持久协调、权威写入门禁、WebView 兼容需按 §13 S1–S4 逐项实现并验收，文档/ADR 不替代功能与真机验收。

## 5. 页面与导航

```
底部导航：对话 · 角色 · 电脑 · 我的
对话：角色/最近聊天 → 聊天阅读页（顶部：角色名/聊天名/电脑状态）
角色：角色列表 → 角色详情（头像、简介、开场白、聊天列表）
电脑：连接状态卡（online/workerPresence/workerBlocker）、当前目标、队列、st-host 状态、诊断入口
我的：服务器档案、外观、阅读偏好、安全、语言、关于/更新、诊断
```

- 阅读页：原生虚拟滚动列表（见 §8）；底部输入栏只依赖 `ready` 状态；「⋯」出楼层操作；「有新内容」徽标不强制跳到底部；底部输入栏提供「跳转到楼层」（v1.26.0+31）：1-based 预填当前可视顶楼，非法/越界在弹窗内提示，取消不改窗口与草稿；窗口化旧楼先补全完整缓存并保留锚点，加载期间在线快照替换使旧目标失效、缩短时提示当前总楼数；跳转只读不产生服务器写请求。编辑楼层弹窗（v1.27.0+32）由独立 `_EditFloorDialog` State 持有并在 `dispose` 释放 `TextEditingController`，不依赖固定 250ms 延后释放；点击「发送编辑」立即进入既有核对/入队流程，取消不触发确认或写请求，保留原文与草稿并保持 320dp/200% 字体可用。导出确认弹窗（v1.28.0+33）在打开时对消息列表取不可变快照并按所选格式/时间戳缓存导出内容，确认期间后台列表变化不混入导出；复制具有忙态、防重复提交与失败内联提示，复制/保存/分享在途时阻止遮罩与返回关闭并在完成后给出结果提示。关闭「包含时间戳」（v1.44.0+49）时正文与 JSON 不写发送/导出时间，保存与分享文件名也不带时间戳后缀。设置页诊断弹窗（v1.30.0+35）在统计读取/打开过程同步防重入；复制在途禁用按钮并阻止遮罩/返回关闭，剪贴板写入失败保留弹窗与可选正文并内联提示可重试，成功后关闭并提示。配图保存（v1.87.0+92）：`saveChatImageBytes` 改名落盘后再次复核会话，失效时撤销本次新文件并抛 `ChatImageSaveCancelled`，保留之前已保存的图片，查看器不提示成功或失败；见 M2.1 第 22 节、M3 第 63 节。
- 电脑页：展示 `observe` 原始状态的中文映射；`BUSY`、`GENERATING`、`ATTACHMENT`、`MODEL_OFFLINE`、`EDITING`、`DRAFT`、`INPUT_MISSING` 分别给下一步建议；可一键让电脑切到当前聊天。切换聊天请求在途时，若用户主动更换目标或离开电脑页，旧尝试的入队返回/轮询/终态/异常收尾不得再弹提示、改写新目标选择或清除新尝试忙碌态，也不得访问已销毁页面状态（v1.29.0+34，主机 L1/L2）。 v1.83.0+88 起待确认请求列表以加载序号防止晚到旧读取覆盖当前结果，核对成功与重新绑定都会使旧请求失效（主机 L1/L2）。
- 内嵌 Web：既有实现仅作为低频配置兜底，不替代原生阅读主权。v2.0 兼容模式规划为**单个、按需、同源、受控**的 ST 运行时发送适配器，登录/会话按账号隔离，Cookie 不跨源转发、不注入不受信任聊天 HTML；锁屏/进程终止限制须明示，且尚未实现/验收。阅读页顶部规划区分「云端 · 可发送」与「电脑 · 在线/离线」，电脑离线不影响云端状态，执行端选择不创建新聊天。
- 深链：通知点击 → 对应服务器/角色/聊天的指定楼层；`st://` 仅用于内部直达。

## 6. 状态机与同步引擎

### 6.1 电脑就绪映射

| observe 结果 | 文案 | 发送按钮 |
|---|---|---|
| `online=false`，`workerPresence=absent/expired` | 电脑页面没接单 | 禁用 |
| `workerPresence=other-chat` | 电脑在另一条聊天 | 禁用 |
| `workerPresence=delayed` | 电脑页面后台响应较慢 | 禁用，提示等待 |
| `workerBlocker=GENERATING` | 电脑正在生成 | 禁用 |
| `ATTACHMENT/DRAFT/EDITING/INPUT_MISSING/MODEL_OFFLINE` | 对应原因 | 禁用 |
| `ready=true` | 电脑已就绪 | 可发送 |

### 6.2 发送流程

1. 生成 `requestId`（32 位小写 hex），连同账号作用域、目标、动作参数/ref/destination、文本、`epoch`、`createdAt` 先写 `pending_request`，状态为待提交；同账号同目标存在未解决请求时阻塞新提交。
2. 调 `enqueue`；409/429 等明确拒绝记录原因并释放阻塞，不创建第二条请求；超时、断连、非预期响应记为结果未确认，不自动新建 ID。
3. 由账号/目标作用域的 `SyncCoordinator`（§6.5）运行两条独立通道：任务通道按 §8.5 自适应轮询 `observe` 至明确终态或 `unknown`，不因快照变化而停止；快照通道观察 `chatVersion` 变化或强制刷新时异步 `chats/get`，用增量 diff 更新受影响楼层并保留阅读状态。
4. 网络中断或进程被杀：重启后只按原 `requestId` 对账：`send` 用 `observe.jobs`，非 send 用 `recovery-status`；`epoch` 变了（酒馆/插件重启）、列表截断或查不到 → 标 `unknown`，提示去电脑核对，**不自动重发**。
5. 用户点「重新发送」才生成新 `requestId`；`tag` 永不自动重试。

### 6.3 楼层引用校验

删除/编辑/重 roll/tag 前用当前快照重算 `floorRef`，与界面选择时保存的 ref 比对；不一致直接拒绝并刷新，不按楼层号盲操作。`roll` 只允许最后一楼；`delete` 不允许用户楼。查看非服务器当前 swipe 的只读候选时，仅允许本地复制，编辑/删除/重 roll/tag 入口禁用并提示切回当前版本；即使弹层打开或自动同步期间状态变化，执行前仍以最新快照重新判定只读视图并拒绝写请求（v1.85.0+90）。

### 6.4 断网与生命周期

- 监听网络状态（`connectivity_plus` 经 `NetworkStatusSource` 适配注入 `SyncCoordinator`）：离线时暂停空闲轮询、不空转，阅读器显示离线横幅并保留草稿与待定请求；恢复联网立即 `observe`、用原 `requestId` 对账，并强制完整快照刷新（即使服务端 `chatVersion` 未变）；平台网络探测失败按在线处理，由请求退避兜底。
- 应用全局前后台由 `WidgetsBindingObserver` 通知 `SyncCoordinator.setAppActive`：回前台立即补轮询；后台仅保留待核对任务。v1.10.0+14 已接入网络状态监听 Provider（见 [M2.2 验收记录第 9 节](performance/M2.2.md)）；真实设备网络切换与 Doze 仍待真机验收。
- 进入遥控模式把目标写入 `active_session`，前台服务通知显示「遥控中：角色 / 聊天」；退出或 5 分钟无活动自动停服。
- 阅读器/电脑页通过路由观察器挂接同步：被其他路由盖住时电脑页停止空闲轮询，返回时立即补一轮；离开阅读器取消该目标的空闲与快照轮询，但有未解决任务时任务通道持续到终态/unknown。
- 多服务器档案相互隔离：切换服务器时停止旧轮询，不清草稿。

### 6.5 统一同步协调器（M2.2 已落码，主机侧 L1/L2）

- `app/lib/core/sync_coordinator.dart` 的 `SyncCoordinator` 由 `syncCoordinatorProvider` 按当前仓库（服务器 + 已认证账号）创建，切账号/仓库重建时自动 `dispose` 旧实例。它取代页面各自持有的定时器，统一管理 `observe` 循环、取消/代际校验、single-flight、退避与保活。
- 会话按 `RemoteTarget` 隔离，挂接来源：`readerAttached`（阅读器）、`statusAttached`（电脑页）、待核对 `pending`（账号 + 目标作用域）。前台有任一挂接即轮询；后台仅 `queued/unconfirmed/非终态 sent` 任务轮询。多个页面挂同一目标不会产生重复请求。
- 任务通道：`observe` 成功后按原 `requestId` 对账（`send` 查 `observe.jobs`，非 send 查 `recovery-status`）；状态变化/终态广播 `SyncPendingEvent`。快照版本变化不结束任务轮询；`done/rejected/failed/expired/unknown` 等不再阻塞后释放保活并清理空闲会话。
- 快照通道：`chatVersion` 变化、首次挂接或用户强制刷新才触发；独立 single-flight。请求发出时记录 `seenVersion`/`snapshotGeneration`；返回、落盘前后若账号/页面/版本已变化，结果丢弃并重取，旧版本不能覆盖新快照、缓存或 UI。成功落盘后发送 `SyncSnapshotEvent`，附带按楼层下标计算的 added/updated/removed diff。v1.86.0+91 起 `AppDb.saveSnapshot` 接受同步版本门并在事务开始与写入后提交前校验，账号/页面/代际或 `chatVersion` 在落盘窗口变化时回滚整个事务并返回 `false`，`SyncCoordinator` 不推送旧内容并继续重取最新版本，避免旧快照污染 SQLite 缓存（主机 L1/L2）。
- 轮询节奏：前台空闲 5s；待核对 `queued/unconfirmed` 或任务 `queued/claimed` 1s；等回复 `replied` 2s；后台待核对 2s；网络失败按 `retryBackoff` 退避并在成功后清零；回前台/手动刷新立即触发。一个会话同一时刻只有一个定时器与一个 observe。
- 可靠性与生命周期：每次回调校验会话 generation/identity；前台/手动刷新与在飞请求合并（`refreshQueued`）；回前台时若后台 observe 仍在飞，完成后立即补一轮而非等空闲定时器；`dispose` 取消所有定时器、完成等待者并释放前台服务。`RemoteKeepAlive` 仅在存在待核对任务时持有，通知跳转携带 avatar/chat/floor。v1.82.0+87 起记录最近成功原生状态与 revision，通道 start/update/stop 被系统拒绝时回滚期望并允许同文案重试，并发出现较新期望时继续对齐；同一待核对目标每次同步都交 `acquire` 按文案/目标去重，角色名加载后可刷新通知文案（主机 L1/L2）。 v1.83.0+88 电脑页待确认请求列表的旧读取晚到不得覆盖已核对终态或重新绑定后的新列表（主机 L1/L2）。 v1.84.0+89 起 `refreshNow` 等待者绑定各自目标 observe 轮次，在飞期间后加入的等待者只能由下一轮回执完成，上一轮旧回执不会提前结束手动刷新（主机 L1/L2）。
- 已知边界（不虚报为完成）：`ReaderPage` 使用 diff 结果清理 swipe/焦点；v1.22.0+27 起用 `_tileCache` 按真实楼层复用未变化 Widget，编辑/追加快照不重建旧楼，且普通正则 depth 归一化避免整窗渲染缓存失效（主机 L1/L2 回归通过）；v1.23.0+28 起显示正则解析/替换/`substituteRegex` 语义对照真实 SillyTavern 1.19.0 公开源码契约对齐（13 项 L1 源码金样）；v1.24.0+29 起 `SillyTavernClient.settingsGet()` 兼容真实 ST 1.19 `/api/settings/get` 的 `settings` JSON 字符串（并支持 `data.settings` 包装、畸形响应显式 `BAD_RESPONSE`），已在隔离真实 SillyTavern 1.19.0 + st-remote 0.1.22 环境验证客户端读设置并驱动显示正则生效及插件浏览器 native 回归（主机隔离，非 Android 端到端/真机）；v1.25.0+30 起阅读器按楼层 memo 复用未变化楼层的 `DisplayRequest` 与 `computeRequestKey` 结果（消息对象身份、swipe、depth、标签值、正则对象任一变化才重算，切账号/聊天/窗口重载/内存压力清空），避免滚动通知、输入与搜索开关触发的列表重建重复对整段正文做 FNV（仅主机 L1/L2）；仍未在 Android 应用端到端与真机 L3 验收。但列表仍整体 `setState` 替换 `_messages`、ScrollablePositionedList 的 `itemBuilder` 仍全量调用，未做容器级 diff/isolate 渲染；「新内容」提示已由 v1.9.0+12 补齐并由用户决定是否跳转（不强制跳底，搜索与草稿保留）。v1.27.0+32 起编辑楼层弹窗由独立 `_EditFloorDialog` State 持有/释放 controller，去除发送后固定 250ms 延时并回归取消不写请求/保留原文与草稿（主机 L1/L2，真机与真实酒馆 L3 待验）。真机锁屏/省电/滚动性能与真实酒馆 L3 未验收。
- v1.76.0+81 搜索显示正文（主机 L1/L2）：`searchMessages` 的 `displayText` 模式只按显示文本判空、匹配、摘要与高亮，原始消息 `mes` 不参与筛选，显示正则/投影/清洗新增原文没有的词可以命中，think/脚本/占位/隐藏正则结果不进搜索；阅读器按当前消息列表、标签、正则对象身份与 swipe 视图缓存每楼显示文本，查询词改变只重新过滤和截摘要，快照/规则/标签/swipe/切账号/内存压力/关闭或重开搜索时失效；显示投影仍在 UI isolate，未引入 QuickJS 沙箱或正则超时，列表容器级 diff 与真机性能门禁仍未通过。
- v1.77.0+82 搜索查询空白分词（主机 L1/L2）：`searchMessages` 按查询空白拆词，词间要求至少一个空白且只含空白，允许显示正文中连续换行/制表符/多空格；命中区间与高亮长度取实际正文，标点等非空白间隔不匹配并继续寻找后续合法命中。raw 与 `displayText` 同步生效；旧码 unit fail-first `+10 -3`、真实 `ReaderPage` 搜索入口 `+0 -1`，新码 unit `+13`×3、widget `+1`×3、相关 49、app 303×3、各包 analyze 0、format 145 files 0 changed、lock 无 diff；代码提交 `0e0a795`、CI `51969351446` success。仅主机 L1/L2；未跑真机/模拟器、真实酒馆 L3、性能/省电，阶段门禁仍未通过。

- v1.78.0+83 超长正文折叠预览按字素簇截断（主机 L1/L2）：`ReaderPage` 长 Markdown 折叠预览从 `full.substring(0, 200)` 改为 `full.characters.take(200)` 后追加省略号，按用户可见字素簇取完整前 200 个，避免代理对 emoji 或 ZWJ 家庭序列被切碎为 �/孤立连接符；折叠阈值、展开/收起、安全 Markdown、显示正则/标签、搜索摘要与渲染缓存语义不变。新增两项真实 Widget+SQLite FFI 回归，旧码 fail-first `+7 -2`，新码三轮 `+9`、相关 61、app 305×3；提交前及推送后实际 SHA `61f6d7e1037d9a0b8f0f6d067d225f7dc6d0c843` 均 `VALIDATION OK`，CI `51972380884` success。仅主机 L1/L2；未跑真机/模拟器、真实酒馆 L3、性能/省电，阶段门禁仍未通过。
- v1.79.0+84 混合大小写 bbi_image 隐藏修复（主机 L1/L2）：`hideImageTagPrompt` 快速路径改按忽略大小写的 `_bbiTagPattern` 判断，配对标签继续替换为配图槽位、未闭合标签清理保持；`rendererVersion` 从 `m1.6.0` 升至 `m1.6.1` 使旧进程内/持久化派生渲染 key 失效。新增纯函数 + 真实 `ReaderPage` Widget 回归，旧码 fail-first、新码 app 306×3 / render 121×3 通过；提交 `baa26e0`，CI `51982814727` success。仅主机 L1/L2；未跑真机/模拟器、真实酒馆 L3、性能/省电，阶段门禁仍未通过。

- v1.124.0+129 Issue #9 R2 混排 Markdown 与 HTML 保真（主机 L1/L2）：`display_pipeline.dart` 先用同一 Markdown 词法识别代码字面，代码围栏/行内代码内的 HTML 示例不作为纯 HTML 入口，也不会被 HTML 清洗改写；同一楼存在真实 HTML 块与 Markdown 标题、引用、列表、强调、链接、分隔线或表格时选择 Markdown 模式并清洗危险标签/事件属性，纯 HTML 卡片仍走 HTML 模式。清洗前以不与原文冲突的占位符保护代码字面，仅恢复 Markdown 行首引用前缀，其余文字继续走 `sanitizeHtml`；`rendererVersion` 升 `m1.9.0` 使旧进程内/持久化缓存 key 失效。原始 `mes`、服务器聊天、DTO/协议与 schema 不变；主机回归通过，真机与真实酒馆 L3 未验收，详见 [M3 第 83 节](performance/M3.md)。

## 7. 本地数据

| 表 | 关键字段 | 说明 |
|---|---|---|
| `server_profile` | id, name, baseUrl, handle, lastUsedAt | 不含密码 |
| `server_session` | serverId, cookies(加密), csrf, updatedAt | 会话凭据 |
| `character_cache` | serverId, avatar, name, summaryJson, updatedAt | 列表缓存 |
| `chat_cache` | serverId, avatar, chat, fileName, lastPreview, updatedAt | 聊天列表缓存 |
| `snapshot` | serverId, avatar, chat, chatVersion, rowCount, fetchedAt | 快照元信息（消息行在 `message` 表） |
| `message` | serverId, avatar, chat, idx, sendDate, swipeId, json, contentVersion | 按 idx 建索引分页读，不把整包塞一列 |
| `render_cache` | base_url, account, chat_key, request_key, kind(md/html), output, missing_body, cache_key, created_at, hit_at | 按规范化服务器 + 已认证账号 + 聊天隔离的派生显示结果；最近 20 个聊天、每聊 300 条、账号 8MiB UTF-8 上限，按 LRU 清理（schema v5，v1.73.0+78） |
| `draft` | base_url, account, avatar, chat, text, updated_at | 按服务器 + 账号 + 聊天隔离，退出不清 |
| `pending_request` | request_id, base_url, account, avatar, chat, action, text, epoch, state, job_json, error, ref_json, destination_json, server_version, created_at, updated_at | 幂等与恢复；状态含待提交、已发送、结果未确认、明确拒绝、等待核对/unknown 与终态 |
| `kv` / `reader_pref` | key/account/json/fetched_at；正文标签（全局与角色键内嵌服务器身份） | 角色/聊天列表缓存与主题/字号/阅读偏好按账号隔离（v4 起）；v1.12.0+16 起正文标签键含规范化服务器，角色覆盖键再含 avatar；v1.74.0+79 起阅读样式键为 `readerStyleKvKey(baseUrl)`（`setting|reader_style|` + 规范化服务器 JSON 数组，与正文标签键同模式），旧 `setting|reader_style` 无服务器身份键保留但不自动认领；v1.75.0+80 起主题模式键为 `themeModeKvKey(baseUrl)`（`setting|theme_mode|` + 规范化服务器 JSON 数组），读取/写入按规范化服务器 + 已认证账号隔离，启动仅预读首个已保存会话；旧全局 `setting|theme_mode` 无服务器/账号身份键保留但不自动认领；KV 均为可恢复缓存，非法 JSON 按未命中处理且不改写健康账号行（v1.45.0+50） |
| `local_pref` | key, value | 预留的本地界面偏好表；截至 v1.75.0+80 无代码读写，当前主题/字号/行高落在 `kv` 并按规范化服务器 + 已认证账号隔离（主题旧全局键不自动认领） |
| `diagnostic_ring` | ts, kind, status, serverId, brief | 环形日志，无正文无 cookie |

草稿与待定请求不进服务端；快照仅本地。v4 迁移把旧库无归属行保留在空账号隔离区，不自动认领给新账号，也不删除历史草稿或待定请求。缓存策略：每个服务器保留最近 20 条聊天完整快照，图片 LRU 上限可配，清档案一起清。

性能向的数据规则：快照解析后按消息行写入 `message`，界面每页取约 100 行、内存窗口 200 行；`snapshot` 与 `message` 同一事务写；`chatVersion` 未变不重写消息；渲染结果由 `render_cache` 复用。

## 8. 性能设计与渲染内核（性能是第一约束）

### 8.1 性能预算（发布硬门）

参考机 A：中端 Android（8GB RAM、90Hz）；B：低端 Android（4GB RAM、60Hz）。数字为 profile/release 构建、真机实测。

| 指标 | 目标（A） | 底线（B） | 测法 |
|---|---|---|---|
| 冷启动到首帧可交互 | ≤1.8s | ≤3.0s | adb + integration_test 时间戳 |
| 打开缓存聊天首屏（2000 楼） | ≤200ms | ≤500ms | 帧时间埋点 |
| 列表滑动掉帧率 | <1%（p99 帧 ≤12ms） | p99 ≤24ms | DevTools timeline / frame timings |
| 2000 楼聊天常驻 PSS | ≤220MB | ≤300MB | `adb shell dumpsys meminfo` |
| 图片内存缓存 | ≤64MB，屏外即取消 | 同左 | 自定义缓存计数 |
| 10k 消息 DB 分页读 | ≤50ms | ≤150ms | microbenchmark |
| 显示正则 + 投影（单楼 p95） | ≤5ms | ≤15ms | worker isolate 计时 |
| 10 分钟前台等待回复耗电 | ≤3% | ≤5% | Battery Historian |
| 后台待回复 CPU | <1% | <2% | systrace / top |
| arm64 APK（split） | ≤25MB | — | `flutter build apk --split-per-abi` |

「不达标不进入下一里程碑」：M0.5 先测基准，之后每个里程碑附一张实测表。

### 8.2 渲染路线：原生列表，WebView 不碰消息列表

- 阅读列表用 Flutter 原生滚动（SliverList/CustomScrollView），消息**不逐条放进 WebView**；WebView 只服务 §5 的内嵌酒馆 Web 兜底，离开即销毁。
- 渲染 worker（独立 isolate，常驻）：`mes` → 隐藏 `bbi_image` 占位 → Reader 标签投影 → 显示正则（placement 1/2/3）→ Markdown → sanitize → 得到「显示文档」。JS 引擎用 QuickJS（或等价可嵌入引擎）跑酒馆的正则/清洗语义，钉版本、带金样。
- 显示文档两种类型：
  - `md`：普通 Markdown → 原生 Markdown 组件（gpt_markdown / re_highlight）。绝大多数消息走这条。
  - `html`：显示正则或模板产出 HTML（上色、卡片等）→ 原生 HTML 组件（flutter_widget_from_html_core 一类）；只放白名单标签/样式，脚本一律不执行。
- 只有 html 组件在基准中明显撑不住时，才允许对「单条复杂卡片」用隔离子 WebView；v1 验收目标是消息列表零 WebView。
- 正则脚本来自 `/api/settings/get` 的 `extension_settings`；只做显示阶段变换，不做生成阶段。真实 SillyTavern 1.19.0 的 `/api/settings/get` 把 `settings` 作为 JSON 字符串返回；由 `st_client` 的 `settingsGet()` 统一解码并校验为对象后再交给 `DisplayRegexConfig.fromSettings`，不兼容的畸形响应显式报错，不静默当作空配置。
- 失败降级：格式化失败只套过滤，再失败显示中性提示，绝不未清洗渲染原始 HTML。
- 图片 URL 仅接受同源 `/user/(images|files)/` 下合法扩展名，带 cookie 加载。
- 正文 Markdown 统一走 `SafeMarkdown` 封装（v1.71.0+76）：`GptMarkdown` 的图片构建固定为 `[图片已屏蔽]` 占位、HTML `img` 覆盖为占位 `WidgetSpan`、`svg` 隐藏，禁止自动请求任何 Markdown 外链图片、HTML 图片或 `data:` 图片；角色卡开场白 `firstMes` 先经 HTML 白名单清洗再渲染；聊天内 `bbi_image` 仍只通过 `ChatImageCache` 同源会话路径加载。

### 8.3 缓存与分批

- `renderKey = hash(mes, name, extra.type, swipeId, regexSettingsVersion, readerTagsVersion, rendererVersion)`；同 key 只算一次。阅读器内存 LRU 随设备档位（低档 80 / 标准 160 条窗口预算）；v1.73.0+78 起最近 20 个聊天的派生显示结果落 SQLite `render_cache`（按规范化服务器 + 已认证账号 + 聊天 + request key 隔离，每聊最多 300 条、每账号 8MiB UTF-8；冷启动在首次展示前恢复，正文/标签/正则/渲染器版本变化按 key 自然未命中）。
- 只处理可视窗口 + 前向 20 条；滚动预取在 worker 队列里做，主线程只取结果。
- 大消息保护：正文 >12k 字符默认折叠「展开全文」，预览按完整字素簇取前 200 个再追加省略号（v1.78.0+83 起，避免切碎代理对 emoji/ZWJ 家庭序列）；代码块高亮限长；LaTeX 按可视懒渲染并缓存；图片按显示宽度 `cacheWidth` 降采样。
- 滚动：不 reload 全表；窗口分页锚定；固定 key；输入框状态单独 provider，打字只重建输入区，不重建列表；仅图片区域考虑 RepaintBoundary，避免整列表加层。
- 内存压力：`didHaveMemoryPressure` 时先清渲染缓存与图片缓存；低内存设备走更小窗口（100 条）与更小图片缓存。

### 8.4 主线程纪律

- 网络、JSON 解析、快照入库、正则/渲染、hash、图片解码、APK 校验都不在主线程；大对象用 isolate + TransferableTypedData / Isolate.exit 传递。
- 主线程单帧工作预算：构建 + 布局 + 绘制 ≤8ms（90Hz 留余量）；单次同步 I/O = 0；不在构建期算 hash/正则。

### 8.5 网络与轮询（省电）

- 自适应轮询：有任务 queued/claimed/未确认 → 1s；等回复 → 2s；空闲前台 → 5s；后台仅在存在待核对任务（queued/unconfirmed/非终态 sent）时由前台服务 2s 轮询；任务终态或进入 unknown 立即释放保活，空闲与 5 分钟无活动停服沿用前台服务策略。
- 每个目标只保留一个链式定时器；observe/snapshot 各自 single-flight；网络错误用 `retryBackoff` 退避；离开阅读器取消空闲与快照轮询，有未解决任务时保留任务通道到明确终态/unknown（任务连续性优先于离页取消）。
- 请求带代际/版本校验，过期响应不入库、不进 UI；只轮询当前激活服务器与目标，切换服务器/账号停止旧循环并清理会话。

### 8.6 M1.5 当前实现状态（2026-12-26，部分完成）

- 已落码：`packages/st_render_assets` 的正文标签投影（默认 `content`，全局与角色级自定义）、显示正则（`POST /api/settings/get`，Dart `RegExp`，placement/depth/capture/trim/substitute）、白名单 HTML 清洗与整页/交互文档隔离、`RenderCache` 有界 LRU、`rendererVersion='m1.6.1'`；`ReaderPage` 接入安全 `SafeMarkdown`（封装 `GptMarkdown`，禁用自动图片外联）/`HtmlWidget(buildAsync:false)`，按可视 ±2 楼保留缓存，超长 Markdown 折叠；`st_client.settingsGet()` 与 `repository.loadDisplayRegexConfig()` 按账号缓存脱敏规则。
- 与目标路线的差距：正则/投影/清洗仍在 UI isolate，尚未使用 QuickJS 或等价受限沙箱、无正则可取消/超时限制；同源图片加载、`cacheWidth` 降采样、64MiB 图片 LRU、全屏查看/保存与失败重试已由 v1.5.0+6 补主机侧 L1/L2（见 M3 验收记录）；`didHaveMemoryPressure` 清图片/渲染缓存与全屏查看按屏幕物理宽度（上限 2048px）降采样已由 v1.5.1+7 补主机侧 L1/L2；读者楼层操作面板改为限高可滚动媒体面板（最高 80% 屏高），修复 320dp 宽度 + 200% 字体下底部溢出 271px，已由 v1.5.2+8 补 320dp/大字体 Widget 回归；滚动离屏取消在途配图下载已由 v1.6.0+9 补主机侧 L1/L2（客户端取消令牌与流订阅取消、缓存可见引用计数、Widget 销毁即取消；见 M3 验收记录），设备内存档位分级缓存（低档 32MiB/128 条图片与 80 楼窗口，标准 64MiB/256 条与 160 楼窗口；Android 宿主只读上报 isLowRamDevice/memoryClass，探测失败回退标准档）已由 v1.7.0+10 补主机侧 L1/L2，本机 Android SDK 36.1.0 已补装 NDK 28.2.13676358，2026-12-25 在 Pixel9_API36 模拟器补验 debug/release 构建、登录页启动与 2000 楼 fixture 独立 bench（md/mixed 各 3 轮，profile；build p50 4.8–5.5ms，raster 受 SwiftShader 软件光栅限制 p50 27.7–31.1ms，PSS 158.7–159.6MB），但 arm64 release split 27.13–27.15MiB 超 25MiB 门禁、真机档位切换/生产阅读器 2000 楼性能与省电未验；长按楼层本地「复制正文」已由 v1.8.0+11 补齐当前 swipe 原文复制与剪贴板失败提示（主机侧 L1/L2，见 M3 验收记录），v1.80.0+85 起在菜单确认复制时重读当前快照并按 floorRef/index/sendDate/swipeId 复核：自动同步改写正文或删除楼层后旧引用失效仅提示、不写剪贴板，追加无关新楼层不影响未变化楼层复制；电脑追加新楼时的累计「有新内容」提示（未强制跳底、点击定位最新）已由 v1.9.0+12 补主机侧 L2（见 M2.2 验收记录第 8 节）；网络状态监听（`connectivity_plus` → `NetworkStatusSource`）与阅读器离线横幅、恢复联网自动完整对账已由 v1.10.0+14 补主机侧 L1/L2（见 M2.2 验收记录第 9 节）；角色级正文标签与偏好服务器隔离已由 v1.12.0+16 补主机侧 L2（角色覆盖优先、恢复默认回落全局；旧全局键不自动认领，见 M1.5 验收记录第 6 节）；真机网络切换/Doze、图片内存与更大字体真机视觉未验；`AppDb` 快照写入自 v1.2.0+3 已按 payload 差量 upsert/删除缺失楼，`AppDb.loadSnapshotWindow` keyset 分页查询 API 已由 v1.13.0+18 落码并完成 L1 验证（复用 `messages(snapshot_id, idx)` 复合主键索引，按服务器 + 账号 + 角色 + 聊天文件隔离）；v1.15.0+20 已把快照窗口接入 `ReaderPage`（缓存首屏只读最新一页、向上到占位才按需前插并拒绝迟到旧页、在线权威全量替换保留阅读锚点、搜索/导出/长按楼层/旧楼深链按需补全缓存），写入仍全量读取旧/新楼层并在调用 isolate 做全量 `jsonEncode` 比较；v1.73.0+78 起 `render_cache` 已按规范化服务器 + 已认证账号 + 聊天 + request key 落 SQLite（schema v5，最近 20 个聊天、每聊 300 条、每账号 8MiB UTF-8，冷启动在首次展示前恢复）；正则/投影/清洗仍在 UI isolate，尚未使用 QuickJS 或等价受限沙箱与超时/取消控制，真机性能/省电与 L3 仍未验。
- v1.21.0+26 增量（主机 L1/L2）：正文标签投影/清洗热路径将静态 RegExp 预编译、unwrap 动态模式按标签集做 32 条有界 LRU，危险容器/被动正文/围栏关闭不再逐次构造 RegExp；修复 CRLF 下 `projectDocuments` 开围栏漏判导致经显示正则注入的交互文档未替换为占位（真实 `renderDisplay` 回归旧代码失败、新代码三轮通过）；主机 2000 楼冷渲染中位约 866.5→778.6ms（约 -10%，非真机），提交 `63ca746`，CI run `51813014084` success，推送后实际 SHA 复跑通过；真机性能/省电、真实酒馆金样与 isolate 仍未验收。
- v1.22.0+27 增量（主机 L1/L2）：`ReaderPage` 新增按真实楼层下标的 `_tileCache`/`_TileSignature`，快照编辑或追加时未变化楼层复用同一 Widget 实例、不重新投影/清洗/重建，仅保留可视真实楼层 ±2，内存压力/切换账号-聊天-repository/正则 scope 重载时清空；`display_pipeline.dart` 新增 `_hasEffectiveDepthFilter`，普通正则与系统消息的无效 depth 在 `_inputFingerprint` 归一化为 `-`，仅覆盖当前 placement 的启用深度正则影响缓存 key，显示输出与 `rendererVersion` 不变；`fnv64_test.dart` 更新有意变更的进程内 key 金样。真实 Widget 回归验证只改一楼仅该楼重建、追加新楼仅新楼重建（旧行为分别失败 `Expected: <0> Actual: <1>`、`Expected: <1> Actual: <4>`），render 包 50 项、app 全量 158 项三轮、live 5 项三轮通过；主机 L1 10 次尾部追加整窗更新中位 34.1→1.5ms（约 -95.6%，22.7×），冷/滑窗持平；列表容器/SPL `itemBuilder` 仍全量、isolate/持久化渲染缓存/真机性能与真实金样仍未验收。提交 `48e6e10`（`perf(render): reuse unchanged reader tiles and normalize depth cache key`，基点 `aac39aa`，完整 SHA `48e6e102ea53404d99a6039907ee1c7134178206`），CI run `51815895897` success；推送后在实际 SHA 复跑 format/analyze 0 issue、protocol 19、client 33、render 三轮 50、live 三轮 5、全量 app 三轮 158 通过，工作树干净。
- v1.23.0+28 增量（主机 L1）：`display_regex.dart` 按真实 SillyTavern 1.19.0 公开 `engine.js`/`utils.js` 重写显示正则解析与替换语义：`regexFromString`（不 trim、空 flags 不检查白名单得 `/foo/`→`foo`、`//`→`//`、未知/重复 flags 回退整串字面、JS 不支持 flags 跳过）、Dart `unicode` 映射 `u`、`$12` 贪婪捕获编号不回溯、`$<name>` 缺失/空捕获为空、`$$`/`$&` 字面、`{{match}}` 大小写不敏感、`substituteRegex` 0/1/2 与其他值（2 按 ST `sanitizeRegexMacro` 转义含 `/` 与控制字符）、trim 后对整段结果做 `substituteParams`、`depth=null` 不按深度过滤。新增 13 项 L1 源码契约金样（Node 直接执行真实 ST 公开函数、合成输入、不连真实账号），旧 Dart 实现 `+3 -10` 确定性失败、新实现全通过；`render_test.dart` `$$` 期望改为 ST 真值。render 包 63 项三轮、app 158 项三轮通过，analyze/format 无问题；主机 2000 楼冷渲染中位 732.7→735.0ms（噪声内，正确性修复非性能优化）；真实运行中酒馆+st-remote+真机 L3、复杂卡片、isolate/QuickJS、列表容器级 diff 与持久化渲染缓存仍未验收。提交 `468ab1d`（`fix(render): align display regex semantics with SillyTavern 1.19`，基点 `eed1242`，完整 SHA `468ab1dead7b6a8d4746521bd11b239002c247dc`），CI run `51819216019` success；推送后实际 SHA 复跑 `st_protocol` 19、`st_client` 33、`st_render_assets` 63 项三轮、`display_regex_st119_golden_test.dart` 13 项三轮、全量 app 158 项三轮，`flutter analyze --no-pub`/`dart analyze` 0 issue，format 113 files 0 changed，`app/pubspec.lock` 未改写，工作树干净。
- v1.24.0+29 增量（主机 L1/L2/L3 客户端与插件回归，非真机）：`st_client.settingsGet()` 解析真实 ST 1.19 `/api/settings/get` 的 `settings` JSON 字符串（兼容 `Map` 与 `data.settings` 包装，畸形响应 `BAD_RESPONSE`），修复真实酒馆显示正则被静默当空；旧客户端 3 项回归失败、新客户端 6 项三轮通过，新增 app 客户端→显示正则集成回归；隔离真实 ST 1.19.0（06bde939f）+ st-remote 0.1.22 环境浏览器 native 回归 1 次通过与客户端 settings/聊天显示正则 3 轮通过（合成 fixture/临时数据根，未动生产数据），全量 app 159/client 36/render 63/protocol 19 三轮、analyze/format 通过；Android 应用端到端 L3 与真机未验。
- v1.25.0+30 增量（主机 L1/L2，非真机）：`RenderCache.renderWithKey(request, key)` 复用调用方已算出的请求 key，原 `render(request)` 委托 `computeRequestKey`；`ReaderPage` 新增逐楼 `_requestCache`，以消息对象身份、swipe、depth、标签值、正则对象身份判断命中，复用 `DisplayRequest` 与 FNV 请求 key，在切账号/聊天、窗口加载/前插/补全、快照重载、正则 scope 重载与内存压力时清空。滚动通知和搜索开关触发的列表重建不再对未变化长正文重复做 FNV。新增 `renderWithKey` 缓存测试与真实 Widget 回归；临时禁用 memo 复现旧行为失败 `Expected: <12> Actual: <84>`，恢复后 render 包 64 项三轮、app 160 项三轮、protocol 19、client 36 通过；主机 L1 5 个长正文楼层×300 次列表重建 key 路径中位 19.498→4.561ms（约 -76.6%，totalChars 1128272 一致，非完整渲染/非真机）；列表容器/SPL `itemBuilder` 仍全量、isolate/持久化渲染缓存/真机性能与真实酒馆 L3 仍未验收。
- v1.26.0+31 增量（M3，主机 L1/L2，非真机）：`ReaderPage` 底部输入栏新增「跳转到楼层」按钮与独立 `_JumpToFloorDialog`（1-based 预填当前可视顶楼、数字过滤、取消/回车/确认、弹窗内错误文案）；窗口化旧楼先 `_ensureFullMessages` 补全完整缓存并保留阅读锚点，再按最新 `_messages` 校验目标，在线快照缩短时提示当前总楼数、补齐缓存期间快照替换使旧目标失效不误跳；只读定位并高亮目标，不产生远程写请求并保留草稿。`reader_window_test.dart` 新增 4 项真实入口 Widget 回归（共 11 项）、`reader_accessibility_test.dart` 扩展 320dp+200% 字体弹窗与跳转后不溢出；旧 `reader_page.dart` 回归 +7 -5 失败、新实现通过；全量 app 164 项三轮、render 64、client 36、protocol 19、analyze 0、format 115 files 0 changed；仅主机 L1/L2，未重建 APK、真机视觉/键盘/单手与真实酒馆 L3 未验，M3/M0.5 门禁不变；提交 `7755491`，CI run `51829255304` success，post raw 见 M3 记录第 10 节。
- v1.27.0+32 增量（M3，主机 L1/L2，非真机）：`ReaderPage._promptEdit` 改为返回 `_EditFloorDialog(initialText: msg.mes)`，由弹窗 State `initState` 创建、`dispose` 释放 `TextEditingController`，删除固定 250ms 延时与外部 finally dispose；提交仍走既有 `_runFloorAction` 的楼层 ref 复核、ready/权限门与幂等入队，取消不产生 observe/写请求并保留原文与草稿。`app/test/reader_edit_dialog_test.dart` 新增 2 项真实入口 Widget 回归，旧代码（738efce）提交后 120ms 仍未入队（`Expected: <1> Actual: <0>`），新代码提交立即入队并正确落 pending（edit 正文/ref.index=1），取消零写/零异常且 320dp+200% 字体可用；全量 app 166 项三轮、protocol 19、client 36、render 64、format 116 files 0 changed、analyze 0 issue；仅主机 L1/L2，未重建 APK/真机，真实酒馆 L3 与 M0.5 门禁不变；提交 `944527e`（完整 SHA `944527e74da0e87f02d8f20ded976cc383ace615`，基点 `738efcec78a27344fb51c13e313363915a2878e4`），CI run `51832078317` success，推送后实际 SHA 复跑 protocol 19、client 36、render 64、app 166 均三轮，编辑弹窗回归 2 项三轮、analyze 0、format 116 files 0 changed，post raw 见 M3 记录第 11 节。
- v1.28.0+33 增量（M3，主机 L1/L2，非真机）：`showExportDialog` 对消息列表创建不可变快照；`_ExportDialog` 按格式/时间戳选项缓存 `buildExport` 字符串，勾选确认等重建不重复生成整段文本；`_copy` 增加忙态/防重复提交与剪贴板异常捕获（内联「复制失败：…」可重试）；`PopScope(canPop: !_busy)` 阻止复制/保存/分享在途时被遮罩或返回关闭，完成后仍关闭弹窗并显示结果提示。`export_dialog_test.dart` 新增 4 项真实 Widget 回归，旧 `export_sheet.dart` 确定性失败 `+2 -4`，修复后 6 项三轮、全量 app 170 项三轮、protocol 19/client 36/render 64 各三轮、analyze 0、format 116 files 0 changed；仅主机 L1/L2，未重建 APK/真机，真实酒馆 L3、复杂卡片、isolate 与真机性能/耗电仍待验，M0.5/M1.5/M2/M3 门禁不变。提交 `717e685`（完整 SHA `717e6854ba066853851d4f16ac3f120717389cf3`，基点 `09f7ed9a2dbe062024daf9becda1bdde8d19e0e6`），CI run `51834765944` success；推送后实际 SHA 复跑 protocol 19/client 36/render 64/export 6/app 170 均三轮、analyze 0、format 116 files 0 changed、`app/pubspec.lock` 无 diff，raw 见 M3 记录第 12 节。
- v1.29.0+34 增量（M2.2/M3，主机 L1/L2，非真机）：`RemotePage` 新增 `_switchAttempt` 单调尝试序号与 `_isCurrentSwitch(repo, coordinator, target, attempt)` 守卫（mounted、repository、协调器实例、观察目标、尝试序号），目标或协调器绑定变化时递增并复位 `_switchBusy`；`_runSwitch` 在入队返回、轮询、终态处理与两类异常分支均校验守卫，finally 仅在 mounted 且 repository 未换时执行，仅当前尝试清忙碌态后再 `_loadPending()`。`remote_switch_lifecycle_test.dart` 2 项真实入口回归旧代码 `+0 -2`，新代码定向 2 项三轮、remote 组合 19、全量 app 172 三轮，protocol 19/client 36/render 64 各三轮、analyze 0、format 117 files 0 changed；仅主机 L1/L2，未重建 APK/真机，真实酒馆端到端 L3 与 M0.5/M1.5/M2/M3 门禁不变。提交 `c5f4d77`（完整 SHA `c5f4d773736ec3b537ff489bde1bd285b4b0bf53`），CI run `51837012944` success，推送后实际 SHA 复跑 protocol 19/client 36/render 64/app 172 三轮、remote 组合 19、analyze 0、format 117 files 0 changed。
- v1.30.0+35 增量（M3，主机 L1/L2，非真机）：`SettingsPage` 改为 ConsumerStatefulWidget，`_diagnosticsBusy` 同步防连续点击重复打开与重复查询；新增私有 `_DiagnosticsDialog` State，复制 `_copying` 防重入、`Clipboard.setData` 失败捕获 `Object` 后保留弹窗与可选正文并内联提示「复制失败：…」可重试，成功 `pop(true)` 后由页面提示已复制；`PopScope(canPop: !_copying)` 与按钮禁用阻止在途关闭。`settings_diagnostics_dialog_test.dart` 3 项真实 Widget 回归，旧代码确定性 `+1 -2`，修复后 diagnostics 3 项三轮、组合 4 项、app 175 三项三轮，protocol 19/client 36/render 64 各三轮、analyze 0、format 118 files 0 changed；另修正 `sync_coordinator_test.dart` 旧快照用例累计 observeCalls 的时序竞态（测试-only，产品丢弃逻辑未改），保留失败 raw 并三轮通过。仅主机 L1/L2，未重建 APK/模拟器、真机视觉与真实酒馆 L3 未验，M0.5/M1.5/M2/M3 门禁不变。提交/CI 与推送后实际 SHA 复跑见 M3 记录第 14 节。
- v1.81.0+86 增量（M3 配图保存 / M2.1 会话失效保护，主机 L1/L2，非真机）：`saveChatImageBytes` 不再直接覆盖 `chat_images/<name>`；同名不同字节按 `stem (2).ext` 编号另存，字节相同复用已有文件，先写同目录临时文件并在落盘后再次复核 `isAllowed`，通过后才改写目标，取消/失败只清理本次临时文件。两项真实文件系统回归在旧代码 fail-first `+20 -2`（同名覆盖、取消误删旧图），补一项幂等保护回归后 `chat_image_cache_test.dart` 23×3、关联 57、app 311×3、protocol 19/client 37/render 121 各×3、analyze 0、format 145 files 0 changed；提交前与推送后实际 SHA `2c845a429b43876d493f723e0ea2aa3cfe6c81dc` 均 `VALIDATION OK`；仅主机 L1/L2，真机/模拟器与真实酒馆 L3 未验，门禁不变，详见 M3 第 57 节。
- v1.82.0+87 增量（M2.2 前台保活，主机 L1/L2，非真机）：`RemoteKeepAlive` 以 `_nativeLabel/_nativeKey`、`_revision` 与 single-flight `_drain` 串行对齐原生通知；start/update/stop 被系统拒绝时仅在期望未变时回滚并取消空闲计时，同文案可重试，并发较新请求（含 release 后重新 acquire 同文案、stop 失败时新 acquire）继续对齐不落入幽灵运行态。`SyncCoordinator._syncKeepAlive` 去掉同目标早退，待核对任务在角色资料加载后刷新文案及失败重试。新增 6 项保活与 1 项协调器回归；旧码 fail-first `+18 -3`、首版并发洞 `+6 -3`，最终定向 24×3、关联 62、app 317×3、protocol 19/client 37/render 121 各×3、analyze 0、format 145 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `7cb1a0a87f166bccc48a376128e8264c16a9ae0c` 均 `VALIDATION OK`（raw `v1.82-*`）。仅主机 L1/L2，未重建 APK、未跑 Android 真机/模拟器系统通知拒绝与重试、Doze/锁屏、真实酒馆 L3；阶段门禁不变，无协议/DTO/DB/依赖变更，可 `git revert 7cb1a0a`；详见 M2.2 第 31 节、M3 第 58 节。
- v1.84.0+89 增量（M2.2 自动同步/手动刷新，主机 L1/L2，非真机）：`SyncCoordinator.refreshNow` 的等待者改为记录目标 observe 轮次，`_Session.observeStarted/observeFinished` 与 `_completeWaiters` 只完成属于已结束轮次的等待者，在飞期间后加入的等待者保留到下一轮 observe；取消/销毁仍完成并清理剩余等待者。`sync_coordinator_test.dart` 新增真实协调器回归（旧 v1.83 代码 `+0 -1`），修复后定向 `+1 ×3`、相关回归 54 项、app 全量 320×3、protocol 19/client 37/render 121 各×3、analyze 0、format 146 files 0 changed、lock 无 diff；详见 M2.2 第 33 节与 M3 第 60 节。
- v1.85.0+90 增量（M3 楼层操作 / M2.2 只读浏览，主机 L1/L2，非真机）：`availableFloorActions` 增加可选 `viewedSwipe`，由 `isReadOnlySwipeView` 判定非服务器当前 swipe 时仅保留本地复制，编辑/删除/重 roll/tag 禁用并统一提示 `readOnlySwipeHint`；`ReaderPage` 在弹层返回、执行前与 observe 后按最新消息和 `_swipeView` 再次拦截，避免把写操作套到服务器当前 swipe。旧码真实 Widget fail-first `+0 -1`；新码单元 12×3、Widget 5×3、定向 `+1`×3、关联 177、app 324×3、protocol 19/client 37/render 121 各×3、四包 analyze 0、format 146 files 0 changed、lock 未变；提交前与推送后实际 SHA `6e4794b5232fbfe42d28ae738d1b8e78e8c30b56` 均 `VALIDATION OK`，CI `52006741861` success；未验真机/真实酒馆 L3/性能省电，门禁不变，可 `git revert 6e4794b`。
- v1.86.0+91 增量（M2.2 自动同步/断线恢复，主机 L1/L2，非真机）：`AppDb.saveSnapshot` 增加可选同步版本门 `stillCurrent`，在 SQLite 事务开始与写入后提交前校验，失败抛私有 `_SnapshotStale` 回滚整个事务并返回 `false`；`SyncCoordinator._runSnapshot` 传入 `_valid(s, gen) && s.snapshotGeneration == snapGen && s.readerAttached && s.seenVersion == requestedVersion`，落盘被撤销时 `continue` 重取，再校验 `seenVersion` 后才更新 `fetchedVersion/hasFetchedSnapshot` 并广播快照。新增真实协调器落盘窗口回归（旧码 fail-first `+0 -1`）与 `AppDb` 事务回滚/后续恢复单测；新码协调器+`AppDb` 23 项×3、app 326×3、protocol 19/client 37/render 121 各×3、analyze 0、format 146 files 0 changed、lock 未变；提交前与推送后实际 SHA `4cf8b5a4cedfb66a15706c77445028d97687abab` 均 `VALIDATION OK`，CI `52011828578` success；未验真机/模拟器/真实酒馆 L3/性能省电，门禁不变，可 `git revert 4cf8b5a`。
- v1.87.0+92 增量（M2.1 会话失效保护 / M3 配图保存，主机 L1/L2，非真机）：`saveChatImageBytes` 在 `await temp.rename(target.path)` 落盘后再次调用 `isAllowed`；返回 false 时尽力删除本次新写入的目标文件并抛 `ChatImageSaveCancelled`，不触碰之前已保存的图片，也不覆盖既有同名文件；查看器既有取消分支继续静默收尾，不显示成功/失败提示。真实文件系统旧码 fail-first `+23 -1`、真实 `showChatImageViewer` “保存图片”入口旧码 fail-first `+5 -1`；新码配图三文件 39 项×3、app 328×3、protocol 19/client 37/render 121 各×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `b87a2f8776729ca37b6bc2440df57bab892aca87` 均 `VALIDATION OK`，CI `52015954821` success；未重建 APK、未跑 Android 真机/模拟器与真实 SillyTavern 1.19 + st-remote 0.1.22 L3、性能省电，阶段门禁与 Issue #1 OPEN 不变，不改协议/DB schema/依赖/锁，可 `git revert b87a2f8`，详见 M2.1 第 22 节、M3 第 63 节。
- v1.88.0+93 增量（M2.1 会话失效保护 / M3 配图保存，主机 L1/L2，非真机）：`saveChatImageBytes` 改为显式 `Completer` FIFO 进程内串行，同一时刻只允许一个保存扫描编号、写临时文件并改名，成功/失败/取消都在 `finally` 把锁交给下一个等待者；拿到队列后复核 `checkAllowed()`，相同内容复用分支返回前再次复核，失效抛 `ChatImageSaveCancelled` 并保留已有原图。旧码真实文件系统 fail-first `+24 -2`（并发同名 `rename` `PathAccessException`、复用失效仍返回路径），新码 cache 单测 +26；首版 `_imageSaveTail` Future 方案保留失败记录 `+5 -1`，改显式队列后 viewer_session +6、配图三文件 41×3、app 330×3、protocol 19/client 37/render 121 各×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `15de6d81051a7069967dff7b01a1c3b65e296085` 均 `VALIDATION OK`，CI `52019821354` success；未重建 APK、未跑 Android 真机/模拟器与真实 SillyTavern 1.19 + st-remote 0.1.22 L3、性能省电，阶段门禁与 Issue #1 OPEN 不变，不改协议/DB schema/依赖/锁，可 `git revert 15de6d8`，详见 M2.1 第 23 节、M3 第 64 节。
- v1.89.0+94 增量（M1.5 内存/缓存 / M3 低内存阅读体验，主机 L1/L2，非真机）：`MemoryPressureNotifier.onMemoryPressure` 在清理配图 `ChatImageCache` 的同时清理 `avatarCacheProvider`，仍递增 `memoryPressureProvider` 让 `ReaderPage` 清空投影/渲染/瓦片/请求缓存与搜索 Memo。`AvatarCache` 增加 `_generation`：`load` 捕获代次，完成/失败仅在代次未变时更新 `_inflight`/`_done`；`clear()` 递增代次并清空两表，清空前在途旧请求既不回写也不移除清空后新请求的 in-flight。`avatarCacheProvider` 从 `core/avatar_cache.dart` 迁入 `state/providers.dart` 并由 `core/avatar.dart` 引用，避免 core 缓存反向依赖 Riverpod/provider 层；按会话作用域重建与 dispose 释放、加载中/失败不缓存、最多 128 张与可见 Widget 按需重取保持不变。旧 v1.88 代码真实缓存/Provider 与 `StGoApp` 系统内存压力回调回归 `+3 -4`（旧完成返回 `[1]` 而非新 `[2]`、旧结果写回 `_done`、头像重取次数停在 1）；新码 `avatar_cache_test` 4 项、`memory_pressure_test` 3 项、定向四文件 15×3、app 全量 333×3、protocol 19×3、client 37×3、render 121×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `2d764b072693e253bbd5d76af825d3560d35f795` 均 `VALIDATION OK`，CI `52022860230` success；未重建 APK、未测真机/模拟器/真实酒馆 L3/低内存 PSS，门禁与 Issue #1 OPEN 不变，不改协议/DB schema v5/依赖/锁，可 `git revert 2d764b0`；详见 M1.5 第 35 节、M3 第 65 节。
- v1.90.0+95 增量（M1.5 渲染缓存/性能，主机 L1/L2，非真机）：`depthAffectsRequestKey` 只在非系统楼层 `depth != null` 且正则确实消费深度（`minDepth > 0` 或有效 `maxDepth >= 0`）时让 depth 进入请求 key；`minDepth` 为 `0`/`-1` 对非系统楼层（depth 0..n-1）永不拦截。`_hasEffectiveDepthFilter` 修正旧 `minDepth >= -1` 误判，`_inputFingerprint` 复用该判定，系统消息与普通正则下追加楼层不再改变旧楼请求/渲染 key；`ReaderPage._requestEntryFor` 在消息/显示文本/正则/标签未变且 depth 不参与 key 时直接复用缓存 request/key、仅更新 depth，不再逐楼重算 FNV；真正按 minDepth 过滤的旧楼仍随新深度重渲染。旧码纯函数 key fail-first `+0 -1`、真实 ReaderPage 追加新楼 Widget `+0 -1`（`Expected: <2> Actual: <4>`，旧楼因 depth 顺移逐楼重算请求 key）；新码只新增两楼，misses 与请求 key 计算各只增 2，render 35×3、reader_live_update 22×3、reader 相关 52 项、render 全量 122×3、app 335×3、protocol 19/client 37 各×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `a616b9d1a330e49c40abb13dc08a2f757493ae32` 均 `VALIDATION OK`（post attempt1 既有 `export_dialog_test` 分享等待时序失败保留 raw，attempt2 通过），CI `52026534474` success。仅主机 L1/L2，未重建 APK、未测真机/模拟器/真实酒馆 L3/耗时/PSS/省电；门禁与 Issue #1 OPEN 不变；无协议/DTO/SQLite schema v5/依赖/锁变更；`rendererVersion` 不变，`minDepth=0/-1` 旧派生缓存 key 一次性不命中重建属预期；可 `git revert a616b9d`。
- v1.91.0+96 增量（I0 测试基线 / M2.1 导出与隐私，主机 L1/L2，非真机；仅测试代码与版本记录，无应用运行时行为变更）：导出弹窗 Widget 测试不再用 20–40 次固定短循环等待真实文件/分享异步，改用带 10s 截止、失败原因与 20ms 真实等待+`pump` 的 `_pumpUntil`；`tearDown` 删除临时目录遇占用重试。新增 700ms 慢临时目录真实 `showExportDialog` 回归，旧循环 fail-first `+0 -1`（`sharedPath` 仍 null），新码 `export_dialog_test` 9 项通过。导出三文件 19×3、app 336×3、protocol 19/client 37/render 122 各×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交前与推送后实际 SHA `797ebf5202811ea20b2ef897c0f711fc35c0f135` 均 `VALIDATION OK`，CI `52030323384` success；pre 首跑仅因验证脚本多余离线 `pub get` 改写 lock 镜像失败，保留 raw 后恢复 lock 通过。未重建 APK、未测真机/模拟器/真实酒馆 L3/性能省电，阶段门禁与 Issue #1 OPEN 不变，无协议/DB/依赖变更，可 `git revert 797ebf5`。详见 M2.1 第 24 节。
- v1.92.0+97 增量（M2.1 凭据安全 / 站点登录隔离，主机 L1/L2，非真机）：`LoginPage` 的站点统一登录上下文只属于当前服务器与站点账号。换服务器（输入地址或点最近服务器）清空 `_gatewayRequired/_gatewayAuthed/_totpPending/_gatewayCode/_gatewayUser/_gatewayPassword`，旧站点密码不会随下一次提交发往新服务器；改站点账号同时清旧密码与挑战/验证码；改站点密码只清挑战/认证/验证码而保留新输入；站点认证成功后仅修正 ST 密码仍沿用本站站点认证。旧码 fail-first `+4 -5`，新码登录相关 14×3、app 338×3、protocol 19/client 37/render 122 各×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff；提交与推送后实际 SHA `d7e8fafc1b07780c6da289c88cfaac74192dd555` 均 `VALIDATION OK`，CI `52033319437` success。尚待 Android 真机/模拟器与真实酒馆 L3，门禁不变，详见 M2.1 第 25 节。
- v1.93.0+98 增量（M2.1 凭据安全 / I0 测试基线，主机 L1/L2，非真机）：`SillyTavernClient.gatewayLogin` 不再把所有 3xx 当作站点登录成功。Location 缺失/非法或解析后指向 `/__auth` 自身路径抛 `GATEWAY_BAD_RESPONSE`，跨源抛 `REDIRECT_BLOCKED`，均不设置 `_handle/_csrf`；仅同源非认证路径才写入确认身份。仍不自动跟随重定向、不向目标来源转发 Cookie/CSRF/凭据，成功流程与 TOTP 等状态不变。真实 HTTP `gateway_test` 新增三项异常 3xx（跳回认证页/跨源/缺失 Location）旧码 fail-first `+2 -3`，新码 +5；gateway 5×3、client 全量 40×3、protocol 19×3、render 122×3、登录三文件 14×3、app 全量 338×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff。另修正既有同步协调器测试固定 90ms 等待在慢机误报的时序问题（改为条件等待 `scheduledTargets`，sync 17×3），失败 raw 完整保留。提交前与推送后实际 SHA `a9733a161b8f2038313935ce474fe3199984db38` 均 `VALIDATION OK`，CI `52038228593` success。未重建 APK、未测 Android 真机/模拟器、真实酒馆 L3、性能省电，阶段门禁与 Issue #1 OPEN 不变；不改协议/DB schema/依赖/锁，可 `git revert a9733a1`，详见 M2.1 第 26 节。
- v1.94.0+99（2026-12-27，M2.1 请求幂等 / M2.2 断线恢复，主机 L1/L2）：修复 `observe.jobs` 仅保留最近窗口时 send 无法核对的问题：先按 requestId 在已观察任务中匹配，再回退 `recovery-status` 精确查询；仅当返回任务 id/action 一致才更新，旧插件 0.1.22 的 409/null、查无任务统一转 `unknown` 人工核对，不把无回执当失败或重发。`StRepository.needsLiveReconcile` 决定是否自动轮询，`blocksNewRequest` 额外把 `unknown` 视为阻塞；新增持久化 `PendingRequestState.acknowledged`，仅允许用户确认后本地解除 unknown 占用，`acknowledgePending` 与 `resolvePending` 共用账号串行队列并以 DB 当前行优先，迟到旧核对不覆盖已解除/已终态。阅读器发送守卫读取阻塞语义；电脑页提供“重新核对”“解除占用”二次确认；协调器对核对期间的 StException 保留原待定请求并在下一轮重试，不因核对故障中断聊天快照同步。未改变 st-remote 协议、DTO 结构、SQLite schema v5、依赖/锁；旧版 0.1.22 安全降级为人工核对，0.1.23+ 提供完整精确查询。验证：Issue #2 新测试旧码 fail-first、Reader 旧守卫 fail-first、修复后关联三轮 +80、app 全量 348×3、pre/post `VALIDATION OK`，CI `52047886060` success；证据见 `docs/performance/M2.1.md` 第 27 节、`M2.2.md` 第 35 节和 `docs/performance/raw/v1.94-*`，回滚 `git revert dbb05d3`。
- v1.95.0+100 增量（2026-12-27，M2.1 账号隔离与凭据安全，主机 L1/L2，非真机）：登录页最近服务器记忆读改写改为显式 FIFO 串行，避免并发保存互相覆盖；安全存储读异常不再被当作空列表回写，`rememberServer` 只写回真实读到并合并后的列表，读失败上抛但不影响登录/会话主流程，最多保留 5 个去重地址。新增并发保存与读失败不覆盖回归（旧码 fail-first `+11 -2`），新 `session_store_test` +13、登录/会话五文件三轮 +33×3；protocol 19×3、client 40×3、render 122×3、app 350×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff，pre/post 实际 SHA `ca83238834a317e72a5323fb8bca5d322403be46` 均 `VALIDATION OK`，CI `52053842337` success。仅验证主机 L1/L2 与安全存储替身，未跑 Android Keystore 并发/真机/真实 SillyTavern L3；阶段门禁与 Issue #1/#2 OPEN 不变；不改协议/DB schema/依赖锁，可 `git revert ca83238`，证据见 `docs/performance/M2.1.md` 第 28 节。
- v1.96.0+101（2026-12-27，M1.5 渲染缓存正确性；主机 L1/L2；真机未验收）：`_inputFingerprint` 与 `_regexFingerprint` 所有字段改用 `_writeField` 的长度前缀编码，避免正文、名字、角色名/用户名、显示正则替换/trim 等字段以 `|`/`:` 拼接出相同 64 位 key 而串用渲染缓存（如系统楼层 `name='a|b', mes='Hello'` 与 `name='b', mes='Hello|a'`）；旧指纹与新指纹的区分有单测与真实 ReaderPage Widget 回归（旧失败/新通过），render 124×3、app 351×3 全过；提交 `a67f0d8`，CI `52058370355` 成功。arm64 release APK 本地构建 13,809,120 bytes 但手机上已有不同签名 1.0.0，安装失败且未覆盖用户数据，故真机性能/端到端仍未验收，阶段门禁不变。
- v1.97.0+102（2026-12-27，M2.2 前台保活，主机 L1/L2；真机未验收）：`RemoteKeepAlive.acquire` 同一目标同 key 且 `_drainFuture` 在途时不再返回 `Future.value()`，改为等待该在途 drain 的 Future；因此并发 start/update 的调用者不会提前得到成功，原生失败时会共同观察到异常，回滚结束后可继续重试。未改动 Android MethodChannel 契约、foreground service 参数或协调器轮询策略；新增 keepalive 并发等待/失败回滚回归（旧 fail-first `+9 -2`、新 +11）与协调器/电脑页/状态相关回归 45×3、全量 353×3，提交 `f740ff2` 前后实际 SHA `VALIDATION OK`，CI `52063520858`。真实设备当前仅完成 ADB 识别与安装失败核验（已有不同签名旧包，未覆盖），仍需独立包名旁路安装或安全切换后做真机验收。
- v1.98.0+103（2026-12-27，I0 测试基线 / 配图查看器保存回归稳定性，主机 L1/L2；无用户行为变更）：旧 `chat_image_viewer_session_test.dart` 用固定次数×30ms 轮询真实文件 I/O，慢存储时提前误报；改为 `_pumpUntilReal` 真实截止时间（15s）加保存按钮忙碌态、成功提示和查看器收尾条件等待，并新增 1200ms 目录延迟的确定性回归（旧轮询 fail-first），覆盖读取目录期间注销、改名后注销与正常保存。单文件 +7×3、三进程并发 +7×3、图片相关三文件 +42×3、app 354×3、protocol 19/client 40/render 124 各×3、analyze 0、format 146 文件 0 changed；pre/post 实际 SHA 均 `VALIDATION OK`，CI `52070645968` success。仅测试/版本调整，不修改生产代码、协议、DTO、SQLite schema v5、依赖锁或发布签名；真机 PLR-AL50 仅完成 arm64 release（debug 签名）安装、启动与登录页截图，真机性能/省电、M0.5 门禁与真实酒馆 L3 仍未验收。详见 M2.2 第 37 节、M0.5 第 12 节。
- v1.99.0+104 增量（2026-12-27，I0 CI 门禁 / Issue #3，主机 L1 与 GitHub Actions，非真机）：`.github/workflows/ci.yml` 原只运行三包中的两个测试且无包级 analyze/版本检查/CI 契约检查；现增 `python3 tooling/check_version_consistency.py`（pubspec/config/Gradle 动态版本接线一致）、`python3 tooling/check_ci_contract.py`（12 条必需命令）和 `tooling/test_tooling_contracts.py` 7 项 Python 单测，并补三包 analyze 与 `st_render_assets` test。旧 workflow 契约检查 7 缺失失败（raw 保留），红探针确认漏跑后删除；新码 protocol 19/client 40/render 124 各×3、app 354×3、四包 analyze 0、format 146 files 0 changed、lock 无 diff，pre/post 实际 SHA `307ede2cabfd951749dcf63c67d8c9a9b74234c0` 均 `VALIDATION OK v1.99.0+104`，CI `52075343842` success。未改动运行时数据流、协议、DTO、SQLite schema、依赖锁或 Android 业务代码；可 `git revert 307ede2`。仅 GitHub Ubuntu runner 验证，Windows 本地与 Android RC 构建、真机/真实酒馆 L3、性能/省电仍未验收，阶段门禁不变；证据见 `.github/workflows/ci.yml`、`docs/performance/I0-baseline.md` 第 4 节与 `docs/performance/raw/v1.99-*`。
- v1.100.0+105（2026-12-27，M1.5 阅读投影 / M3 视觉体验，主机 L1/L2，未重装真机）：新增 `app/lib/core/prose_paragraphs.dart` 的 `formatProseParagraphs`，仅对连续、顶层普通正文行之间补空行，跳过代码围栏/缩进代码/HTML/数学块/标题/列表/引用/表格/硬换行与跨行未闭合行内标记，且不改写原始消息、缓存文本或服务器数据；`SafeMarkdown` 在清洗后应用显示分段并把 `paragraphSpacing` 传给 `GptMarkdownStyleSheet.blockSpacing`；`ReaderStyle` 新增默认 1.2 倍字号的 `paragraphSpacing`（范围 0.5–2.0，kv 字段 `para`，旧配置缺省或非法值回退默认），设置页增加段间距滑杆与双行预览，阅读页、流式更新与样式重渲染共用同一显示路径。旧 `SafeMarkdown` 间距回归 fail-first 实测 `Expected >= 48.0 / Actual 0.0`（raw `docs/performance/raw/v1100-old-paragraph-fail-2026-12-27.txt`），修复后段落纯函数单测 `+6`、样式/安全相关五文件专项三轮 `+18×3`、`reader_render_test` 12×3、protocol 19×3、client 40×3、render 124×3、app 全量 363×3、app/package analyze 0 issue、format 148 files 0 changed、lock 无 diff，提交 `48c33be031df7f8c4cc019eb8d685d0dd8ba44af`，CI `52081493585` success，实际提交 SHA 上 pre/post 均为 `VALIDATION OK v1.100.0+105`，raw 见 `docs/performance/raw/v1100-*`。主机 L1/L2（纯 Dart 单测 + 真实 `SafeMarkdown`/`ReaderPage`/设置 Widget 回归），未改协议、DTO、SQLite schema v5、依赖或 st-remote；未以 v1.100 重装/重测真机，真机 PSS/帧率/同步/后台省电与 L3 端到端仍未验收，M0.5/M1.5/M2/M3 阶段门禁仍未通过，Issue #1/#2 仍 OPEN。回滚源码 `git revert 48c33be`，文档与 raw 随对应文档提交回滚。
- v1.101.0+106（2026-12-27，I0 跨平台 CI / 锁文件门禁 / Issue #3，主机 L1/L2 与 GitHub Actions，无用户行为或协议变更）：测试 job 扩为 `ubuntu-latest` + `windows-latest` 矩阵（`fail-fast: false`、`defaults.run.shell: bash`、`actions/setup-python@v5` 3.12、job 级 `PUB_HOSTED_URL: https://pub.dev`）；全平台执行四包 `pub get`、版本/CI 契约/tooling 单测（统一 `python`）、三包 `dart analyze`/`dart test`、app `flutter analyze`/`flutter test`，Linux 保留 `dart format`；新增 `git diff --exit-code -- '*.lock'` 锁文件漂移门禁。`app/pubspec.lock` 113 处 `https://pub.flutter-io.cn` URL 统一为 `https://pub.dev`，不改依赖版本或 sha256。`tooling/check_ci_contract.py` REQUIRED 扩为 13 项，`tooling/test_tooling_contracts.py` 9 项单测覆盖双平台矩阵/bash/setup-python/锁源/Linux-only format 与缺锁文件门禁负例。旧 workflow 契约 6 项失败保留；本机 Windows 宿主三轮（protocol 19/client 40/render 124/app 363 各×3，analyze 0，format 148 0 changed，tooling 9×3）与 push 后实际 SHA 复跑 `VALIDATION OK v1.101.0+106` 通过，GitHub CI run `52085950359` 两个平台 job 均 success（Windows 按设计跳过 format check）。未验证：Android RC 签名/AAB/升级链、真机 PSS/帧率/省电、真实酒馆 L3；Issue #1/#2 OPEN、阶段门禁不变。详见 [I0 基线](performance/I0-baseline.md) 第 5 节与 raw。
- v1.119.0+124（2026-12-28，M1.5 正文投影/柏宝绘槽位，主机 L1/L2；真机与真实酒馆 L3 未验收）：`reader_tags.dart` 新增 `projectBbiImagePrompts`，与 `inspectReaderText` 共用词法 token 规则；`<bbi_image>` 完整块投影为 `bbiImageSlotHtml`，未闭合真实配图块在隐藏栈中吞到文本末尾而不只删除开标签；代码围栏/行内代码/HTML 注释/转义/raw-text 示例不被当作配图。`display_pipeline.dart` 改为先对原始正文 `inspectReaderText` 提取显示正文与 `selectedBbi`，随后在显示正则前、`unwrapReaderTags` 后再执行 `hideImageTagPrompt` 结构投影，`rendererVersion` 升 `m1.7.0` 让旧缓存失效。`st_protocol/lib/src/bbi_image_scan.dart` 提供同规则块扫描并供 `chat_images.dart` 计算真实槽位数，避免协议计数与阅读器占位不一致。旧码 fail-first render `+33 -7`、protocol `+6 -1`；新码目标三轮、全量 pre/post（提交 `c99fd563e972dea6625fbfe4770288f9149558e6`）与 CI `52280742673` 通过；仅主机 L1/L2，未单独归档 app 旧码 Widget fail-first，未跑真实酒馆/真机 L3、性能与省电，详见 M3 第 80 节。
- v1.122.0+127（2026-12-28，M1.5 显示层原文 / Issue #9 R1，主机 L1/L2；真机与真实酒馆 L3 未验收）：`SwipeMessage.displayTextFor` 仅当消息当前 swipe 的 `extra.display_text` 为非空字符串且只读视图与消息活跃 swipe 一致（`shownSwipe == swipeId == message.swipeId`）时作为显示输入；`ReaderPage` 的派生文档、显示正则、柏宝绘结构投影与搜索显示正文使用该文本，原始 `message.mes` 继续用于编辑/发送/原始复制/导出/楼层指纹与协议对象。无有效译文、译文非字符串/空白、查看其他 swipe 或消息不是活跃 swipe 时回退 `swipeText`，译文不跨 swipe 泄漏；楼层请求比较包含显示层覆盖文本，变化的原文会重算派生文档/缓存，服务端原始正文和 SQLite 缓存不改写，`rendererVersion` 无需变更。旧码真实 `ReaderPage` Widget 回归 fail-first，新码目标 10×3、全量 app 425×3、protocol 20/client 40/render 129 各×3、runner 17 项与 pre/post 门禁通过，提交 `0b92a53`、CI `52319576146` success，详见 M3 第 81 节。
- v1.123.0+128（2026-12-28，M1.5 Issue #9 R0 代码字面/容器投影，主机 L1/L2；真机与真实酒馆 L3 未验收）：`reader_tags.dart` 的逐字符 tokenizer 与 st-remote 0.1.26（`284da1f`）保持一致，缩进代码块、引用/列表中的围栏代码及其迟到闭合不会被当作显示标签或可隐藏正文；`display_pipeline.dart` rendererVersion 升 `m1.8.0` 使旧缓存失效，FNV 金样更新；18 项共享金样、st-remote Node 9 项与浏览器恢复 3 轮、旧码 12/18 语义失败及旧 Dart Widget fail-first 均完成；提交 `701e4b738d35313aadf5f1e966279ba80e64eece`、CI `52336323768` success，pre/post 全量通过，未改 DTO/schema/依赖/服务器正文。真实酒馆、真机和性能未验收。
- v1.125.0+130（2026-12-29，M1.5 Issue #9 R3 内联隐藏 HTML 保真，主机 L1/L2；真机与真实酒馆 L3 未验收）：白名单 HTML 清洗器识别内联 `display:none`、`visibility:hidden/collapse`（大小写、CSS 注释、`!important`）与 `hidden` 属性，连同嵌套/后代内容隐藏；未闭合隐藏内容隐藏到结尾，未知空元素（如 `<img hidden>`）不吞后续正文，普通 style/class/title 内容仍可见且只去不支持属性；危险容器跳过改为无 RegExp 手动标签扫描，满足渲染热路径不逐标签构造正则门禁；`rendererVersion` 升 `m1.10.0` 让旧派生缓存失效，原始 `mes` 与服务器聊天、DTO/协议、schema v7、依赖锁、生成路径不变。旧码 unit 4 项与真实 `ReaderPage` Widget fail-first、初版 hygiene/void 失败日志保留；新码隐藏 unit 6、hygiene 13×3、Widget 1×3、pre 全量 protocol 20×3、client 40×3、render 177×3、app 427×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机 2000 楼微基准 cold 中位 480.7→485.9ms（+1.1%）、window misses 367.1→375.0ms（+2.1%，JIT 噪声内）。详见 M3 第 84 节。
- v1.126.0+131（2026-12-29，M1.5 Issue #9 R3 内联隐藏样式级联修正，主机 L1/L2；真机与真实酒馆 L3 未验收）：同一元素的 `display`/`visibility` 内联声明按 `!important` 优先、同优先级后写覆盖解析，修复后置或高优先级可见声明未能覆盖旧隐藏声明导致正文被误删、以及 `! important` 空格写法未被识别导致隐藏内容泄漏；`rendererVersion` 升 `m1.11.0` 使旧派生缓存 key 失效，原始 `mes` 与服务器聊天、DTO/协议、schema v7、依赖锁、生成路径不变。旧码 unit 2 项（`+6 -2`）与真实 ReaderPage Widget（`+0 -1`）fail-first 保留，新码 unit/hygiene 三轮、Widget 2 项×3、pre 全量 protocol 20×3、client 40×3、render 179×3、app 428×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机 2000 楼微基准 cold 481.6→487.2ms（+1.2%）、window misses 378.0→370.0ms（-2.1%，JIT 噪声内，非真机）。代码提交 `d109d6863f4a04dc5b21654469e31c49f2c520f1`，CI `52358862075` Ubuntu/Windows success，推送后实际 SHA post 全量通过（日志见 `docs/performance/raw/v1126-validation-post-2026-12-29.txt`）；真机/真实酒馆 L3 仍待验。
- v1.127.0+132（2026-12-29，M1.5 Issue #9 R3 折叠 `<details>` 隐藏正文保真，主机 L1/L2；真机与真实酒馆 L3 未验收）：白名单 HTML 清洗器对未展开的 `<details>` 只保留其首个直接 `<summary>` 的安全内容，隐藏其余正文与嵌套摘要；`open` 保留完整正文，`hidden`/内联隐藏样式优先，缺失 summary 且未展开隐藏到结尾但不吞后续兄弟正文。`rendererVersion` 升 `m1.12.0` 使旧派生缓存失效，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁和生成路径不变。旧码 unit `+8 -3` 与真实 ReaderPage Widget `+0 -1` fail-first 保留；无效行内围栏夹具与 wait-mode raw 保留后已重新取得有效旧码失败证据。新码 unit 11×3、Widget 1×3、pre/post 全量 protocol 20×3、client 40×3、render 182×3、app 429×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机 2000 楼微基准三轮中位 cold 487.2→482.6ms（-0.9%）、window misses 370.0→368.3ms（-0.5%，噪声内，非真机）。代码提交 `340b9accb592dfcc77f2f083d181747fec4be8a5`，CI `52365306206` Ubuntu/Windows success；post 首次编码乱码 raw 保留后以 UTF-8 重跑通过。Issue #9 仍 OPEN，真机/真实酒馆 L3、性能与省电未验收，详见 M3 第 86 节。
- v1.128.0+133（2026-12-29，M1.5 Issue #9 柏宝绘槽位顺序，主机 L1/L2；真机与真实酒馆 L3 未验收）：协议 `chatImageSlots` 按正文位置返回槽位，`ReaderPage` 以同一顺序在 `SafeMarkdown`/HTML 路径插入图片/等待占位，不把图片集中到正文尾；重复提示文本不重复计数，迟到图片仍按原存储路径替换占位，`HtmlWidget` 随槽位路径变化刷新。原始 `mes`、服务器聊天、DTO/外部协议、schema v7、依赖锁、生成路径与 `rendererVersion` 不变。旧码真实 ReaderPage Widget fail-first 与中途 live update 失败 raw 保留；新码 protocol 24×3、render 182×3、真实 ReaderPage BBI Widget 2×3、live 1×3、全量 app 431×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10/version/CI 契约与 lock 无 diff；主机 2000 楼三轮中位 cold 482.6→493.7ms（+2.3%）、window misses 368.3→375.9ms（+2.1%）、long body 9.7→10.0ms（+3.1%，JIT 噪声内）。代码提交 `deaeaa93dbc6a6495f088e6aedf963997ac0a20d`，CI `52377978368` Ubuntu/Windows success，实际 SHA post 全量通过；详见 M3 第 87 节。
- 验收口径：主机侧 L1/L2 与 2000 楼纯函数微基准见 [M1.5 验收记录](performance/M1.5.md)；这些数据不能替代 §8.1 的 Android 真机 A/B 档门禁。显示保真、复杂卡片、真机性能与省电仍待验；v1.23.0+28 已补真实 ST 1.19 公开源码 L1 显示正则契约金样并修正 JS/Dart 语义差异（见第 17 节）；v1.24.0+29 修复真实 ST 1.19 `settings` 字符串解析，并在隔离真实 ST 1.19.0 + st-remote 0.1.22 L3 验证客户端读路径显示正则生效与插件浏览器 native 回归（主机隔离，非 Android 端到端/真机，见 M1.5 第 18 节）；v1.25.0+30 已补阅读器逐楼请求/key memo（主机 L1/L2，见 M1.5 第 19 节）；v1.26.0+31 已补底部输入栏按楼层号跳转（窗口旧楼先补全缓存、范围与并发快照保护、320dp+200% 字体可用；主机 L1/L2，见 M3 记录第 10 节）。

## 9. 后台与通知

- 服务类型 `dataSync`，Android 14 声明类型；设置页引导关闭电池优化（只提示）。
- 通知渠道：`remote_status`（常驻低优先级）、`remote_result`（高优先级）、`update`（更新）。
- 权限：`POST_NOTIFICATIONS`（13+）运行时请求；拒绝只影响后台通知。
- 后台仅在存在待核对任务期间 2s 轮询（见 §6.5、§8.5）；待核对结束立即释放保活；服务端 `QUEUE_MS=120s` 内未认领标 `QUEUE_EXPIRED`，App 照常展示为待人工核对。
- 通知深链（v1.48.0+53，主机 L1/L2）：点击通知时若应用未就绪或未登录，只暂存最新目标；登录成功且路由重定向完成后的下一帧打开原服务器/角色/聊天/楼层，打开前清空待打开目标防止重复登录重放；已登录通知保持立即打开。Android 真机通知冷/暖启动与后台行为仍待真机验收。

## 10. 安全与隐私

- 仅 HTTPS；`networkSecurityConfig` 禁明文。自签证书不默认放行，只按指纹信任。
- cookie/CSRF 进加密存储；安全存储读写失败时登录/恢复明确失败，不静默回退明文文件；密码不落盘（可选记住密码默认关闭，用 Keystore）。公共客户端层拒绝非 HTTPS 地址，Cookie/CSRF 与跨源请求不转发。
- 可选 App 锁（生物识别/系统 PIN）；敏感页可开 FLAG_SECURE。
- 日志/诊断导出脱敏：不写正文、cookie、token、openid；发布前跑 `~/.dsh/scripts/publish-leak-check.sh --strict`。
- 清除服务器档案同时清快照/草稿/待定请求；图片缓存可单独清理。
- 第三方依赖许可证清单随发布输出。

## 11. 执行端：Cloud Runner、可选电脑协同与「本机酒馆」

### 11.1 Cloud Runner 与持久协调（S1 主机 PoC 已落码；S2/S3 未实现）

- 目标：在云酒馆旁运行受控的原版 ST 前端运行时（常驻或按需，可评估隔离 headless Chromium），接受独立 Coordinator 派发的已持久化任务，走真实原生 Generate / 停止 / 重生成和原生保存，而不是 Dart 重写 prompt builder 或直接调用模型代理冒充原生生成。
- 每账号/聊天限制 Runner 数量、内存、租约与队列；浏览器上下文/cookie/缓存严格按账号隔离，凭据不落手机日志；模型与扩展配置沿用云酒馆，不在手机保存模型 key。
- 持久 Coordinator 保存不可变任务事实与 route，支持 runner identity/capabilities、fencing、租约、取消和精确恢复；崩溃/重启/回执丢失不得自动换端重发。具体状态机/DTO 在 S2 设计评审与真实 SQLite/WAL 故障测试后确定，不能把独立 Python 模型（E4 63/63）当作产品实现。
- 写入一致性：MVP 托管写者串行并要求部署显式约束外部写者；专业正式门禁要求覆盖真实 ST save/编辑/删除/swipe/迟到图片的权威写入闸门。未证明的保证不允许写入 README 或发布说明。
- 云端柏宝绘/ComfyUI 等桌面扩展可用性取决于部署与网络，按真实 S1/S3 场景实测，不承诺全部桌面插件云端兼容。

### 11.2 手机单同源 ST WebView 前台兼容（规划）

- 没有服务端部署权限时，仅一个按需创建、同源且可取消的 ST WebView 负责调用原版生成入口；阅读/输入/楼层管理留在 Flutter 原生。
- 不逐楼创建 WebView，不把不受信任消息 HTML 注入原生 bridge，不跨源转发 Cookie/CSRF；网络、账号切换、权限和生命周期分别验证。
- 冷启动/内存开销以及锁屏、后台、进程杀死导致生成中断的风险必须明确告知用户；该模式不等价常驻云 Runner。

### 11.3 st-host（既有可选电脑增强，M4）

- 问题：现有电脑路径必须有人开着酒馆页面点「电脑接单」，因此需要独立的电脑端后台接单能力，但它不再是产品生成的唯一前提。
- 方案 A（推荐用于可选 PC 增强）：独立 sidecar，用无头 Chromium/Playwright 登录酒馆、打开 worker 页面并保持接单；专用酒馆账号；随 ST 容器启动，可手动停。
- 方案 B（后续）：插件 v0.2 把发送/生成迁到服务端原生执行，需要移植 prompt 组装；工作量大且与 Cloud Runner 路线重叠，不先做。
- App 侧：电脑页显示 st-host 状态（运行/连接/占用），并可切换「浏览器接单 / st-host 接单」；不得把电脑离线显示成云端不可用。
- 资源：无头 Chromium 约 300–500MB 内存，8G 机器上仅按需启用；用完可关。

### 11.4 本机酒馆（P3 研究）

- 酒馆是 Node + 前端的大型应用，PRoot Ubuntu + Node 理论上可行，但安装体积、性能、插件兼容都重。
- 结论先写：不承诺；只做一次可行性评估报告，再决定要不要立项。

## 12. 协议速查（已按实机核对）

基线：ST 1.19.0（Docker 镜像）、插件 `st-remote-poc` 0.1.22。插件挂在 `/api/plugins/st-remote-poc/` 下（`src/plugin-loader.js:222`）。

### 12.1 认证

1. `GET /csrf-token` → `{ "token": "…" }`（同时下发会话 cookie）。
2. `POST /api/users/login`，body `{ "handle", "password" }` → 设置会话 cookie；失败 403 `Incorrect credentials`，限流 429。
3. 之后所有 POST 带 `x-csrf-token` 头和会话 cookie；插件路由按 `req.user.profile.handle` 取当前用户，未登录 401 `LOGIN_REQUIRED`。
4. App 不保存密码；会话失效回登录页。「记住密码」可选且默认关闭，用 Keystore。

### 12.2 核心接口

| 用途 | 接口 | 请求体 | 返回要点 |
|---|---|---|---|
| 角色列表 | `POST /api/characters/all` | `{}` | 角色数组（含头像文件名） |
| 聊天列表 | `POST /api/characters/chats` | `{avatar_url, simple?}` | 聊天摘要；`simple:true` 只回 `file_name/file_id` |
| 聊天快照 | `POST /api/chats/get` | `{avatar_url, file_name}` | 数组：第 0 项非消息对象，其余为消息行（同 `parseSnapshot` 校验） |
| 设置/正则 | `POST /api/settings/get` | `{}` | 含 `extension_settings`（正则、Reader 标签来源）；真实 ST 1.19 的 `settings` 为 JSON 字符串，客户端兼容对象/字符串与 `data.settings` 包装，畸形响应报 `BAD_RESPONSE` |
| 聊天图片 | `GET /user/images/…`、`/user/files/…` | — | 带会话 cookie；仅用 `extra.bbiImage[swipeId]` 中 `status:"ready"` 且路径合法、扩展名合法的图 |

### 12.3 插件接口（手机只调前三个）

**`POST /observe`**，body `{target:{avatar,chat}}`

返回：`epoch`、`serverVersion`、`recoveryProtocol`、`tagProtocol`、`tagStatus`、`online`、`workerPresence`（`fresh|delayed|other-chat|expired|absent`）、`ready`、`canSwitch`、`workerBlocker`（`BUSY` 或 `GENERATING|ATTACHMENT|MODEL_OFFLINE|EDITING|DRAFT|INPUT_MISSING`）、`jobs[]`、`chatVersion`、`draftScope`、`readerScope`。

**`POST /enqueue`**，body `{target, epoch, requestId, action, …}`

- `requestId`：32 位小写十六进制，App 生成并持久化（幂等键）。
- `action`：`send | delete | roll | edit | switch | tag`。
- `send`：`text` 非空、≤4000 字、不能以 `/` 开头。
- `edit`：`text` ≤20000 字；`delete/roll/edit/tag` 带 `ref`。
- `ref`：`{index, sendDate, swipeId, isUser, contentVersion}`，`contentVersion` 为 14 位 hex（见 12.4）。
- `switch`：带 `destination:{avatar,chat}`，必须是同角色下已保存的另一条聊天。
- `tag`：`ref.isUser=false` 且 `observe.tagStatus === "ready"`。

返回任务：`{id, action, state, created, updated, reason, steps[]}`。

**`POST /recovery-status`**，body `{target, epoch, requestId}` → `{job}`；`epoch` 不一致回 409 `QUEUE_RESET`。

**错误码**（App 全部映射中文）：`WORKER_OFFLINE`、`WORKER_BUSY`、`WORKER_NOT_READY`、`QUEUE_RESET`、`REQUEST_CONFLICT`、`INVALID_MESSAGE`、`SWITCH_TARGET_UNAVAILABLE`、`TEST_QUEUE_LIMIT`、`LOGIN_REQUIRED`、`UNSUPPORTED_CHAT`、`VERSION_MISMATCH`、`QUEUE_EXPIRED`、`RECEIPT_TIMEOUT`。

**状态**：`queued → claimed`；`send` 加 `replied`；终态 `done | blocked | unknown | text_done | image_timeout | no_tags`。

**时间常数**：入队超时 120s；claim 回执超时 600s（switch 90s）；worker 心跳 75s 内有效、12s 内 `fresh`；任务保留 30 分钟；单用户队列上限 80。

**协议门**：`serverVersion`、`tagProtocol`、`recoveryProtocol`、`canSwitch`。不匹配只禁用对应能力并提示更新，不猜语义。

### 12.4 contentVersion（必须逐位一致）

现有实现：`st-remote-poc/extension/display.js:digest` + `st-remote-poc/extension/recovery.js:floorRef`。

```
contentVersion = digest([ row.mes, row.name ?? '', row.extra?.type ?? '' ])
digest: h1=0xdeadbeef, h2=0x41c6ce57；对 JSON 字符串逐 UTF-16 code unit：
  h1 = imul(h1 ^ c, 2654435761); h2 = imul(h2 ^ c, 1597334677)
  h1 = imul(h1 ^ (h1>>>16), 2246822507) ^ imul(h2 ^ (h2>>>13), 3266489909)
  h2 = imul(h2 ^ (h2>>>16), 2246822507) ^ imul(h1 ^ (h1>>>13), 3266489909)
  return (4294967296*(2097151 & h2) + (h1>>>0)).toString(16).padStart(14,'0')
```

Dart 实现按 32 位溢出语义（`& 0xFFFFFFFF`）逐位复刻；从现有扩展导出 ≥20 组金样进 `st_protocol` 测试。`floorRef` 拒绝对空 `send_date`、同 `send_date` 重复、`is_system` 的楼层建 ref。

## 13. 里程碑与阶段门禁

### 13.1 v2.0 云优先阶段（S0–S4，自 2026-12-28 起执行）

| 阶段 | 内容 | 退出/状态 |
|---|---|---|
| S0 定位与文档 | ADR v2.0、README/AGENTS/设计/路线对齐；区分现有/规划/PoC/未测 | 本轮完成；纯文档不升应用版本；不发布功能 |
| S1 独立聊天最小闭环 | 真实 ST Cloud Runner 自动原生文本 + 单同源 WebView 前台兼容 PoC；关闭电脑/接单后验证登录、角色/世界书/预设、流式/停止/重生成/切换与免刷新 | **部分通过（仅主机 PoC，阶段未通过）**：v1.121.0+126 `runner/` 通过 17 项单测与隔离真实 ST 1.19.0 原生发送/ST 保存 2 项集成×3（幂等/冲突、重启 unknown 不重发），仅本机回环/单预置账号/仅 `send`/单浏览器串行；Flutter 独立聊天入口、登录/账号隔离、单同源 WebView 兼容、云部署、流式/停止/重生成/切聊天/免刷新与 Android 真机 G-A 3/3 未实现/未跑；详见 [S1 记录](performance/S1-v2.0.md) |
| S2 持久协调 | durable journal、runner identity/capabilities、固定 route、fencing/租约、cancel/有限队列/重启恢复 | 未开始/未实现；真实 ST + SQLite/WAL 进程死亡与延迟/重复回执验收 |
| S3 双端与权威写保护 | PC 可选文本/手动图、托管写者串行、专业写入闸门覆盖实际 save/编辑/删除/swipe/迟到媒体/外部写者边界 | 未开始/未实现；E3 fail-first 后在真实路径 3/3 不丢新楼；未覆盖写者显式限制 |
| S4 正式发布 | 独立聊天与双端端到端 #4/#5/#6/#9、云部署/账号/生图、性能/省电/安全/签名/升级兼容 | 未开始；此前硬门未过不发布，PoC 不等于正式系统 |

> S1 主机输入竞态修复（2026-12-28，v1.121.0+126，主机 L1 + 隔离真实 ST L3，合成数据；**不是 S1 阶段通过**）：v1.120 推送后全量 post 的真实 ST 集成第 1 轮曾确定性阻断为 `blocked: st_input_failed`（预期 3 次原生模型生成、实际 0），旧失败 raw 保留未删除。旧 Worker 只等 context/角色/API/输入框便在 ST 初始化 `#loader` 移除前填输入，迟到初始化/重渲染会覆盖输入；现 `start()` 同时等待 loader 消失，`_fillComposer` 最多 3 次填值并复核，Send 前再校验输入。旧 `st-worker` 上新增就绪回归 2 项失败（提前返回、缺少复核），新码 `npm test --prefix runner` 17/17（含 2 项本地 fake ST 就绪）与隔离真实 ST 集成 2 项×3 轮通过；仅主机 L1 + 合成数据 L3，不改变 S1 未完成项及 S2–S4 未实现状态。详见 [S1 记录](performance/S1-v2.0.md)。

### 13.2 v1.x 历史里程碑（保留用于追溯，不替代 S1–S4）

| 阶段 | 内容 | 估时 |
|---|---|---|
| M0 协议内核 | Flutter 工程骨架 + CI；`st_protocol`（DTO/digest/状态机/校验）+ 金样；`st_client`（认证/Cookie/CSRF/三接口）；Mock 服务器契约测试 | 2–3 天 |
| M0.5 性能基准 | 造 2000 楼假聊天；实测 QuickJS 管线与三种渲染（原生 Markdown / 原生 HTML / 单 WebView）；输出真机数据与选型结论；**不达标就切 Kotlin 退路或改方案** | 2–3 天 |
| M1 阅读器 | 外壳四栏、服务器/登录、角色/聊天列表、阅读区与渲染资源、快照缓存、基础主题 | 1 周 |
| M2 遥控闭环 | observe 轮询、ready 映射、enqueue 全动作、草稿、待定请求恢复、前台服务与通知 | 3–5 天 |
| M3 完善度 | 图片/查看器、搜索、导出分享、TTS、多语言、主题包、App 锁、应用内更新、诊断、内嵌 Web 兜底 | 1 周 |
| M4 st-host | 无头浏览器 worker、电脑页状态与切换；可选插件 v0.2 流式/更多动作 | 1–2 周 |
| M5 多平台 | iOS/桌面端适配；本机酒馆可行性报告（仅研究） | 按需 |

> M0.5 进展（2026-12-24）：本机 Linux host 初测已出，见 `docs/performance/M0.5.md`（2000 楼 fixture 上 md/html/mixed 三条路线跑通，arm64 split release 16.9MB）；真机 A/B、QuickJS 管线、单 WebView 未测，**闸门未判定，M1 尚不能视为验收通过**。主线程构建成本（host ≈8ms/楼）是风险点。
>
> M1 进展（2026-12-24）：按主人指示先开 M1（M0.5 闸门欠账保留）。已接真实路由：`/login`、`/chats`、`/characters`、`/character`、`/chat`、`/remote`、`/settings`；登录页走 csrf + cookie 会话（密码不落盘，会话存 flutter_secure_storage，桌面缺 keyring 回退私有文件）；角色/聊天列表与角色详情网络优先、失败回退 sqlite kv 缓存；阅读器先读本地快照再拉最新（`/api/chats/get`），消息与快照落 sqlite，正文用 GptMarkdown（M0.5 的 md 路线）；主题 system/light/dark 可切换。`flutter analyze` 0 问题；`flutter test` 2 项通过（mock ST 服务器 + sqlite ffi）。未做/未验：角色/聊天头像图片（现用首字圆头像）、已读与未读标记、搜索、真机实测；M1 退出条件（§14 性能与验收项）尚未实测。构建：`flutter build apk --release --split-per-abi --target-platform android-arm64` 出包 26.9MB（`app-arm64-v8a-release.apk`，debug 签名，versionCode 2001）。2026-12-24 修复：release 包主 manifest 缺 INTERNET 权限导致「连不上服务器」，已补权限 + networkSecurityConfig 禁明文；登录加 home-auth 站点统一登录支持（GATEWAY_REQUIRED → 站点账号/密码 → ST 登录，含 TOTP 验证码）。
>
> M2 进展（2026-12-25）：遥控闭环代码完成，见 `docs/performance/M2.md` 验收表。observe 轮询（5s 定时 + 按 job 状态自适应）、ready 映射、enqueue 发送/编辑/删除/重 roll/切换电脑聊天、草稿、待定请求恢复（超时只查 recovery-status 不重发）、Android 前台服务与通知、通知点击深链、后台轮询均已落码；柏宝绘手动 tag（P1）未接。主机侧：st_protocol 12 项、st_client 17 项、app 58 项测试全过，analyze 0，debug 出包成功；**真机集成、性能、省电、Widget 金样未测，验收不通过**。
>
> M2.1 进展（2026-12-25，v1.1.0+2）：R01–R03 主机侧修复并验证，详见 `docs/performance/M2.1.md`。本地缓存/草稿/偏好/待定请求按规范化服务器身份 + 已认证账号隔离（schema v4，旧行空账号隔离）；安全存储失败不回退明文；待定请求先落盘、区分结果未确认与明确拒绝、按原 ID 对账且未知状态阻塞重复提交。主机侧：protocol 12、client 21、app 75 项测试通过，analyze 0，关键场景三轮复验；**真实酒馆/Android 真机 L3、后台省电与整体 M2.1 门禁仍未通过**。
>
> M1.5/M2.2/M3 进展（2026-12-25，v1.4.0+5）：I0 测试基线（v1.0.1+1）与 M2.1 账号隔离（v1.1.0+2）之后，M2.2 任务与快照同步分离（`SyncCoordinator`，v1.2.0+3，详见 `docs/performance/M2.2.md`）、M1.5 正文标签/显示正则/受控 HTML/窗口化缓存（`st_render_assets`，v1.3.0+4，详见 `docs/performance/M1.5.md`）、M3 柏宝绘手动 tag（能力门 + 确认 + 不自动重试，v1.4.0+5，详见 `docs/performance/M3.md`）已落码。主机侧 L1/L2：protocol 12、client 24、render 34、app 95 项通过，analyze 0，关键场景三轮复验；**QuickJS/后台 isolate、窗口化 DB 分页与差量写入、图片加载/查看/保存/重试、真实酒馆金样、Android 真机性能/省电/视觉 L3 均未验收，不改变 M0.5/M2/M3 阶段门禁结论**。
>
> M3 同源聊天配图进展（2026-12-25，v1.5.0+6）：基于 st-remote-poc 0.1.22 `extra.bbiImage` 契约完成只读配图路径选择（当前/显式 swipe、ready、prompt 原文匹配、slotSeq 最新）、客户端同源带会话加载（禁重定向、MIME/魔数校验、12MiB 上限、非白名单路径零请求）与 App 端 64MiB/256 条 LRU 降采样缓存、账号作用域 provider、加载/缺失/失败重试状态、全屏缩放查看与保存；迟到图继续由快照变化自动重绘，不用手动刷新。主机侧 L1/L2：protocol 18、client 32、render 34、app 112 项通过，analyze 0，关键场景三轮复验（详见 `docs/performance/M3.md`）；**仍缺真实酒馆/柏宝绘插件与 Android 真机 L3、低内存清理/离屏下载取消、楼层管理与移动端视觉验收，M0.5/M2/M3 阶段门禁不变**。
>
> M3 低内存保护进展（2026-12-25，v1.5.1+7）：`StGoApp` 接管系统 `didHaveMemoryPressure`，通过 `memoryPressureProvider` 清理当前账号配图字节缓存，并通知 `ReaderPage` 清空进程内渲染缓存；不清除会话、草稿、待定请求或当前可见正文。全屏查看按屏幕物理宽度（64–2048px）降采样，避免 12MiB 压缩图按原尺寸解码。主机侧 L1/L2：protocol 18、client 32、render 34、app 115 项通过，analyze 0，关键场景三轮复验（详见 `docs/performance/M3.md`）；**低端机分级窗口/更小图片缓存、离屏下载取消、真实图片解码内存与 Android 真机压力测试仍未验收，M0.5/M2/M3 阶段门禁不变**。
>
> M3 移动端视觉修复（2026-12-25，v1.5.2+8）：新增 320dp 宽 + 200% 字体 Widget 回归，先复现楼层长按操作面板 `RenderFlex overflowed by 271 pixels on the bottom`，再把面板改为 `isScrollControlled` + 最高 80% 屏高的 `SingleChildScrollView`，编辑/删除对话框在 320dp/2x 下验证不溢出；主机侧 app 116 项通过、analyze 0、320dp 大字体用例三轮复验（详见 `docs/performance/M3.md`）；**真机 320/390dp 视觉、超长楼层面板滚动、低端机分级缓存、楼层管理强化与真实插件 L3 仍未验收，门禁不变**。

> M3 配图下载取消（2026-12-25，v1.6.0+9）：`st_client.SillyTavernClient.fetchChatImage` 增加可选 `ChatImageRequest`（`CancelToken` + 取消 Completer），`_readCapped` 改用 `StreamSubscription`，取消时立刻停止读取以 `CANCELED` 结束，不返回半张图；`ChatImageCache` 增加 `retain/release` 可见引用计数与 `cancellableFetch`，同路径仍合并下载，只有最后一个可见引用离开时才取消在途请求，`clear`/`dispose` 行为保持；`ChatImageTile` 销毁时释放引用、重新可见时重新加载。复现测试证明取消前请求未取消、Widget 销毁后请求立即取消且迟到结果不写入缓存；主机侧 protocol 18 / client 33 / render 34 / app 119 项通过、analyze 0、关键配图与 reader 回归三轮全绿（详见 `docs/performance/M3.md`）；**低端机分级窗口/图片缓存、真机 320/390dp 视觉与真实插件 L3 仍未验收，门禁不变**；提交 `fd4cd94`，CI run `51763657282` 成功。

> M3 设备档位分级缓存（2026-12-25，v1.7.0+10）：`app/lib/core/device_profile.dart` 新增内存档位策略（`lowRam || memoryClassMb < 256` 走低档：32MiB/128 条图片缓存、80 楼渲染窗口；否则 64MiB/256 条、160 楼）；`MainActivity` 通过只读通道 `stgo/device.memoryInfo` 返回 `ActivityManager` 的 `isLowRamDevice`/`memoryClass`，`main()` 启动探测一次并仅在失败时回退标准档；`readerCacheBudgetProvider` 同时作用于 `chatImageCacheProvider` 与 `ReaderPage` 的 `RenderCache`，内存压力回调与账号隔离逻辑不变。主机侧新增策略/通道 mock/回退与低档 ReaderPage 集成测试，app 124 项、client 33 项、render 34 项、protocol 18 项通过，档位相关 15 项三轮全绿（详见 `docs/performance/M3.md`）；**本机 Android SDK 36.1.0 存在，但 `flutter build apk --debug` 因 Gradle 配置阶段 sdkmanager 下载 NDK 28.2.13676358 时 Connection reset 失败，Kotlin 通道未完成编译验证；无真机，档位探测/内存表现与 L3 均未验收，门禁不变**。
>
> **性能欠账（未清，不静默跳过）**：M0.5 闸门仍未判定——真机 A/B（2000 楼 × md/html/mixed）、QuickJS 管线、单 WebView 均未测，`docs/performance/M0.5.md` 只有 Linux host 初测。M1/M2 已按开发安排提前落码，但任何阶段发布前必须补真机基准、确认渲染路线，或按实测结果调整方案；在补齐前，M1 的渲染/DB/网络改动不能算「性能过关」。

每个里程碑的退出条件是 §14 对应性能与验收项实测通过，不接受「预计没问题」。

## 14. 测试与验收

- 单元：digest 金样 ≥20 组；所有错误码映射；状态机转换；requestId 幂等；ref 校验边界（重复 send_date、系统楼、用户楼）。
- 契约：Mock Web 服务器 + 真实 ST 1.19.0 容器（只测非个人数据）；验证登录、快照解析、observe 各状态、enqueue 每个动作、恢复路径。
- Widget/金样：四栏、阅读页、状态卡、错误提示，zh/en × 深色/浅色；字号放大 1.3 倍不截断。
- 集成（模拟器 ↔ 测试酒馆）：登录 → 读聊天 → 发送等到 done；发送中杀进程 → 恢复不重发；切聊天；图片；电脑阻塞提示。
- 性能：按 §8.1 硬预算执行（A/B 两档参考机）；M0.5 先测基准，之后每个里程碑实测过关。
- 性能基准（§8.1 全表，release 构建）：每个涉及渲染/DB/网络/DTO 的 PR 必须附 profile 数字；记录到 `docs/performance/`（设备、版本、方法、原始输出）。主线程同步网络/DB I/O 必须为 0。
- 内存回归：2000 楼滑动 + 20 张大图 + 10 次进出聊天后无持续增长；图片缓存不超 64MB；`dumpsys meminfo` 对照 §8.1。
- 省电回归：Battery Historian 跑 10 分钟待回复与 5 分钟空闲，对照 §8.1；空闲后前台服务必须已停。
- 安全：凭据仅加密存储；明文 HTTP 被拒；防截屏开关有效；公开前跑 leak-check。
- 发布：签名 APK、SHA-256、versionCode 单调；应用内更新校验失败拒绝安装；README/AGENTS.md 同步。

## 15. 风险与边界

| 风险 | 应对 |
|---|---|
| 电脑必须开酒馆页面接单 | 明确提示；M4 st-host 解决；初期文档写清 |
| 酒馆 API 随版本漂移 | 协议门 + 契约测试；锁定 ST 1.19.0 基线 |
| 列表滚动/图片内存超标 | 窗口分页、cacheWidth 降采样、内存压力清缓存；按 §8.1 实测回归 |
| 构建资源（J1900 8G）吃紧 | 先跑 mem-precheck；优先 arm64；必要时 CI 或另一台机器构建 |
| 第三方许可 | 不复制外部项目源码；依赖清单与许可证审查；只通过 HTTP 对接 |
| 功能范围膨胀 | 严格按 §3 优先级；复杂配置一律内嵌 Web 兜底 |
| st-host 无头浏览器占用内存 | 按需启动、可停、独立状态可见 |
| 正则/渲染语义或性能不达标 | M0.5 先测；QuickJS 金样对齐；不达标换原生或调整管线（§8） |
| HTML 组件保真/性能差 | 白名单标签先行；复杂卡片才退到隔离子 WebView；实测选型 |
| 低端机内存紧张 | 窗口/缓存按设备档位缩放；内存压力回调 + 低内存检测 |
| 云端 Runner 无界占用/跨账号泄漏 | 每账号/聊天运行时实例配额、租约/超时、上下文隔离、安全存储与真实部署压测；S1–S2 未过不发布 |
| 同聊多写者旧完整快照覆盖 | 托管写者串行仅作为 MVP 限制；专业发布用权威写入闸门并覆盖真实 ST 写入口/迟到媒体；不宣称 exactly-once/全局强一致 |
| WebView 兼容被锁屏/杀进程中断 | 明确前台依赖与中断反馈；后台可靠生成由 Cloud Runner 承担；仅单个同源、最小 bridge、不向第三方传凭据 |
| 现版 st-remote 单 worker/重启丢队列 | 不复用其内存队列作为多端持久协调；S2 新增 durable journal/fencing/固定 route，并保留旧协议兼容门 |

## 16. 已定与待补

- 已定（2026-12-24）：框架由我定——Flutter + Kotlin 宿主，性能为第一约束；M0.5 基准门不达标则渲染/UI 层切 Kotlin 退路；先完善设计、再开工。
- 已定（2026-12-28，S0，[ADR-0001](adr/0001-cloud-first-v2.md)）：云酒馆独立聊天默认；专业部署 Cloud Runner + 持久协调器自动原生生成；无服务端权限保留单个同源 ST WebView 前台兼容；电脑仅在用户显式选择时作为可选增强；手机保持原生阅读，不重写酒馆；采用分级写入一致性（MVP 托管写者限制，专业权威闸门）。这是架构决策，不是 S1–S4 已实现声明。
- 待补（不阻塞独立工作）：性能基准真机型号；云 Runner 部署形态/版本矩阵/资源上限、写入闸门接口与外部未协调页面限制、云上柏宝绘/ComfyUI 可达性、Android 后台/省电实测；S1–S4 路线见 §13.1；st-host 按可选电脑增强 M4 排期；发布先用 GitHub Release + 应用内更新。

> M3 楼层本地复制正文（2026-12-25，v1.8.0+11）：`FloorActionKind.copy` 接入长按操作面板；复制当前只读 swipe 的原始正文，不依赖柏宝绘/电脑状态，不发起 enqueue 或任何远端写入；剪贴板异常给出重试提示。主机侧 app 127 项通过、analyze 0、复制与楼层操作回归三轮 `+11`（详见 `docs/performance/M3.md` 第 7 节）；**真机剪贴板实际写入、楼层管理进一步强化、真机视觉、低端机与真实插件 L3 仍未验收，门禁不变**。

> M2.2 新内容累计提示（2026-12-25，v1.9.0+12）：`ReaderPage` 在快照尾部确认新增楼层时累计 `_newContentCount`，阅读区底部浮层显示「有新内容 (N)」，不自动滚动、不覆盖搜索/草稿；点击后清零并滚动定位到最新楼。主机侧 app 128 项通过、analyze 0、关键回归三轮 `+5`（详见 `docs/performance/M2.2.md` 第 8 节）；**真机滚动锚点与视觉、整列表重建优化、网络状态监听、低端机与 L3 仍未验收，门禁不变**。

> M2.2 网络状态监听（2026-12-25，v1.10.0+14）：`connectivity_plus` 经 `NetworkStatusSource` 注入 `SyncCoordinator`；离线暂停空闲轮询、不空转，阅读器显示「网络已断开 · 显示本地缓存，恢复后会自动同步」并保留待定请求，恢复联网立即 `observe`、用原 `requestId` 对账并强制完整快照刷新（即使 `chatVersion` 未变）。主机侧 app 132 项、protocol 19 项通过、关键回归三轮每轮 15 项；Pixel9_API36 模拟器补验 release arm64 split 构建/安装/登录页启动（28,474,732 bytes，27.15 MiB，仍超 25MiB 门禁）。**真实设备网络切换/Doze、真实酒馆 L3、整列表逐楼重建仍未验收，门禁不变**（详见 M2.2 验收记录第 9 节）。

> M3 登录页最近使用服务器（2026-12-25，v1.11.0+15）：`SessionStore` 用独立安全存储键记住成功登录过的规范化服务器地址，最多 5 条、最近在前、去重，不保存账号、密码、Cookie 或会话；`LoginPage` 在服务器输入框为空时预填最近一条并展示「最近使用」Chip 回填，读取失败或无记录隐藏；辅助列表写失败不阻断登录。主机侧 app 140 项、protocol 19、client 33、render 34 通过、analyze 0、关键回归三轮 `+14`（提交 `5440ddf`，CI `51784755323` 成功）；Pixel9_API36 模拟器补验 release arm64 split 构建/安装/空态登录页启动（28,474,812 bytes，27.15 MiB，仍超 25MiB 门禁）。**真机安全存储持久化、Chip 触控、多服务器切换与完整多服务器管理仍未验收，门禁不变**（详见 M3 验收记录第 9 节）。

> M1.5 角色级正文标签（2026-12-25，v1.12.0+16）：`readerTagsProvider` 全局键与新增 `readerCharacterTagsProvider(avatar)` 键都内嵌规范化服务器地址，账号列仍隔离；角色覆盖优先，可「恢复默认」删除当前角色行回落到全局；旧 `setting|reader_tags` 不自动认领。顶部弹窗修复了退场动画期间输入控制器提前释放导致的崩溃（Widget 回归先失败、修复后通过）。主机侧 app 141 项、render 34、client 33、protocol 19 通过，analyze 0、format 0 changed、关键回归三轮 `+6`（提交 `707b87f`，CI `51787477399` 成功）。**未重建 APK，真机宽/窄屏/大字体下弹窗触控、真实酒馆 L3、DB 窗口化/isolate/省电仍未验收，阶段门禁不变**（详见 M1.5 验收记录第 6 节）。
>
> M1.5 全局正文标签加载竞态修复（2026-12-25，v1.12.1+17）：`ReaderTagsNotifier` 增加 `_revision`，初始 `_load` 捕获版本并在写入前校验 `_scope` 与版本；`setTags`/`reset` 先递增版本再写状态与持久化。`reader_tags_race_test.dart` 用延迟 `loadKv` 的假 `AppDb` 复现旧值晚到覆盖用户新标签（修复前 `Expected ['narrative'] Actual ['content']`），修复后 2 条回归通过并三轮复验。全量 app 143 项、render 34、client 33、protocol 19 通过，analyze 0、format 105 files 0 changed（提交 `c39877a`，CI `51788467640` 成功）。**未重建 APK、未真机点按，真实酒馆 L3、DB 窗口化/isolate/省电仍未验收，阶段门禁不变**（详见 M1.5 验收记录第 7 节）。

> M1.5 快照窗口 keyset 分页 API（2026-12-25，v1.13.0+18）：`AppDb.loadSnapshotWindow` 在单次读事务内按服务器 + 账号 + 角色 + 聊天文件定位快照，复用 `messages(snapshot_id, idx)` 复合主键索引，`idx DESC LIMIT limit+1` 取窗后反转为 `idx` 升序，返回 `MessageWindow`（`messages`/`fetchedAt`/`hasMore`/`oldestIndex`）；`StRepository.cachedChatWindow` 复用 `.jsonl` 规范化与账号作用域。`app_db_window_test.dart` 4 项回归覆盖 2000 楼 25 页不重不漏、多服务器/账号/角色/聊天隔离、差量更新删除后窗口与旧 `loadSnapshot` 一致、空快照/越界/非法 limit。全量 app 147 项、render 34、client 33、protocol 19 通过，analyze 0、format 0 changed、关键回归三轮 `+4`（提交 `498c92d`，基点 `a4bab4a`，CI run `51789936904` success；推送后全量 app 147 与关键回归三轮复跑通过）。**阅读器 `ReaderPage._loadCache` 仍全量读取缓存，在线快照仍全量替换，未接入窗口按需加载；未重建 APK、真机与真实酒馆 L3/isolate/省电仍未验收，阶段门禁不变**（详见 M1.5 验收记录第 8 节）。

> M0.5 release APK 原生库压缩（2026-12-25，v1.14.0+19）：`app/android/app/build.gradle.kts` 启用 `packaging { jniLibs { useLegacyPackaging = true } }`，清单 `extractNativeLibs=true`，不删功能/依赖/字体；同代码同版本受控对比 arm64 release split `28,474,812 bytes`（27.16MiB，未压缩且超 25MiB）→ `13,736,572 bytes`，v1.14.0+19 终包 `13,736,552 bytes`（13.10MiB，-51.76%），`tooling/check_apk_size.py` 三轮 PASS，新增 `android_packaging_test.dart` 守卫配置；Pixel9_API36 模拟器（非真机）arm64（2019）/x86_64（4019）split 干净安装成功、登录页各 3 次冷启动正常（arm64 经转译 3467/3857/3391ms、PSS 190,310KB；x86_64 2148/1250/1195ms、PSS 94,078KB），logcat 无 FATAL/MissingPlugin/UnsatisfiedLink。主机侧 app 148、protocol 19、client 33、render 34 项通过、analyze 0、format 0 changed，关键脚本与回归三轮通过。**仅关闭体积子门禁；M0.5 整体仍因真机 A/B、生产阅读器 2000 楼、耗电、正式签名与真实酒馆 L3 未验收而不通过**（详见 M0.5 记录第 9 节）；交付提交 `9626a42`，CI `51793394512` success，实际 SHA 复跑协议19/客户端33/渲染34/应用148通过。
> M1.5 阅读器快照窗口接入（2026-12-25，v1.15.0+20）：`AppDb.loadSnapshotWindow` 在同一读事务补 `COUNT(*)` 为 `MessageWindow.totalCount`；`ReaderPage` 打开缓存聊天时只读取设备档位容量的一页（低档 80/标准 160），`initialScrollIndex` 定位窗口首楼且不预取旧页，向上滚到占位入口才 post-frame 读取更早一页，完成后按当前可见真实楼层恢复锚点；`_loadOlder` 校验挂载/repository/generation/`fetchedAt`/`totalCount`/`page.messages.last.index == start-1`，迟到旧页丢弃并保留重试入口。在线 `SyncSnapshotEvent` 仍以权威全量替换并重置窗口态，`_appendedFloorCount` 按窗口偏移只提示新增楼层，不强制跳底；搜索/导出/长按楼层/旧楼深链通过 `_ensureFullMessages` 补全并保持锚点。新增 6 项真实入口 Widget 回归与 1 项主机 DB 微基准，全量 app 155 项三轮通过、关键窗口回归三轮 `+6`；2000 楼 host DB p50 全量 9.29–11.97ms vs 20/80/160 楼尾窗 1.15–1.54/1.46–1.82/1.81–2.20ms（仅 L1，不是真机性能）；提交 `323c2d5`（基点 `567bc14`），CI run `51799674510` success，推送后该实际 SHA 复跑通过。**真机窗口性能/耗电、真实酒馆 L3、isolate/QuickJS 仍未验收，M0.5/M1.5 门禁不变**（详见 `docs/performance/M1.5.md` 第 9 节）。

> M1.5 渲染 key FNV-1a 原生 64 位优化（2026-12-25，v1.16.0+21）：`st_render_assets` 的 `fnv1a64` 不再逐字符构造 BigInt，改为原生 64 位 int 回绕并拆分高/低 32 位输出 16 位小写 hex，与旧无符号 64 位实现逐位等价；请求 key、渲染 key 金样不变，10k 正文哈希约 0.74ms→0.012ms、RenderCache 命中约 0.74ms→0.017ms（主机 L1 微基准，非真机）。仍保留完整原文参与 key，未改缓存语义；剩余渲染 miss 约 3.2–3.3ms/10k 正文仍含标记/正则/清洗与深度扫描，后续继续移出 UI isolate 并补真机数据。提交 `3e4b66a`（基点 `bd105d9`），CI run `51802808384` success；详见 `docs/performance/M1.5.md` 第 10 节。

> M2.2 离线/在飞 observe 竞态修复（2026-12-25，v1.17.0+22）：`SyncCoordinator._observeOnce` 在 `remoteObserve` 成功返回后若 `_online` 已为 false 则丢弃该迟到回执，不更新 observe、不清除 `s.error`、不触发快照；异常分支离线时统一 `_markOffline(s)` 保留 `OFFLINE`。断网时暂停空闲轮询/显示离线错误，恢复联网由 `_handleNetwork(true)` 立即重新 observe 并强制快照对账。确定性回归在旧代码失败（`Expected: 'OFFLINE' Actual: <null>`），新代码通过；提交 `5b0fe57`（基点 `3e4b66a`），CI run `51803297085` success，推送后实际 SHA 复跑全量 app 156 项、sync 12 项三轮、packages 19/33/37、analyze 0、format 0 changed；详见 `docs/performance/M1.5.md` 第 11 节。

> M1.5 渲染清洗热路径正则预编译（2026-12-25，v1.18.0+23）：`st_render_assets` 的 HTML 白名单清洗、文档/围栏投影与配图提示替换复用文件级静态 RegExp，`_sanitizeAttrs` 对空属性直接返回；不改变清洗白名单、转义规则、投影顺序、渲染 key 或缓存语义。主机 L1 三轮 10k 正文 renderDisplay 冷 miss 约 3.2ms→2.77ms（约 13–14%，非真机），旧源码源码约束回归失败、新源码三轮通过；提交 `77d5266`（基点 `d30fa32`），CI run `51805457561` success，推送后实际 SHA 复跑 app 156、render 40、client 33、protocol 19、analyze 0、format 0 changed；真机首屏/滚动/耗电与 isolate/QuickJS 仍未验收，M0.5/M1.5 门禁不变（详见 `docs/performance/M1.5.md` 第 12 节）。
> M1.5 阅读器窗口顶部预取（2026-12-25，v1.19.0+24）：`ReaderPage` 在真实用户向上滚近窗口顶部（距顶部≤2 个真实楼层）时提前加载更早一页缓存，不再等待占位 loader 进入视口；真实用户滚动由 `ScrollStartNotification/ScrollUpdateNotification.dragDetails != null` 判定，初始布局与程序化定位不触发。保留一页大小、尾窗首屏（低档 80/标准 160 楼）、锚点恢复、`fetchedAt/totalCount/相邻下标/generation` 迟到页校验、在线权威快照全量替换、搜索/导出/长按楼层/旧楼深链补全与离线错误语义；加载占位仅作兜底。仅主机 L1/L2 验证，不改变真机性能门禁；提交 `eb107c9`（基点 `f3373b8`），CI run `51807942864` success，推送后实际 SHA 复跑通过。

> M1.5 显示正则编译 LRU 缓存（2026-12-25，v1.20.0+25）：`st_render_assets` 的 `applyDisplayRegexScript` 以宏替换后最终 `patternText` 为键缓存 128 条编译结果（`LinkedHashMap` LRU），替代每次调用 `_parseRegexLiteral` 新建 RegExp；保留 `/pattern/flags` 大小写/全局语义、`{{char}}/{{user}}` 展开、非法 pattern 跳过与正文原样返回，不持久化、不改协议/DB/渲染 key。新增 3 项回归（解析计数复用、宏/flags 隔离、LRU 与非法缓存跳过）与主机 L1 微基准：短正文 4 万次调用约 13.3→9.7µs/轮（-27%），2000 楼冷渲染中位 903.2→866.5ms（约 -4%，小幅）；仅 L1 主机，真机性能/真实酒馆金样与 M0.5/M1.5 门禁不变，提交 `a6891fc`（基点 `b851785`），CI run `51810309163` success（详见 `docs/performance/M1.5.md` 第 14 节）。

> M2.2 路由增量（2026-12-26，v1.72.0+77，主机 L1/L2）：`/chat` 的 `ReaderPage` 必须具备目标级页面身份。GoRouter 18.2.1 的 `pageKey` 仅为 matchedPath 衍生键，不含 query；同路径 `go` 切换聊天可能复用旧 `ReaderPage` State。现 `/chat` builder 以 `avatar`、`chat`、`floor` 构造带长度前缀的 `ValueKey` 交给 `ReaderPage`，目标变化时销毁旧 State、重新按新目标加载，同参数 go 保留页面状态；不改变 `SyncCoordinator` 的自动同步、账号/聊天作用域或写协议。回归入口使用真实 `StGoApp`、生产 `routerProvider` 与 SQLite FFI，验证新聊天正文与标题加载、旧正文移除且草稿仍属于旧聊天。

> M1.5 持久渲染缓存增量（2026-12-26，v1.73.0+78，主机 L1/L2）：`AppDb` schema 升至 v5，新增按规范化服务器 + 已认证账号 + 聊天 + request key 隔离的 `render_cache`，默认账号保留最近 20 个聊天、每聊最多 300 条、账号 UTF-8 输出总量 8MiB；v4→v5 迁移只增量建表，保留快照/KV/草稿/待定请求与账号归属，不重跑旧账号重建。`RenderCache.seed` 只填缺失 key 且不计作渲染；仓库层映射 `DisplayResult` 并跳过未知 kind；`ReaderPage` 首次挂接同步协调器前恢复本聊天缓存，400ms 合并写回新结果，切账号/销毁前先写回旧仓库再清空队列。该缓存只保存可重建派生输出，不写回服务器、不替代同步；真实酒馆/真机/真实性能仍未验收。

> M2.1/M3 阅读样式服务器隔离增量（2026-12-26，v1.74.0+79，主机 L1/L2）：`ReaderStyleNotifier` 的 KV key 由固定 `setting|reader_style` 改为 `readerStyleKvKey(baseUrl)`（`setting|reader_style|` + 规范化服务器 JSON 数组），读取与写入按规范化服务器 + 已认证账号隔离，保留晚到加载丢弃、切账号/退出回默认样式；旧 `setting|reader_style` 无服务器身份的行保留但不自动认领，新写入不再触碰旧键。新增真实 ProviderContainer+SQLite FFI 回归两项，旧码 fail-first `+0 -2`，新码定向 `+2 ×3`、相关 `+14`、app 292×3，analyze 0、format 0 changed；仅主机 L1/L2，真机与真实酒馆 L3 仍未验收。代码提交 `3ee02ee`，CI run `51957215068` success；详见 M2.1 第 20 节、M3 第 50 节。

> M1.5 配图标签隐藏与渲染缓存版本增量（2026-12-27，v1.79.0+84，主机 L1/L2）：`hideImageTagPrompt` 快速路径不再用大小写敏感的小写子串判断，而由忽略大小写的 `_bbiTagPattern.hasMatch(text)` 决定是否进入配对槽位替换/未闭合清理；修复 `<BBI_IMAGE prompt="...">` 等大小写变体在助手楼吞掉槽位占位、在用户/系统楼泄漏 prompt 文本的问题。`rendererVersion` 升至 `m1.6.1`，旧进程内 key 与 v1.73 起SQLite `render_cache` 中的旧输出不再命中；`fnv64_test` 金样与 `reader_tags_regression_test` 版本断言有意更新，属预期缓存重建，不涉及协议/DB schema。旧真实 Widget 显示 `前HIDDEN_UPPER一只猫后`；新码 render 121×3、app 306×3 等全量 VALIDATION OK，提交 `baa26e0` / CI `51982814727` success；未测真机/模拟器/真实酒馆 L3/性能省电，阶段门禁未通过。

> M3 楼层复制引用复核（2026-12-27，v1.80.0+85，主机 L1/L2）：长按复制菜单打开后自动同步可能改写正文或替换快照，`ReaderPage` 的复制分支现重读当前 `_messages`，检查下标并调用 `confirmFloorRef(latest, selectedRef, 'copy')`，仅复制仍匹配同一楼层引用的当前 swipe 原文；失配时提示「这一楼已经变了，请重新选择」，不写剪贴板、不发起写请求，自动同步仅追加无关新楼层时未变化楼层仍可复制。旧码真实 Widget 回归 `+3 -1`（预期未写入，实际写入旧正文）；新码复制回归 4×3、相关 14 文件 61、app 308×3、protocol 19/client 37/render 121 各×3、analyze 0、format 145 files 0 changed，提交前与推送后实际 SHA `a11dc38c4691243e3c6066ae4c2577287de77313` 均 `VALIDATION OK`，CI `51986575812` success；仅主机 L1/L2，真机/模拟器/真实酒馆 L3/性能省电未验，阶段门禁不变，无协议/DB/依赖变更，可 `git revert a11dc38`。详见 M3 第 56 节。

> M1.5/M2.1/M3 本地续读与最近阅读（2026-12-27，v1.102.0+107，主机 L1/L2）：SQLite schema v6 新增独立 reading_progress 表（四元组主键、最近索引），只存可重建本地派生进度，不写回服务器、不自动归属旧账号；Reader 以稳定原楼身份（全局唯一发送时间/发送者/swipeId/contentVersion）与独立只读候选正文版本做恢复校验，原楼内容/swipe 变化时提示并就近定位，历史阅读不被后台同步打断，滚动停顿 600ms 及离页/后台落盘；聊天页新增最近阅读入口区分继续阅读与显式最新回复。schema v5→v6 建空表，v6→v5 保留原五表数据可回滚。真机、真实 L3、性能/省电未验；详见 M3 第 66 节。

> M3/Issue #7 第二阶段本地书签（2026-12-27，v1.103.0+108，主机 L1/L2）：SQLite schema v7 新增独立 bookmarks 表，按规范化服务器身份 + 已认证账号 + 角色 + 聊天隔离，只存本地派生原楼引用（发送时间/发送者/swipeId/contentVersion）与只读候选正文 version，不改服务器聊天。Reader 当前楼操作面板可加入/移除书签；顶栏书签按钮打开“我的书签”bottom sheet 列当前账号全部书签并按原聊天/原楼只读跳转或移除（无独立 `/bookmarks` 路由）；`/chat?...&bookmark=<id>` 深链参数传给 Reader；未登录访问受保护路由先重定向 `/login`，登录后回 `/chats`，不记忆目标。跳转前确认原楼身份稳定且匹配，抵达前后再次核对；原楼编辑、移动、swipe 变化、删除、重复时间戳或账号/角色/聊天作用域不符时提示而不跳错楼、不声称找回。schema v6→v7 只建空表与索引，v7→v6 保留旧表/数据可回滚，旧账号不自动归属。真机、真实 SillyTavern+st-remote L3、2000 楼性能/省电未验；详见 M3 第 67 节。

> M3/Issue #7 第二阶段纠偏（2026-12-27，v1.104.0+109，主机 L1/L2）：修复失效书签不回退旧续读位置、有效书签被旧续读/缓存同步拉走、程序化锚点在持续同步下不断重置 600ms 保存防抖导致书签定位/首次打开不落盘。Reader 读取书签时同时加载同账号本聊天 saved progress，仅在书签确认无法定位时回退并保留合并提示；有效书签 `_routeBookmarkApplied/_restoreApplied` 优先且当轮 `return` 不进入 latest/saved 分支。`_onVisiblePositionsChanged` 仅用户真正滚动才调度保存，`_bookmarkNavigationPending` 在滚动动画期间保持书签为显式锚点，动画完成/用户拖动/点最新后清除。入口勘误：没有 `/bookmarks` 独立页或 `bookmarkId` 参数；实现为 Reader 顶栏“我的书签”bottom sheet、同聊天只读定位、跨聊天 `Navigator.push` 或 `/chat?...&bookmark=<id>`；未登录保护路由重定向 `/login`，登录后回 `/chats`，不记忆目标。旧码 fail-first 与三轮 raw 见 docs/performance/raw/v1104-*；app 394×3、protocol 19/client 40/render 124 各×3、analyze 0、format 156 files 0 changed，提交 `c5f6d63`，CI 52121140159 success，实际 SHA post VALIDATION OK。真机、真实杀进程/通知/真实酒馆 L3、2000 楼性能与省电未验，Issue #1/#2/#7 仍 OPEN，M0.5/M1.5/M2/M3 门禁不变。详见 M3 第 68 节。

> M3/Issue #7 第二阶段沉浸阅读与单手可达（2026-12-27，v1.105.0+110，主机 L1/L2）：Reader 在消息可用时允许进入沉浸态，`Scaffold.appBar` 置空且顶部使用 `SafeArea`，底部不再常驻完整编辑区，而以五项紧凑单手栏承接输入、跳转到楼层、回到最新、正文标签与退出；输入按需展开并在 post-frame 请求焦点，收起/切换沉浸/离页释放焦点并恢复键盘 inset 布局。沉浸态仅改变布局可达性，不改变 `_sendStatus` 的状态语义（保留单行省略与 Tooltip 完整文案）、离在线/错误横幅、确认框、发送与待核对恢复链路、楼层管理、标签或书签逻辑。`PopScope(canPop: !immersive)` 保证系统返回先退出沉浸，退出后 AppBar 原入口恢复。320/390dp、200% 字体、深浅色与键盘 inset 的合成 Widget 回归通过；真机输入法、手势、帧率/PSS/省电与实际插件 L3 未验收。不改协议/DTO/SQLite schema v7/服务器数据。证据见 M3 §69。

> M3/Issue #7 第二阶段切账号不继承沉浸态与输入焦点（2026-12-27，v1.106.0+111，主机 L1/L2）：阅读页的沉浸态、按需输入展开态与焦点属于当前协调器/账号视图，不得跨账号复用。`ReaderPage._bindCoordinator` 在完成旧账号续读落盘、草稿 flush 与账号快照隔离后，丢弃旧展示数据的同时重置 `_immersive`、`_immersiveComposer` 并释放 `_inputFocus`；切换后的首帧与后续新正文到达都使用新账号的普通 AppBar 和完整输入区，不继承旧账号的隐藏顶栏、紧凑单手栏或键盘焦点。原有 `_bindCoordinator` 对 `_messages`、错误、书签/续读与页面路由数据的清理及既有恢复链路不变，不修改协议、DTO、SQLite schema v7、服务器写路径、依赖锁或电脑原生生成/生图模型。合成两账号 snapshot 的真实切账号 Widget 回归覆盖旧码失败与新码通过，沉浸 4 项×3 轮、关联 34 项、全量 app 398×3、protocol 19×3、client 40×3、render 124×3、analyze 0、format 157 files 0 changed、lock 无差异；Windows 与 Ubuntu CI 与实际提交 SHA 推送后复验通过。真机/模拟器、真实 IME、真实酒馆 L3 与真机帧率/PSS/省电未验收。证据见 M3 §70。

> M3/Issue #7 第二阶段书签完整性（2026-12-28，v1.108.0+113，主机 L1/L2）：Reader 的书签面板只是本地派生视图，不能把路由缓存当成数据库真源。跨聊天书签在别的 Reader 路由删除后，`didPopNext` 与每次 `_openBookmarks` 都按当前同账号 repo 重新读取，列表和楼层菜单标记随之更新；书签打开时若解析器要求使用服务器当前/初始候选（`viewedSwipe:null`），必须清除本页此前留下的只读候选覆盖，有明确候选才写入 `_swipeView`，避免界面与续读进度继续沿用错误版本。`StRepository.saveBookmark` 仅接受规范化后与仓库已认证服务器相同的 baseUrl（尾斜杠按 `SillyTavernClient.normalizeBaseUrl` 等价），其他服务器或账号一律 `BOOKMARK_SCOPE_MISMATCH`，绝不静默改归属当前仓库。仍无 `/bookmarks` 独立路由、不写服务器、不改 schema v7。

> M3/Issue #7 第二阶段书签并发读取代次守卫（2026-12-28，v1.109.0+114，主机 L1/L2）：Reader 的书签内存列表是本地库的派生视图，允许多个查询来源并发时，只允许最新发起的读取结果写回 `_bookmarks`。`_bookmarksLoadSeq` 覆盖首次加载、返回阅读器重载、打开面板重载、保存/删除后重载及切账号/重置，旧查询无论成功或异常都不得覆盖更新的列表、书签菜单或跨路由状态。书签仍是本地 SQLite 派生数据，不上传服务器、不改变聊天快照与任务回执双通道、不改协议/DTO/schema v7/依赖锁。合成路由返回、延迟列表读取与真实本地库删除的 Widget 回归先旧码失败后新码通过；真机输入法/手势/性能与真实酒馆 L3 未验收。证据见 M3 §72。

> M3/Issue #7 第一阶段续读即时更新（2026-12-28，v1.110.0+115，主机 L1/L2）：“最近阅读”是当前账号本地库的派生视图，不是阅读器页面生命周期的附属缓存。Reader 离页时由 `dispose` 触发异步落盘，保存完成可能晚于页面卸载，因此不能只在 `mounted` 时失效 `recentReadingProgressProvider`；`ReaderPage` 捕获根 `ProviderContainer`，在保存成功后始终失效该 provider，已挂载的对话页自动按当前仓库（规范化服务器 + 已认证账号）重读，不跨账号复用旧数据、不要求手动刷新、不向服务器写任何状态。回归使用真实 `ChatsPage` 路由进入、真实 `ReaderPage` 与 SQLite FFI，覆盖 600ms 防抖未到期即返回的时序；pre 与推送后实际提交 `96119666a33bb9c48acb757fd324479579bb6b83` 全量三轮通过，CI `52151656966` success。仅主机 L1/L2，真机与真实酒馆 L3 待验，详见 [M3 第 73 节](performance/M3.md)。
> M3/Issue #7 第二阶段同聊天书签滚动定位期间到达在线快照（2026-12-28，v1.111.0+116，主机 L1/L2）：书签导航是一次显式目标定位，它区别于用户滚动产生的可见位置。Reader 现在在打开书签后保留本次导航书签引用直至动画完成（或用户拖动、跳最新、显式楼层跳转、目标失效、滚动未挂载），动画期间到达的新快照必须以书签原楼而非滚动中间帧作为锚点，并按新快照的稳定原楼身份重新解析下标；目标被删除/变化/重复时清除 pending 并提示，不跳错楼也不保存中间位置。用户明确导航后 `_restoreApplied=true`，晚到的旧续读记录不再覆盖本次目标；停止 600ms 后保存稳定视口前楼与相对锚点，零服务器写请求。真实 Widget 回归覆盖前楼插入导致目标 30→31 与在途快照打断；书签 11×3、app 403×3、三包19/40/124×3、analyze 0、format 157 files 0 changed、lock 无差异，提交 `554f813`，CI `52159275969` success。仅主机 L1/L2；真机、真实酒馆 L3、2000 楼性能/省电仍未验收，详见 M3 §74。

> M3/Issue #7 第一阶段显式“最新回复”/深链定位后的用户滚动接管（2026-12-28，v1.112.0+117，主机 L1/L2）：阅读位置以用户可见的真实滚动意图为准。显式“最新回复”、focusFloor、恢复锚点和书签跳转属于一次性目标，不能覆盖用户随后主动拖动；ReaderPage 将显式目标与自动恢复分离，并在首次在线快照/迟到缓存合并时检查是否已有用户滚动。用户接管后，异步恢复只允许更新数据与锚点映射，不得把位置拉回旧楼，也不得把中间帧写入阅读进度；未主动滚动时仍保留原有自动定位与恢复行为。此为本地派生状态与阅读体验修复，不改协议、DTO、SQLite schema v7 或服务端真源。旧码 3 路 Widget 失败记录与完整 raw 见 M3 §75；代码提交 `e0f1d2a`，CI `52165657091` 成功；真机、真实酒馆 L3、2000 楼性能与省电未验收，Issue #7 仍 OPEN，回滚 `git revert e0f1d2a`。

> M2.2 同步网络安全代次与精确回执身份（2026-12-28，v1.113.0+118，主机 L1/L2）：网络可用性以最新观察到的事实为准。`SyncCoordinator` 的启动探测是异步且可能乱序的，网络变化事件到达时递增 `_networkGeneration`，`_refreshNetwork()` 结果只有在其启动代次仍是最新且协调器未释放时才可调用 `_handleNetwork`，迟到旧在线/离线结果不得覆盖较新事件、也不触发错误的后台 observe 或假离线提示。任务回执则必须匹配本地待定请求身份：`StRepository.resolvePending` 对任何动作的 recovery-status 精确回执都要求 `job.id == requestId` 且 `job.action == 请求动作`，错配不能把任务判为完成、清掉未知占用或允许新写入，只能继续保持待人工核对；id 与 action 均一致的 edit 等回执仍按原规则推进。此约束只改内存同步状态/回执归并，不改变服务器数据、协议、DTO、SQLite schema、任务与快照双通道、依赖或电脑原生生成/生图模型。

> M2.2 待定任务回执单调性与迟到核对隔离（2026-12-28，v1.114.0+119，主机 L1/L2）：任务回执只能向更明确的终态推进，不能被迟到的旧观察或旧手动核对降级。`StRepository.resolvePending` 对已有服务器终态的任务保留终态，不因迟到的 epoch 重置/插件版本变化改为 unknown；`QUEUE_RESET`/`VERSION_MISMATCH` 的 unknown 是阻断结论，旧作用域 observe 不可将其复活为 sent，必须经用户明确解除占用。合并回执按 `updated` 与终态单调性校验，旧 observe/精确回执不得把 `done` 降回 `claimed`/`replied` 或回退时间戳，同期仍允许补齐缺失的真实终态。`SyncCoordinator.trackPending` 的 `ifCurrentRequestId` 仅允许操作发起时那条待办回写，电脑页 `_reconcilePending`/`_acknowledgePending` 不再用迟到结果覆盖新登记的待办；当前没有已登记任务时保留手动核对未加载待办的兼容路径。本地 SQLite 仍只是待定请求/回执派生缓存，不改服务器聊天、协议、DTO 或 schema v7；真实酒馆 L3、真机后台/网络切换与性能验收仍未完成。
> M3 楼层操作异步等待后的原楼身份复核（2026-12-28，v1.115.0+120，主机 L1/L2）：楼层长按动作以 `_openFloorActions` 等待前的 `ChatMessage` 为操作对象，等待补全书签或完整消息窗口后必须按当前消息重新定位并核对原楼身份（下标/发送时间/发送者/swipeId/正文/名字/extraType）；原楼移位、删除或变化时提示拒绝，不得将“加入书签/移除书签”、编辑、删除、重生成、标签或复制施加到相邻楼。旧码前插快照触发错位菜单的 Widget 回归 fail-first 后通过，书签 12×3、全量 app 419×3、三包 19/40/124×3、analyze 0、format 158、lock 无 diff，提交 `2214550`，CI `52182361966` success，实际 SHA post 通过。仅主机 L1/L2；真机/真实酒馆 L3/2000 楼性能与省电未验收，不改协议/DTO/schema v7/依赖，详见 M3 第 76 节。

> M2.2 待定任务终态回执不可被 recovery 异常改写成 unknown（2026-12-28，v1.116.0+121，主机 L1/L2）：已确认的服务器终态是单调的。`resolvePending` 在 epoch/版本、recovery 抛出 `QUEUE_RESET`、旧插件 send 不支持精确查询（`REQUEST_CONFLICT`）、send 精确查询无任务、精确回执 requestId/action 错配时，如果本地已保存 job 处于终态，必须原样保留该终态结果，不得写入 `unknown`、不得丢失 job/updated/error 证据，也不得重新阻塞新写入；未终态任务仍需人工核对、绝不自动重发。旧码 `QUEUE_RESET` 分支真实 DB/入口测试 fail-first 后修复，新码 7×3、全量 app 420×3、pre/post 实际 SHA 与 CI `52187374638` 通过，两次 pre 脚本/格式失败记录保留；仅主机 L1/L2，真机与真实酒馆 L3 未验收，不改协议/DTO/schema v7/依赖，详见 M3 第 77 节。
> M2.2 待定列表加载必须让位于用户写入（2026-12-28，v1.117.0+122，主机 L1/L2）：待定任务的内存状态以较新的用户操作为准。`SyncCoordinator.trackPending` 每次接受登记或人工解除占用（`acknowledged`）都推进会话 `pendingRevision`；`_ensurePendingLoaded` 的数据库读取是带修订号快照的异步操作，返回时若已发生 `trackPending`，必须丢弃旧列表，不得把用户刚解除占用、已落库 acknowledged 的待定任务重新塞回内存并发射非空 `SyncPendingEvent` 或重新保活；加载失败也只能在期间无人写入时清 `pendingLoaded`，让后续重试。旧码真实 DB/延迟仓库/真实 coordinator 入口复现，修复后目标 3 轮与全量 app 421×3 通过，提交 `8973169`、pre/post 实际 SHA 与 CI `52190009944` 均通过；仅主机 L1/L2，真机与真实酒馆 L3 未验收，不改协议/DTO/schema v7/依赖，详见 M3 第 78 节。
> M2.2 阅读器进入聊天即恢复协调器已有待定任务（2026-12-28，v1.118.0+123，主机 L1/L2）：任务占用状态属于同目标的同步协调器，不因页面切换而丢失。`ReaderPage._bindCoordinator` 在重置本地账号/页面状态、订阅事件后，从 `pendingFor(target)` 恢复未 acknowledged 的待定请求及单行状态文案，使 `_guardUnresolvedPending` 在电脑页或通知入口已登记任务时拒绝重复发送；后续终态/unknown 更新仍只来自协调器事件与现有用户解除核对入口。本地 SQLite 仍只是缓存；不改协议、DTO、schema v7 或服务器聊天，真机与真实酒馆 L3 未验收，详见 M3 第 79 节。

> M1.5/Issue #9 R3 未展开 dialog 隐藏正文（2026-12-29，v1.129.0+134，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 仅保留带 `open` 属性的 `<dialog>` 后代正文并移除标签；未展开对话框（无 `open`，含 `open="false"` 的布尔属性语义）整棵后代子树隐藏，嵌套同名/未闭合/自闭合/`hidden` 与内联隐藏优先级保持；`rendererVersion` 升 `m1.13.0` 使旧派生缓存和 FNV 金样更新，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁和生成路径不变。旧码 unit `+11 -2`、真实 `ReaderPage` Widget `+0 -1` fail-first 保留；新码隐藏 unit 13×3、真实 Widget 1×3、pre/post 全量 protocol 24×3、client 40×3、render 184×3、app 432×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机微基准 cold 493.7→487.0ms（-1.4%）、window misses 375.9→370.1ms（-1.5%）、long body 10.0→9.7ms（-3.0%，JIT 噪声内）。代码提交 `d70cadde523e92dff06e8f1123f6270c8244e9ab`，CI `52384979300` Ubuntu/Windows success，实际 SHA post 全量通过；Issue #9 仍 OPEN，真机/真实酒馆 L3、性能与省电未验收，详见 M3 第 88 节。

> M1.5/Issue #9 R3 非 void 自闭合隐藏容器与 raw-text 边界（2026-12-29，v1.130.0+135，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 只在 HTML void 元素上认可自闭合斜杠；`<div/>`、`<details/>`、`<dialog/>`、`<script/>`、`<style/>` 等非 void 或外来内容开始标签按浏览器规则继续寻找结束标签，不会在 `/>` 处提前结束外层隐藏。`_rawTextBounds` 独立扫描 raw-text 元素，隐藏容器内字面 `</textarea>`/`</style>` 不误闭合外层隐藏。`rendererVersion` 升 `m1.14.0` 使旧派生缓存与 FNV 金样更新，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁与生成路径不变。旧码 unit `+14 -4` 与真实 `ReaderPage` Widget `+0 -1` fail-first 保留；新码隐藏 unit 18×3、真实 Widget 1×3、pre/post 全量 protocol 24×3、client 40×3、render 189×3、app 433×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机微基准 cold 487.0→486.1ms、window misses 370.1→368.7ms、long body 9.7→9.7ms（JIT 噪声内）。代码提交 `4e7506d5bc1eb1611282b20136379583520451cd`，CI `52394931904` Ubuntu/Windows success，post 全量通过；Issue #9 仍 OPEN，真机/真实酒馆 L3、性能与省电未验收，详见 M3 第 89 节。

> M1.5/Issue #9 R3 浏览器隐藏原始文本与 fallback 容器正文不泄漏（2026-12-29，v1.131.0+136，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 将浏览器不显示的 `noembed`/`noframes` 原始文本容器与 `datalist`、`progress`、`meter`、`fencedframe`、`rp` fallback 容器及后代整段移除，保留后续可见兄弟；原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁和生成路径不变。`rendererVersion` 升 `m1.15.0` 使旧派生缓存和 FNV 金样更新。旧码 unit `+18 -2`/`+18 -4`、真实 ReaderPage Widget `+0 -1` fail-first 保留；新码隐藏 unit 22×3、真实 Widget 1×3、pre/post 全量 protocol 24×3、client 40×3、render 193×3、app 434×3、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机微基准 cold 486.1→491.2ms、window misses 368.7→383.0ms、long body 9.7→9.9ms（JIT/调度波动内，非真机）。代码提交 `fbdb983f2126170e0ea9e8fdb3e26be66806221d`，CI `52402054735` Ubuntu/Windows success，post 全量通过；Issue #9 仍 OPEN，真机/真实酒馆 L3、性能与省电未验收，详见 M3 第 90 节。

> M1.5/Issue #9 R3 块级 content-visibility:hidden 隐藏正文（2026-12-29，v1.132.0+137，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 对可建立布局包含的块级/显式块布局元素应用 `content-visibility:hidden` 隐藏后代，纯 inline、`display:inline`、`display:contents`、`auto` 保持可见，`!important` 声明优先级保持；`rendererVersion` 升 `m1.16.0` 使旧派生缓存失效，FNV 金样 `7fecce6e09d2897f`/`ee96c1dfd517d980` 更新，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁与生成路径不变。旧码 unit `+22 -1`（`v1132-old-sanitizer-failfirst-2026-12-29.txt`）与真实 ReaderPage Widget `+0 -1`（`v1132-old-reader-failfirst-2026-12-29.txt`）fail-first 保留；新码目标 render 38×3、ReaderPage Widget 1×3，pre/post 全量 protocol 24×3、client 40×3、render 194×3、app 435×3、runner 17×3，四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；主机三轮微基准中位 cold 491.2→484.8ms（-1.3%）、window misses 383.0→374.0ms（-2.3%）、long body 9.9→9.9ms（0%，JIT 噪声内，非真机）。代码提交 `57e6eea44efbbcf807af0e804a287dd9227cd637`，CI `52408098980` Ubuntu/Windows success，post 全量通过；Issue #9 保持 OPEN，M0.5/M1.5/M2/M3 阶段门禁不变，回滚 `git revert 57e6eea`，详见 M3 第 91 节与 `docs/performance/raw/v1132-*`。

> M1.5/Issue #9 R3 content-visibility hidden 标准块级标签补全（2026-12-29，v1.133.0+138，主机 L1/L2；真机与真实酒馆 L3 未验收）：Chrome 探针 `v1133-browser-blocktags-probe` 显示 `menu`/`dir`/`center`/`hgroup`/`legend`/`search` 默认块级且 `content-visibility:hidden` 生效，旧清洗器会泄漏其正文；补入 `_contentVisibilityBlockTags`，rendererVersion 升 `m1.17.0`，FNV 金样 `934b33ac6f9df8e6`/`322e3e89c9f8dab7`。旧码 fail-first `+0 -1`（`v1133-old-failfirst-2026-12-29.txt`），新码目标 render×3、真实 ReaderPage Widget×3、pre 全量 protocol 24×3、client 40×3、render 195×3、app 435×3、runner 17、analyze 0、format 通过。代码提交 174ff2814ac110f1a18a9f177206b674040cf5ac，post 全量单次通过、CI 首轮 format 失败后以 ed07258 修正，52413275642 success；未跑 Android 真机/真实 ST L3/性能门禁，回滚 revert 待填，详见 M3 第 92 节与 `docs/performance/raw/v1133-*`。

> M1.5/Issue #9 R3 visibility:hidden 下显式 visible 后代保真（2026-12-29，v1.134.0+139，主机 L1/L2；真机与真实酒馆 L3 未验收）：浏览器中 `visibility:hidden/collapse` 的继承可被后代 `visibility:visible` 覆盖，旧清洗器整棵跳过造成可见内容丢失。已实现无继承隐藏的可见子树恢复并保持 `display:none`/`content-visibility`/`hidden` 优先；rendererVersion 升 `m1.18.0`，FNV 金样 `f191662fd8eed55d`/`07a08d408b1a4cfe`。旧码 fail-first `+0 -1`（`v1134-old-failfirst-2026-12-29.txt`），目标 render×3、真实 ReaderPage Widget×3（`v1134-target-3rounds-2026-12-29.txt`），pre 全量单轮 protocol 24、client 40、render 196、app 435、analyze 0、format 166 files 0 changed（`v1134-validation-pre-2026-12-29.txt`）。代码提交 `704b191b390f6ff4efd3d11a0162a84b97b38fc6`，post 全量单轮通过（v1134-validation-post-704b191-2026-12-29.txt），CI 52415317003 success；未跑 Android 真机/真实 ST L3/性能门禁，回滚 revert 704b191，详见 M3 第 93 节与 `docs/performance/raw/v1134-*`。

> M1.5/Issue #9 R3 hidden 属性被显式 display 覆盖（2026-12-29，v1.135.0+140，主机 L1/L2；真机与真实酒馆 L3 未验收）：浏览器 `hidden` 属性对应 UA `display:none`，但作者显式 `display` 可覆盖、`hidden="until-found"` 需显式 `content-visibility` 恢复；`html_sanitizer.dart` 现按探针语义判断，`display:none`/未知 display 仍隐藏，`visibility`/`content-visibility` 覆盖链保持；`rendererVersion` 升 `m1.19.0`，FNV 金样 `8aa4e843a6fd11e4` / `0942bb7808ce1ded`，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁与生成路径不变。旧码 unit `+25 -2`、真实 ReaderPage Widget fail-first；新码隐藏 unit 27×3、Widget×3、pre/post 全量 protocol 24×3、client 40×3、render 198×3、app 436、runner 17×3、四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；同机同轮 HEAD 基线 cold 549.1→558.2ms（+1.7%）、window misses 416.6→411.9ms（-1.1%）、long_body 10.9→10.5ms（-3.7%，主机噪声内，非真机）。代码提交 `236fafa34b5cb5e34037abe27c49c7a2143ca39a`，CI `52499345216` success，post 全量通过；文档提交 `88813cb`，docs CI `52500966327` success；Issue #9 保持 OPEN，真机/真实酒馆 L3、2000 楼真机性能与省电未验收，详见 M3 第 94 节。

> M1.5/Issue #9 R3 opacity:0 隐藏子树保真（2026-12-29，v1.136.0+141，主机 L1/L2；真机与真实酒馆 L3 未验收）：浏览器 computed opacity 为 0 时整棵子树不可见，旧清洗器忽略 opacity 导致隐藏正文泄漏。
> `html_sanitizer.dart` 已解析数字、百分比、calc/min/max/clamp 常量及 NaN，常量为 0 或负值、NaN 隐藏，infinity 按 clamp 可见，未知名与非法值保持可见；`!important` 级联优先级保持，祖先 opacity:0 不能由子级 opacity:1 恢复，`visibility`/`content-visibility` 交互保持。`rendererVersion` 升 `m1.20.0` 使旧缓存失效，FNV 请求/渲染 key 金样更新为 `16724405275ba4f4` / `0b68a66e4d13acdd`，版本 1.136.0+141，原始 `mes`、服务器聊天、DTO/协议、schema v7、依赖锁、st-remote 与生成路径不变。
> Chrome 探针 `v1136-browser-opacity-probe-2026-12-29.txt`；旧码 fail-first：unit `+27 -2`、真实 `ReaderPage` Widget `+0 -1`（`v1136-old-sanitizer-failfirst-2026-12-29.txt`、`v1136-old-reader-opacity-failfirst-2026-12-29.txt`）；新码隐藏 unit 29×3、Widget 1×3（`v1136-target-3rounds-2026-12-29.txt`），pre/post 全量 protocol 24×3、client 40×3、render 200×3、app 437、runner 17×3，四包 analyze 0、format 166 files 0 changed、tooling 10、version/CI 契约 14 与 lock 无 diff。首跑 pre 因运行期间修改代码导致 format 失败已保留 `v1136-validation-pre-attempt1-format-after-live-edit-2026-12-29.txt`，复跑通过 `v1136-validation-pre-2026-12-29.txt`；post `v1136-validation-post-0864c18-2026-12-29.txt`。
> 主机 2000 楼微基准三轮中位 v1.135→v1.136：cold_all 558.2→484.4ms（-13.2%）、window_misses 411.9→372.9ms（-9.5%）、long_body 10.5→9.7ms（-7.6%），处于主机 JIT/CPU 波动内，非真机结论。代码提交 `0864c1880938fb7e0a8380bd792b798c94c0618f`，CI `52536710168` Ubuntu/Windows success；post 全量通过。Issue #9 保持 OPEN；未跑 Android 真机/模拟器、真实 SillyTavern 1.19 + 插件 L3、2000 楼真机性能/PSS/省电；回滚 `git revert 0864c18`。详见 M3 第 95 节与 `docs/performance/raw/v1136-*`。

> S1/Issue #10 Cloud Runner Flutter/Dart 客户端基础（2026-12-29，v1.137.0+142，主机 L1/L2；真机与真实云部署未验收）：`packages/st_client` 新增纯 Dart `CloudRunnerClient`，覆盖 HTTPS/本机回环 HTTP 与目标/文本/令牌校验、Bearer 鉴权、不跟随重定向、1 MiB 响应上限、超时与受控错误、稳定 `send` 幂等提交/查询/列表与最小安全任务投影；`packages/st_protocol` 补云执行端错误文案。不改 runner 线协议、SQLite schema v7、st-remote、App 生成路径或界面。新增客户端测试 12 项与 Node gateway/journal 跨语言冒烟；pre/post 全量 protocol 24×3、client 52×3、render 200、app 437、runner 17×3、四包 analyze 0、format 168 files 0 changed、tooling 10、version/CI 契约 14 与 lock 无 diff；代码提交 `baa17e4959c50c83a8b6688b7498f416a3a6b6f1`，CI `52547388295` Ubuntu/Windows success；仍缺独立聊天 UI/任务协调器/登录隔离/WebView 兼容/云部署与 Android 真机 G-A，S1 阶段未通过，详见 [S1 记录](performance/S1-v2.0.md)。

> M1.5/Issue #9 R3 同消息简单样式表隐藏保真（2026-12-30，v1.138.0+143，主机 L1/L2；真机与真实酒馆 L3 未验收）：同消息 `<style>` 的简单选择器列表可配合 display/visibility/content-visibility/opacity 隐藏正文；`html_sanitizer.dart` 解析样式表与简单单段选择器，遵循 specificity/顺序/`!important`/内联覆盖与 `visibility:visible` 恢复，复杂选择器、`@media`、`template`/注释/raw-text 不误隐藏，`@import` 跳过后继续，且不输出 style；`display_pipeline.dart` 仅为清洗保留 style token；原始 `mes`、服务器聊天、协议、schema v7、依赖锁与生成路径不变。`rendererVersion` 升 `m1.21.0`，FNV 请求/渲染金样 `a3cf4fde11e8adad` / `866369456fee30ae`。旧码 unit `+1 -3`、真实 ReaderPage Widget `+0 -1` fail-first；新码隐藏 unit 与 hygiene 通过、Widget×3；pre/post 全量 protocol 24×3、client 52×3、render 205×3、app 438×3、runner 17×3、四包 analyze 0、format 168 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；同机配对三轮中位 cold 506.6→518.2ms（+2.3%）、window_misses 375.5→371.3ms（-1.1%，主机噪声内，非真机）。代码提交 `8765ebed86e4a63b8c9204763f318cad2b9a9f05`，CI `52569926566` success，post 全量通过；Issue #9 仍 OPEN，真机/真实酒馆 L3、2000 楼真机性能与省电未验收，详见 M3 第 96 节。


> M1.5/Issue #9 R3 安全内联呈现样式保真（2026-12-30，v1.139.0+144，主机 L1/L2；真机与真实酒馆 L3 未验收）：HTML 静态阅读清洗为允许标签保留受限安全 CSS 呈现样式并输出转义后的 `style` 属性（颜色/背景、边框、字体、对齐、间距与受限尺寸），拒绝 `url()`、`expression()`、`var()`、`env()`、`attr()`、`image-set()`、`javascript:`、引号、分号、尖括号、未知属性及超限值；`details`/`summary` 同样应用，隐藏语义与危险容器移除优先；`rendererVersion` 升 `m1.22.0`，FNV 请求/渲染金样 `b44bff766f298442` / `b7e446b687412cf3`。旧码 unit `+0 -7`、真实 ReaderPage Widget `+0 -1` fail-first；新码新增 unit 7 项通过、render 全量 212×3、真实 Widget 1 项×3，pre/post 全量 protocol 24×3、client 52×3、render 212×3、app 439×3、runner 17×3、四包 analyze 0、format 169 files 0 changed、tooling 10、version/CI 契约与 lock 无 diff；同机基线 worktree 配对三轮中位 cold 490.7→489.2ms（-0.3%）、window_misses 367.5→367.7ms（+0.05%）、long_body 9.9→9.7ms（-2.0%，主机噪声内，非真机）。代码提交 `a796252115660b81aec61665148d5ee617e41266`，CI `52584226821` success，post 全量通过；Issue #9 仍 OPEN，真机/真实酒馆 L3、2000 楼真机性能与省电未验收，详见 M3 第 97 节。

> M1.5/Issue #9 R0 可配置额外隐藏标签（2026-12-30，v1.140.0+145，主机 L1/L2；真机与真实酒馆 L3 未验收）：阅读设置可配置额外隐藏标签，按规范化服务器+已认证账号隔离持久化；解析空白/逗号/顿号/分号并小写去重，允许 `<tag>`，拒绝正文标签、内置隐藏/危险标签、非法或超长值，非法输入不覆盖、空值清除。清洗/投影在保留代码围栏/行内代码/注释/转义等词法边界后移除自定义标签块（嵌套内容、未闭合到结尾、自闭合只移标签、用户消息），显示正则前后都不能重新露出或注入；excludedTags 进入请求/渲染缓存 key，`rendererVersion` 升 `m1.23.0`，FNV 金样 `17e4de39c2f70cf8` / `a6ba1266cd2baa21`，版本 `1.140.0+145`。旧码临时探针 fail-first `+0 -1`（harness typo raw 保留）；新码新增 render 7 项×3、真实设置/ReaderPage Widget 3 项×3，pre/post 全量 protocol 24×3、client 52×3、render 219×3、app 442×3、runner 17×3、四包 analyze 0、format 171 files 0 changed、tooling/CI 契约通过、lock 无 diff；主基准三轮中位 cold 510.2→506.0ms、window_misses 389.0→378.3ms、long_body 10.1→10.0ms（主机噪声内，非真机）。代码 `cc9f1f38efe780fb491df900027987dd843485fb`，CI `52599212898` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电未验收；Issue #9 仍 OPEN；回滚 `git revert cc9f1f3`。详见 M3 第 98 节。

> M1.5/Issue #9 R3 同消息 `<style>` 后代/子代复合选择器隐藏保真（2026-12-30，v1.141.0+146，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 支持后代与子代复合选择器（含多段链与选择器列表），沿祖先链匹配并保留 `!important`、specificity、声明顺序、内联覆盖及 `visibility:visible` 恢复；复杂不支持选择器保守跳过，原始正文/服务器聊天/DTO/schema/生成路径不变。`display_pipeline.dart` rendererVersion `m1.23.0`→`m1.24.0`，FNV 金样 `4013e0851c5cde55` / `fbb4db14c7304f26`；旧码 fail-first unit `+34 -2` 与真实 `ReaderPage` Widget `+0 -1`，隐藏 36 项与真实 Widget 三轮通过，pre/post 全量（protocol 24×3、client 52×3、render 221×3、app 443×3、runner 17×3）与 CI 52609994867 success。

> M1.5/Issue #9 R3 同消息 CSS 属性选择器隐藏保真（2026-12-30，v1.142.0+147，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 解析属性存在/等值/`~=`/`|=`/`^=`/`$=`/`*=` 与 `i`/`s` 大小写标志，处理 HTML 实体解码、属性名大小写、引号内空白与首次属性优先；属性参与 specificity（同 class）、`!important`、内联覆盖、源码顺序与 `visibility:visible` 恢复，隐藏语义不泄漏正文且不输出原始属性，伪类/兄弟组合符仍保守跳过。`display_pipeline.dart` rendererVersion 升 `m1.25.0`，FNV 金样 `02ca80e2609324f2` / `0a6da033031847c3`；旧码 fail-first unit `+36 -3`、真实 ReaderPage Widget `+12 -1`；新码 hidden 40×3、真实 Widget×3，pre/post 全量 protocol 24×3、client 52×3、render 225×3、app 444×3、runner 17×3，四包 analyze 0、format 171 files 0 changed；代码 `eb490ccf12c324bb60ed15b776781de96785ed1c`、CI `52622656594` Ubuntu/Windows success、post 全量通过。原始 `mes`、服务器聊天、协议、schema v7、依赖锁与生成路径不变；Issue #9 仍 OPEN，回滚 `git revert eb490cc`。
> M1.5/Issue #9 R3 同消息选择器列表引号逗号保真（2026-12-30，v1.143.0+148，主机 L1/L2；真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 的 `_splitCssSelectorList` 仅按顶层逗号拆分选择器列表，保留引号/转义/括号内逗号，未闭合或括号不平衡时整条保守跳过；保留列表隐藏、`!important`、specificity、源码顺序、内联覆盖与 `visibility:visible` 恢复语义且不引入 RegExp 热路径构造。`display_pipeline.dart` rendererVersion 升 `m1.26.0`，FNV 金样 `6893028865aa6b7f` / `643e6eb6024b1f80`，版本 `1.143.0+148`。旧码 fail-first unit `+40 -1`、真实 ReaderPage Widget `+0 -1`；新码 hidden 41×3、真实 Widget×3，pre/post 全量 protocol 24×3、client 52×3、render 226×3、app 445×3、runner 17×3，四包 analyze 0、format 171 files 0 changed；代码 `1a06771dba960cb0efbd4b7e7bc83a73bbf7b925`、CI `52631147852` Ubuntu/Windows success、post 全量通过。原始 `mes`、服务器聊天、协议、schema v7、依赖锁与生成路径不变；Issue #9 仍 OPEN，回滚 `git revert 1a06771`。

> M1.5/Issue #9 R3 可见后代不得恢复嵌套硬隐藏子树（2026-12-30，v1.144.0+149，主机 L1/L2，真机/真实酒馆 L3 未验收）：在 `visibility:hidden` 祖先中恢复显式 `visibility:visible` 后代时，`html_sanitizer.dart` 先跳过嵌套的 `display:none`、`hidden` 属性、`opacity:0`、`content-visibility:hidden`、未展开 `dialog` 与 raw-text/foreign 内容，只让继承自 `visibility:hidden` 的分支进入可见恢复；可见兄弟与正常跨标签边界保持。rendererVersion 升至 `m1.27.0` 使旧派生缓存失效，FNV 金样 `f60fece767742294` / `f2a1ba3041341b3d`，原始 `mes`、服务器聊天、DTO/协议、SQLite schema v7、依赖锁和生成路径不变。旧码 fail-first render `+41 -1`、真实 `ReaderPage` Widget `+14 -1`；新码 hidden 42 项×3、真实 Widget 15 项×3、pre/post 全量 protocol 24×3、client 52×3、render 227×3、app 446×3、runner 17 项、四包 analyze 0、format 171 files 0 changed；提交 `7a5a4b9e77e61d7e99933633c1966bde1b9e06a9`，CI `52639565548` Ubuntu/Windows success；真机/真实酒馆 L3 与 2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #9 R3 同消息屏幕媒体查询隐藏保真（2026-12-30，v1.145.0+150，主机 L1/L2，真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 的 `_cssMediaBlockApplies` 仅接受无 feature 的屏幕媒体查询（`screen`/`all`/`only screen`/`not print`/`not speech`、顶层逗号列表、大小写与 `only`），`_parseCssStyleSheetInto` 对有效媒体块递归解析并保持声明顺序，其余带 feature/`and` 或非屏幕查询与未知 @ 规则保守跳过；沿用选择器/级联/`!important`/可见后代恢复及不输出 `<style>` 的既有边界，原始 `mes` 与服务器聊天不变。`rendererVersion` 升至 `m1.28.0` 使旧派生缓存失效，FNV 请求/渲染金样 `6dd88d768cc13101` / `4f47148dbc764f62`。旧码 fail-first unit `+0 -2`、真实 `ReaderPage` Widget `+0 -1`；新码 hidden 44 项×3、真实 Widget×3、pre/post 全量 protocol 24×3、client 52×3、render 229×3、app 447×3、runner 17×3、四包 analyze 0、format 171 files 0 changed；提交 `6fd7f38275ce94f13c0e844f080ac36b1f08ce56`，CI `52648664123` Ubuntu/Windows success；真机/真实酒馆 L3 与 2000 楼真机性能/PSS/省电仍未验收。
> M1.5/Issue #9 R3 同消息逻辑伪类选择器隐藏保真（2026-12-30，v1.146.0+151，主机 L1/L2，真机与真实酒馆 L3 未验收）：`html_sanitizer.dart` 支持 `:is()`/`:where()`/`:not()` 逻辑伪类选择器（嵌套 depth≤8、引号/括号/转义感知选择器列表、`:where` specificity=0、`:is`/`:not` 取最大参数、动态/残缺/复杂不支持伪类保守跳过），沿用祖先栈、级联、`!important`、`visibility:visible` 恢复与不输出 `<style>` 边界，原始 `mes` 与服务器聊天不变；`rendererVersion` 升 `m1.29.0` 使旧派生缓存失效，FNV 请求/渲染金样 `b0fcbc498de88d3e` / `0db9941c46ab56ff`。旧码 fail-first unit `+45 -2`、真实 `ReaderPage` Widget `+0 -1`；Chrome 159 探针通过；新码目标 render 62×3、真实 Widget 17×3、pre/post 全量 protocol 24×3、client 52×3、render 232×3、app 448×3、runner 17、四包 analyze 0、format 171 files 0 changed；提交 `beb2bafc410ab9141e570b30b8a99cdbf7e56ddd`，CI `52737467001` Ubuntu/Windows success；真机/真实酒馆 L3 与 2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #9 R3 同消息兄弟组合符（`+` / `~`）选择器隐藏保真（2026-12-30，v1.147.0+152，主机 L1/L2，真机与真实酒馆 L3 未验收）：同消息 `<style>` 支持相邻 `+` 与通用 `~` 组合符隐藏正文，跨节点只比较元素兄弟、忽略文本/注释/空白，支持与后代/子代、`:is()`/`:where()`/`:not()`、`!important`/内联覆盖/`visibility:visible` 恢复组合，保持不输出 `<style>`；`rendererVersion` 升 `m1.30.0`，FNV 请求/渲染金样 `7251f0ae3a7a6788` / `04f8380861e53411`。旧码 fail-first：hidden 目标 1 项 `+0 -1`、真实 `ReaderPage` Widget `+0 -1`；Chrome 159 探针通过；新码 hidden 48 项、render 233 项、目标 render/Widget 各 ×3、pre/post 全量 protocol 24×3、client 52×3、render 233×3、app 449×3、runner 17、四包 analyze 0、format 171 files 0 changed；提交 `54272923ae40641819aeaf9422043e2f5961ada8`，CI `52782286018` Ubuntu/Windows success；真机/真实酒馆 L3 与 2000 楼真机性能/PSS/省电仍未验收。
> M1.5/Issue #9 R3 同消息结构伪类选择器隐藏保真（2026-12-31，v1.148.0+153，主机 L1/L2，真机/真实酒馆 L3 未验收）：`html_sanitizer.dart` 支持同消息 `<style>` 正向结构伪类 `:first-child`、`:first-of-type`、`:nth-child()`、`:nth-of-type()`（`odd`/`even`/整数/`An+B`；无正则解析，拒绝 `of` 过滤与畸形公式），依赖 `_CssElement` 共享元素兄弟表与下标计算 child/of-type 位置，文本、注释、空白节点不计数，隐藏元素仍占据元素位置；结构伪类 specificity=10，与后代/子代、兄弟组合符、逻辑伪类、属性选择器、`!important`/内联覆盖、`visibility:visible` 恢复组合，不支持的后向/逆向/过滤/动态伪类保守跳过；输出不保留 `<style>`。`rendererVersion` 升 `m1.31.0`，FNV 金样 `94a838d63af60b23` / `3a0122fe5c785524`；原始 `mes`、服务器聊天、DTO/协议、SQLite schema v7、依赖锁和生成路径不变。旧码 fail-first hidden `+49 -1`、真实 `ReaderPage` Widget `+0 -1`；Chrome 159 探针 36 项一致；新码 hidden 50×3、render 235×3、真实 Widget×3、pre/post 全量 protocol 24×3、client 52×3、app 450×3、runner 17、四包 analyze 0、format 171 files 0 changed；提交 `7b758d338a82690e3e1db3f6ad09628f2c18194e`，CI `52795485425` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #9 R3 同消息 CSS 转义选择器隐藏保真（2026-12-31，v1.149.0+154，主机 L1/L2，真机/真实酒馆 L3 未验收）：`html_sanitizer.dart` 新增手写 `_parseCssIdentifier`/`_parseCssEscape`，支持 CSS 标识符、类、ID、属性名/值（引号与无引号）和选择器顶层反斜杠转义：1–6 位十六进制+可选终止空白、单字符/代理对/任意标点 Unicode、字符串续行删除、0/代理/越界码点→U+FFFD；残缺或无效转义返回 null 保守跳过整条规则。`_parseCssSelector` 消费完整转义（十六进制后的终止空白不当作后代组合符）；保持既有 specificity、级联、`!important`/内联覆盖、`visibility:visible` 恢复、`<style>` 不输出与原始 `mes` 不改写。`rendererVersion` 升 `m1.32.0`，FNV 金样 `9cbd3eb1a2effe46` / `95b45d570ada2157`；旧码 fail-first hidden 目标 `+0 -1`、真实 `ReaderPage` Widget `+0 -1`；Chrome 探针 8 项一致；新码 hidden 全套 51 项、目标×3、render 236×3、真实 Widget×3、pre/post protocol 24×3、client 52×3、render 236×3、app 451×3、runner 17、四包 analyze 0、format 171 files 0 changed；提交 `caaf145bebd9cb453d17c8fa771f986ff16d8c03`，CI `52811556773` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #9 R3 同消息 `:nth-child(An+B of S)` 过滤结构伪类隐藏保真（2026-12-31，v1.150.0+155，主机 L1/L2，真机/真实酒馆 L3 未验收）：`html_sanitizer.dart` 的 `_CssPseudoClass` 新增过滤选择器列表；`_parseCssNthChildFormula` 仅在 `nth-child()` 以大小写敏感的小写 `of` 拆分 `An+B` 与完整选择器列表（Chrome 实测大写 `OF` 无效），列表项经现有 `_parseCssSelectorList`/`_parseCssSelector` 复用转义、属性、组合符与逻辑伪类解析且嵌套深度有界；`_cssFilterMatches` 按当前元素与已遍历同级元素匹配过滤列表，`_cssNthChildMatches` 仅当当前元素匹配过滤列表时按匹配过滤列表的前置兄弟数计算位置；结构伪类 specificity = 10 + 过滤列表最大 specificity；`nth-of-type` 过滤、逆向/动态/畸形/空过滤选择器保守跳过；保持 `!important`/内联覆盖/`visibility:visible` 恢复、`<style>` 不输出与原始 `mes` 不改写。`rendererVersion` 升 `m1.33.0`，FNV 金样 `f80686c7b9ab33e9` / `8defc4c265f822ba`；旧码 fail-first hidden `+0 -1`、真实 `ReaderPage` Widget `+0 -1`；Chrome 探针 23 个 marker `mismatches: []`；新码 hidden 52 项、目标×3、render 237×3、真实 Widget×3、pre/post protocol 24×3、client 52×3、render 237×3、app 452×3、runner 17、四包 analyze 0、format 171 files 0 changed；代码提交 `afbc26252b7c1ae32fc6c276990d293b1f335157`，CI `52824788424` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #5 后台渲染 worker 第一阶段（2026-12-31，v1.151.0+156，主机 L1/L2，真机与真实酒馆 L3 未验收）：新增 `app/lib/core/render_worker.dart` 的 `DisplayRenderer`/`SynchronousDisplayRenderer`（仅 `FLUTTER_TEST` 主机别名）/`IsolateDisplayRenderer`，生产 ReaderPage 默认将不可变 `DisplayRequest` 交给持久 isolate；队列有界 32、同 key 去重、1500ms 预算，超时或异常销毁重建，取消/队列满/失败呈现中性状态且不缓存为成功；离页、隐藏标签/显示规则/账号变化失效旧代并丢弃迟到结果，不把原始 `mes` 回退到界面，失败允许重试。`RenderCache` 增补 `lookup` LRU 统计与 `storeComputed` 不覆盖已命中/注入结果。旧同步慢正则探针 5s 超时；新码 worker 5、cache 11、ReaderPage Issue #5 3×3、reader 全量 40、render 239×3、app 460×3、pre/post protocol 24×3/client 52×3/render 239×3/app 460×3、runner 17、analyze 0、format 173 files 0 changed 通过；提交 `0d57840e13a4bf5dca24162bd2c63fa2970d501e`，CI `52841651204` Ubuntu/Windows success。搜索后台化、10000 楼与 Android 真机 2000 楼性能/PSS/省电仍未验收，Issue #5 保持 OPEN；原始 `mes`、服务器聊天、DTO/协议、SQLite schema v7、依赖锁、st-remote 与生成路径不变。
> M1.5/Issue #5 阅读搜索后台 isolate 第二阶段（2026-12-31，v1.152.0+157，主机 L1/L2，真机与真实酒馆 L3 未验收）：ReaderPage 搜索打开时不再在 UI isolate 内同步执行显示投影/正则/匹配，而通过 `app/lib/features/reader/search_worker.dart` 的 `ReaderSearchRequest`/`ReaderSearchExecutor` 提交后台 isolate；`searchReaderMessages` 与可见正文使用同一 `renderDisplay`/`searchMessages` 语义（当前 swipe、正文标签、隐藏标签、显示正则、BBI/HTML 实体、system depth、用户名称“你”）。生产 `IsolateReaderSearchExecutor` 单任务一次查询、10s 超时、取消/新查询递增 generation 并 kill/关闭端口、丢弃迟到结果，`dispose` 拒绝后续；仅 `FLUTTER_TEST` 使用同步测试别名。ReaderPage 在查询/swipe/tag/hidden/regex/深度或消息身份变化时取消旧代，未命中/未完成显示中性加载占位，超时/异常显示“搜索失败，请重试”与 `reader-search-retry`，关闭搜索/切聊天/离页/dispose 清 memo 并取消，不泄漏未清洗正文。旧码无该接口未伪造 fail-first；2000 楼主机探针同步 71–92ms vs isolate 总 68–82ms、事件循环最大间隔 11–12ms（非真机）；`search_worker_test.dart` 7、`reader_search_worker_test.dart` 3 均三轮、reader 40、render 239×3、app 470×3、pre/post protocol 24×3/client 52×3/render 239×3/app 470×3、runner 17、analyze 0、format 176 files 0 changed、tooling 10 通过；提交 `34b68ab06a42c452fa091b2ffc970859b71579c6`，CI `52855499746` Ubuntu/Windows success。搜索去抖/分批、10000 楼和 Android 真机 2000 楼性能/PSS/省电仍未验收，Issue #5 保持 OPEN；无协议/schema/FNV 金样/依赖变化。

> M1.5/Issue #5 搜索输入去抖（2026-12-31，v1.153.0+158，主机 L1/L2，真机/真实酒馆 L3 未验收）：`ReaderPage` 搜索输入增加 180ms 静默期（`_searchDebounceDelay`/`_searchDebounce`）；异步执行器输入变化先 `_clearSearchMemo()` 取消旧 isolate、清空旧结果并保持中性加载骨架，定时器到点后只提交最终查询；`_ensureSearch` 在静默期内不提交中间查询，清空立即取消不发新请求，同步测试适配器保持即时。新增真实 `ReaderPage` Widget 回归覆盖连续输入合并与清空取消；旧码 fail-first、新码目标三轮与全量 pre/post 通过。`search_worker` 执行/取消/隔离边界与显示语义未改；未验收分批流式搜索、真实软键盘输入延迟、Android 帧率/内存/PSS/省电与真实酒馆 L3，Issue #5 仍 OPEN。

> M1.5/Issue #5 异步搜索分批流式（2026-12-31，v1.154.0+159，主机 L1/L2，真机与真实酒馆 L3 未验收）：`app/lib/features/reader/search.dart` 的 `searchMessages` 新增 `batchSize`/`onBatch`（按处理消息数 flush 非空不可变批次，非正 batchSize 报 ArgumentError）；`search_worker.dart` 透传并新增 `ReaderSearchExecutor.search(...,{onBatch})`/`IsolateReaderSearchExecutor` 的 `[0,batch]` 消息，最终 `[1]` 返回完整不可变聚合；`ReaderPage` 在 `_runSearch` 中校验 mounted/generation 后渐进追加 `_searchResults`、保持 incomplete 进度提示，新查询/失败/切页清空部分结果并取消旧代。真实 isolate 300 楼分批 128/128/44、分批校验与真实 ReaderPage 渐进展示/查询切换/失败回退/旧迟到批次丢弃 Widget 回归通过；未做 10000 楼/真机性能与真实酒馆 L3，Issue #5 保持 OPEN。

> M1.5/Issue #9 R3 同消息 `:is()`/`:where()` forgiving 选择器列表隐藏保真（2026-12-31，v1.155.0+160，主机 L1/L2，真机/真实酒馆 L3 未验收）：`html_sanitizer.dart` 使 `:is()`/`:where()` 按 CSS forgiving-selector-list 跳过未知或可解析但无效的参数并继续匹配其余参数；`:not()` 保持 strict，任一参数无效则整条伪类失效；新增 `_cssSelectorListStructureBalanced` 扫描引号/转义/各类括号，结构未闭合或尾随转义时返回空并保守丢弃该规则，避免不完整列表吞并后续规则的未验证隐藏；保留在 `:is()`/`:not()` 内的最大参数 specificity（`:where()` 为 0）、`!important`/内联覆盖、`visibility:visible` 恢复、`<style>` 不输出与原始 `mes` 不改写。`rendererVersion` 升 `m1.34.0`，FNV 金样 `c68b5ebdb62f0624` / `9a42324d93df62ad`；旧码 fail-first hidden 目标 `+0 -1`、真实 `ReaderPage` Widget `+0 -1`；Chrome 探针与 8 个对照结果一致；新码 hidden 目标×3、render 全量 240、真实 Widget×3、pre/post protocol 24×3、client 52×3、render 240×3、app 476×3、runner 17、四包 analyze 0、format 176 files 0 changed；提交 `a30033ecc5603f522fc8bf65cf02200593a71d8d`，CI `52881155570` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电仍未验收。

> M1.5/Issue #9 R3 同消息 `:open` 展开状态伪类隐藏保真（2026-12-31，v1.156.0+161，主机 L1/L2，真机/真实酒馆 L3 未验收）：`html_sanitizer.dart` 的 `_CssPseudoKind` 增加 `openKind`，`_parseCssPseudo` 识别无参 `:open`（`details:open()` 非法返回 null，保守跳过整条规则）；`_compoundSelectorMatches` 仅在元素为 `details`/`dialog` 且存在 `open` 布尔属性时匹配，故 `details:open > .spoiler` 可隐藏正文、`details:not(:open) > .visible` 在展开 details 内保持可见、`.fake:open` 普通元素不误隐藏。保留与逻辑伪类/结构伪类/兄弟组合符/级联 specificity/`!important`/`visibility:visible` 恢复/`<style>` 不输出/原始 `mes` 不改写兼容。Chrome 159 探针 `v1156-browser-probe-2026-12-31.txt` 结果与实现一致；`rendererVersion` 升 `m1.35.0`，FNV 请求/渲染金样 `73564776f2be5dcf` / `d46ad28860a544f0`；旧码 fail-first hidden 目标 `+0 -1`、真实 `ReaderPage` Widget `+0 -1`；新码 hidden 目标×3、hidden 全量 54、render 全量 241、真实 Widget×3、`reader_render_test.dart` 全量 42、pre/post protocol 24×3、client 52×3、render 241×3、app 477×3、runner 17、tooling 10、四包 analyze 0、format 176 files 0 changed；代码 `fb69f90ced0a7e89464743f4ff4a16ade8626e91`，CI `52956232442` Ubuntu/Windows success；真机/真实酒馆 L3、2000 楼真机性能/PSS/省电仍未验收。
