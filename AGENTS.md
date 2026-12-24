# st-go

> SillyTavern 独立手机客户端（Android 首发，Flutter）。入口：`README.md` → `docs/app-design.md`。

## 当前阶段

- 2026-12-24：仓库建立；设计稿 v2.1 已定，代码未开工。
- 下一步：M0.5 性能基准原型（Flutter 工程 + 2000 楼假聊天 + 渲染路线对比）；不达标就按设计稿退路切 Kotlin/Compose。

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

- Flutter 工程尚未创建（机器上还没有 Flutter SDK）；M0 时补构建、测试、基准命令。
