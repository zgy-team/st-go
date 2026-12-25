<div align="center">

# ST-Go

**把酒馆带在身边，把生成留给电脑。**

SillyTavern 独立手机客户端 · Android 优先 · 原生阅读 · 远程控制

![Platform](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)
![Flutter](https://img.shields.io/badge/Flutter-Dart-02569B?logo=flutter&logoColor=white)
![Status](https://img.shields.io/badge/Status-Development-F59E0B)

[功能介绍](#功能介绍) · [快速开始](#快速开始) · [开发路线](#开发路线) · [开发指南](AGENTS.md)

</div>

---

## 关于 ST-Go

ST-Go 面向希望在手机上轻松使用 SillyTavern（酒馆）的用户。手机是遥控器和阅读器，电脑继续负责酒馆原生生成、模型调用和扩展运行。

它不是一个嵌套酒馆网页的浏览器，也不是手机端重新实现一整套酒馆。阅读、聊天管理和遥控交互由 Flutter 原生界面承载；需要执行生成或楼层操作时，通过配套的 [st-remote](https://github.com/zgy-team/st-remote) 插件交给电脑。

```mermaid
flowchart LR
    A["📱 ST-Go<br/>阅读 · 输入 · 遥控"] <-->|HTTPS · 快照与任务回执| B["SillyTavern<br/>st-remote 插件"]
    B <--> C["🖥️ 电脑酒馆<br/>原生生成 · 扩展"]
    C --> D["模型 / 生图服务"]
```

> [!IMPORTANT]
> 当前为开发预览阶段，尚未发布正式稳定版。遥控核心已落码并完成部分主机侧测试，真实 Android、同源配图真机加载、长聊天性能和断线恢复仍需验收。建议使用独立测试账号和非重要聊天，不要直接用于关键数据。

## 功能介绍

### 已实现的开发版功能

| 功能 | 说明 |
| :--- | :--- |
| 📚 角色与聊天 | 登录（登录页安全记忆最近 5 个成功登录的服务器地址，不含账号/密码/Cookie）、角色列表、角色详情、聊天列表和头像加载 |
| 📖 原生阅读 | 全局/角色级正文标签投影（角色覆盖优先、可恢复回落全局，按服务器 + 账号 + 角色隔离）、酒馆显示正则、白名单 HTML/安全 Markdown 原生渲染、超长正文折叠、窗口化渲染缓存、历史快照（v1.13.0+18 补 keyset 分页查询 API，仅主机 L1；阅读器仍全量加载）、本地搜索、楼层定位、只读查看不同回复版本、楼层长按复制当前版本原始正文、同源聊天配图加载/全屏缩放查看/保存/失败重试、离屏取消在途配图下载、设备内存档位缓存（低档 32MiB 图片/80 楼窗口，标准 64MiB/160 楼）、低内存回调清理缓存与全屏降采样、电脑追加新楼时累计「有新内容」提示且不强制跳底（点击定位最新）、断网离线横幅与恢复联网自动完整对账、320dp/200% 字体下操作面板可滚动与弹窗可用（主机侧 L1/L2 通过，真机待验） |
| 🔄 免刷新同步 | 任务与快照双通道：文字完成、电脑主动编辑/追加、迟到图片字段/占位槽与真实配图自动更新；监听设备网络状态，离线暂停空闲轮询并显示离线横幅、保留草稿与待定请求，恢复联网立即 `observe`、用原 `requestId` 对账并强制完整快照刷新（即使聊天版本未变）；保留搜索与草稿（主机侧 L1/L2 通过，真机网络切换待验） |
| 🎮 电脑遥控 | 查询接单状态、发送消息、编辑 / 删除 / 重新生成楼层、同角色聊天切换、柏宝绘手动 tag（助手楼、能力门 + 确认弹窗、不自动重试；主机侧 L1/L2 通过，真实插件待验） |
| 🔐 账号隔离与凭据 | 缓存、草稿、阅读偏好与待定请求按服务器 + 已认证账号隔离；安全存储失败不回退明文，网络层强制 HTTPS |
| 📝 草稿与任务 | 本地草稿、请求先落盘再发送、超时/失联结果核对待定状态，未知结果不重复提交 |
| 🔔 后台与通知 | Android 前台服务、通知入口和聊天深链已接入，实际后台行为待真机验收 |
| 🎨 阅读外观 | 跟随系统 / 浅色 / 深色、字号和行高调整 |
| 📤 聊天导出 | TXT / Markdown / JSON，复制、保存及系统分享；分享前请检查内容 |
| 🧰 诊断 | 连接与本地缓存基础诊断 |

### 下一步重点

- 真实酒馆显示正则金样、复杂卡片保真与可取消的后台 isolate 投影/正则。
- 同源配图与柏宝绘手动 tag 的真实插件/真机验收、Android 真机低内存档探测与缓存表现验证；楼层管理进一步强化（已补本地复制正文）与移动端单手/大字体视觉体验。
- Android 模拟器（Pixel9_API36，非真机）已验证 debug/release 构建、安装与登录页启动，并跑通 2000 楼 fixture 独立 bench（`md`/`mixed` 各 3 轮冷启动：build p50 4.8–5.5ms、raster p50 27.7–31.1ms 受 SwiftShader 软件光栅限制、PSS 158.7–159.6MB）；v1.14.0+19 在 `android/app/build.gradle.kts` 启用 `jniLibs.useLegacyPackaging=true` 压缩 native 库后，同代码同版本 arm64 release split 从 28,474,812 bytes（27.16MiB，未过门禁）受控降到 13,736,572 bytes，终包 v1.14.0+19 为 13,736,552 bytes（13.10MiB，-51.76%），通过 ≤25MiB 体积子门禁；v1.14.0+19 arm64（2019）与 x86_64（4019）release split 均干净安装成功，登录页各 3 次冷启动正常（arm64 3467/3857/3391ms、PSS 190,310KB；x86_64 2148/1250/1195ms、PSS 94,078KB，仅软件模拟器冒烟）、logcat 无 FATAL/MissingPlugin/UnsatisfiedLink，`tooling/check_apk_size.py` 终包各复跑三次通过。最近服务器列表真实登录持久化未在模拟器验收，生产阅读器 2000 楼（DB/图片管线）、耗电、真实网络切换、参考真机 A/B 与真实酒馆 L3 仍需补验，M0.5 阶段门禁未通过。v1.14.0+19 交付提交 `9626a42`，CI `51793394512` 成功，实际 SHA 复跑协议 19/客户端 33/渲染 34/应用 148 通过。
- 将阅读器接入快照窗口分页（`AppDb.loadSnapshotWindow`/`StRepository.cachedChatWindow` keyset 分页 API 已于 v1.13.0+18 落码并完成 L1 回归，阅读器仍全量加载）、把全量消息编码与比较移出 UI isolate、整列表逐楼重建优化、持久化渲染缓存（差量写入已于 v1.2.0+3 落码：`AppDb.saveSnapshot` 事务内按 payload 只 upsert 变化楼层并删除缺失楼）。
- 真实酒馆与 Android 真机上的账号切换、断网恢复、后台通知和耗电验收。
- 多服务器管理（已补登录页最近服务器地址记忆，完整档案切换待做）、复杂设置 Web 入口，以及电脑免开浏览器运行的探索。

## 快速开始

### 运行条件

| 项目 | 当前基线 |
| :--- | :--- |
| 手机 | Android 8.0（API 26）及以上；优先 arm64-v8a |
| 酒馆 | SillyTavern 1.19.0 |
| 电脑插件 | st-remote-poc 0.1.22 |
| 网络 | 手机能够通过 HTTPS 访问酒馆服务 |
| 电脑接单 | 当前仍需保持酒馆页面打开，并启用 st-remote 电脑接单 |

1. 在电脑端运行 SillyTavern，按照 [st-remote 安装说明](https://github.com/zgy-team/st-remote) 安装对应插件。
2. 打开要使用的已保存单人聊天，在插件面板启用电脑接单。
3. 在 ST-Go 输入酒馆 HTTPS 地址与账号登录；如部署使用兼容的站点统一认证，先完成站点认证。
4. 选择角色及聊天，在「电脑」页确认连接状态，然后读取或测试发送。

**下载与安装：** 正式签名 APK 发布后将在 [Releases](https://github.com/zgy-team/st-go/releases) 提供。目前可自行从源码构建测试包，尚无正式发布包。

## 开发路线

| 阶段 | 目标 | 状态 |
| :--- | :--- | :--- |
| M0 | 工程骨架、协议金样、客户端基础 | 已落码 |
| M0.5 | 2000 楼渲染与真机性能基准 | 主机初测；Android 模拟器登录页冒烟与 2000 楼独立 bench（profile，md/mixed 各 3 轮）通过（非真机）；v1.14.0+19 native 库压缩后 arm64 release split 13.10MiB ≤25MiB，体积子门禁通过；真机 A/B、生产阅读器 2000 楼、耗电与真实酒馆 L3 待验 |
| M1 | 登录、角色、聊天、阅读器与缓存 | 已落码；M1.5 全局/角色级正文标签、显示正则、安全渲染、窗口缓存与同源配图主机侧 L1/L2 通过，DB 窗口化、isolate 与真机验收待补 |
| M2 | 遥控、请求恢复、账号隔离与免刷新同步 | 主机侧 L1/L2 通过（M2.1/M2.2，含网络状态监听与断线恢复自动对账）；真实端到端与真机网络切换待验 |
| M3 | 完善阅读、美化、图片及管理体验 | 部分通过（主机侧 L1/L2：手动 tag、同源配图、离屏取消在途配图下载、设备内存档位分级缓存、楼层本地复制正文、内存压力清理、320dp 大字体操作面板修复、登录页最近服务器地址安全记忆）；Android 模拟器 debug/release 构建与登录页启动已补验（非真机）；真机视觉、真机低内存档、真实服务器登录持久化与真实插件待验 |
| M4 | st-host 电脑免人工打开页面 | 规划中 |
| M5 | iOS / 桌面等平台适配 | 按需评估 |

具体功能范围、协议、性能预算及退出条件见 [技术设计](docs/app-design.md)。阶段代码完成不等于发布验收通过。

## 从源码构建

需要 Flutter SDK（仓库当前工具链 3.50.4）、Dart（随 Flutter）、JDK 17 和 Android SDK。Windows / Linux / macOS 可参与开发，实际平台的构建与验收应在对应系统完成。环境搭建及已知版本差异见 [工具链说明](docs/environment.md)。

```bash
git clone https://github.com/zgy-team/st-go.git
cd st-go/app
flutter pub get
flutter analyze
flutter test
flutter run
```

生成 Android 测试包：

```bash
flutter build apk --debug
```

输出路径：`app/build/app/outputs/flutter-apk/app-debug.apk`。测试包不是正式签名发行版。

### 目录

```text
app/                Flutter 应用、页面、Android 宿主
packages/
  st_protocol/      协议模型、楼层身份、状态机与金样
  st_client/        登录、网络与遥控 API
  st_render_assets/ 渲染资源与规则包（建设中）
tooling/            协议金样和性能测试工具
docs/               技术设计、环境与验收记录
```

## 文档与协作

- [AGENTS.md](AGENTS.md)：多平台、多设备协作及工程交付规范。
- [项目设计](docs/app-design.md)：功能地图、客户端架构与阶段计划。
- [迭代开发路线](docs/ITERATION-ROADMAP.md)：当前优先级、修复路径与验收标准。
- [M0.5 性能记录](docs/performance/M0.5.md)：基准方法、实测数据和待完成项。
- [M2 验收记录](docs/performance/M2.md)：遥控实现与测试边界。
- [M2.1 验收记录](docs/performance/M2.1.md)：账号隔离、凭据安全与请求幂等。
- [M2.2 验收记录](docs/performance/M2.2.md)：任务/快照双通道同步、生命周期与主机验收边界。
- [M1.5 验收记录](docs/performance/M1.5.md)：正文标签/显示正则/安全清洗、窗口缓存与主机微基准边界。
- [M3 验收记录](docs/performance/M3.md)：柏宝绘手动 tag、同源聊天配图、失败记录与真机阻塞。
- [Issues](https://github.com/zgy-team/st-go/issues)：反馈问题与建议，建议附平台、版本、复现步骤和脱敏日志。

## 隐私与边界

ST-Go 以酒馆为聊天事实源，本地维护阅读快照与遥控记录。请勿公开会话正文、密码、Cookie 或包含个人信息的诊断文件。当前版本仍处于安全与账号隔离验收阶段。

ST-Go 为独立项目，非 SillyTavern 官方客户端。第三方组件遵循其各自许可证。

---

<div align="center">

**ST-Go · 让手机阅读与电脑生成各司其职。**

</div>
