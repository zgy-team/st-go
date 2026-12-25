# st-go

> SillyTavern 独立手机客户端（Android 首发，Flutter）。入口：`README.md` → `docs/app-design.md`。

## 当前阶段

- 2026-12-24：仓库建立；设计稿 v2.1 已定。阶段 0 骨架完成：`app/` Flutter 工程（四栏壳）、`packages/st_protocol` 与 24/11/5 组插件金样测试、`tooling/bench/gen-fixture.mjs` 生成 2000 楼假聊天，`flutter build apk --debug` 实测出包（环境记录在 `docs/environment.md`，NDK 为手动装的 r28c）。
- 下一步：M0.5 性能基准原型（2000 楼假聊天 + Flutter 及原生渲染路线对比）；不达标就按设计稿退路切 Kotlin/Compose。
- M0.5 进展（2026-12-24）：本机 host 初测已出（md/html/mixed 三条路线、arm64 split 16.9MB），见 `docs/performance/M0.5.md`；真机数据/QuickJS/单 WebView 未测，闸门未判定，M1 暂不放行。
- M1 进展（2026-12-24，按主人指示先开 M1，M0.5 欠账记在设计稿 §13 进度记录）：真实路由（登录/对话/角色/角色详情/阅读器/电脑/我的）、登录会话（csrf+cookie，secure storage，桌面回退文件）、sqlite 快照与 kv 缓存、GptMarkdown 阅读器、三种主题；`flutter analyze` 0 问题、`flutter test` 2 项通过；`flutter build apk --release --split-per-abi --target-platform android-arm64` 出包 26.9MB（debug 签名，未上真机）。2026-12-24 修复 release 包缺 INTERNET 权限的「连不上服务器」+ 登录支持 home-auth 站点统一登录（GATEWAY_REQUIRED）。未做：头像图片、搜索、真机实测、M1 验收表。性能欠账未清——M2 前必须补 M0.5 真机基准。

## 结构

| 路径 | 作用 |
|---|---|
| `docs/` | 设计稿（`app-design.md`）、后续的 `performance/` 实测记录 |
| `app/` | Flutter 应用（M0 创建） |
| `packages/` | 纯 Dart 包 `st_protocol` / `st_client` / `st_render_assets`（M0 创建） |

## 约束

- 性能预算（`docs/app-design.md` §8.1）是发布硬门；每个里程碑附实测表，涉及渲染/DB/网络的改动必须带 profile 数字。
- 电脑端契约基线：SillyTavern 1.19.0 + `st-remote-poc` 0.1.22；手机只调 `/api/chats/get` 与插件 `observe` / `enqueue` / `recovery-status`。
- 不改 SillyTavern 核心；不复制 dsh-go 或 SillyTavern 的 AGPL 代码。
- 对外发布前执行 `~/.dsh/scripts/publish-leak-check.sh --strict`。
- 改架构先改 `docs/app-design.md`，再动代码。

## 常用命令

- 先 `. ~/.local/st-go-env.sh`（SDK/JDK/镜像变量都在里面）。
- `cd app && flutter analyze && flutter test`；`flutter build apk --debug`（约 8 分钟，产出 `app/build/app/outputs/flutter-apk/app-debug.apk`）。
- 想预填登录页服务器地址：构建时加 `--dart-define=STGO_DEFAULT_SERVER=https://<your-host>:8443`（公开仓库不写死真实地址；不加则地址栏留空）。
- `cd packages/st_protocol && dart test`；金样由 `node tooling/export-goldens.mjs` 从插件导出。
- 环境与镜像、NDK 手动安装记录：`docs/environment.md`。
