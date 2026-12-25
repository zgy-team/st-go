# st-go

> SillyTavern 的独立手机客户端（Android 首发）：不加载酒馆页面，直接读聊天、遥控电脑端酒馆。性能优先。

## 当前状态

- 2026-12-24：仓库建立，设计稿 v2.1 定稿；阶段 0 骨架已落地（Flutter 工程 + 三个协议/客户端/资产包 + 金样测试，`flutter build apk --debug` 已出包，环境见 [docs/environment.md](docs/environment.md)）。
- 第一步：M0.5 性能基准原型（Flutter + 原生渲染 / 基准线），过关后进 M0 协议内核与 M1 阅读器。
- 2026-12-24：M0.5 本机 Linux host 初测已出（md/html/mixed 三条路线 + arm64 split 16.9MB），见 [docs/performance/M0.5.md](docs/performance/M0.5.md)；真机数据待补，闸门未判定，M1 暂不放行。
- 电脑端协议提供者仍是 `st-remote` 仓库里的 `st-remote-poc` 插件；基线 SillyTavern 1.19.0 + 插件 0.1.22。

## 设计

- [独立客户端设计 v2.1](docs/app-design.md)：范围、功能地图、技术架构、性能预算（§8）、协议速查、里程碑与验收。
- 文档导航：设计先行，改架构先改设计稿。

## 原则

- **性能是第一约束**：发布硬预算见设计稿 §8.1，实测记录进 `docs/performance/`。
- 酒馆是唯一事实源：手机只查聊天快照，并通过插件 `observe` / `enqueue` / `recovery-status` 下单。
- 电脑端页面目前仍需开着并点「电脑接单」；M4 的 st-host 解决免开页面，本机酒馆仅作 P3 研究。
- 不复制 dsh-go 或 SillyTavern 的 AGPL 代码；只借鉴设计与交互。
