# I0 基线报告（2026-12-25）

- 基点：`main` `1b4fe87`（协作者 design/brand 提交之后；I0 复现自 `633b448`）
- 平台：Windows 开发主机（Git Bash），非 Android 真机
- 工具链：Flutter 3.50.4 stable（framework `fd84ba6db8`，engine `9cd60c2018`）· Dart 3.14.4 · DevTools 2.61.0
- 性质：L1 单元/金样 + L2 本地 mock HTTP / Widget；**不代表真机或真实酒馆端到端通过**

## 1. 复现的 CI 失败

基线 CI run 51741324637 在格式检查失败，后续测试全部跳过。本地等价命令在 `633b448` 复现：

```text
$ dart format --output=none --set-exit-if-changed packages app/lib app/test
Formatted 70 files (10 changed)
```

需格式化的 10 个文件与 CI 日志一致：`packages/st_client/lib/src/cookie_store.dart`、`packages/st_client/test/{client,gateway,remote}_test.dart`、`packages/st_protocol/lib/src/{errors,models,pending_request}.dart`、`packages/st_protocol/test/models_test.dart`、`app/lib/bench/bench_main.dart`、`app/lib/features/auth/login_page.dart`。

执行 `dart format packages app/lib app/test` 后，`login_page.dart` 暴露一条 `curly_braces_in_flow_control_structures` lint；补齐大括号后 analyze 通过。仅格式/花括号变更，无业务改动。

## 2. 修复后本地实测

| 命令 | 结果 |
|---|---|
| `dart format --output=none --set-exit-if-changed packages app/lib app/test` | Formatted 70 files (0 changed)，exit 0 |
| `cd packages/st_protocol && dart test` | `+12: All tests passed!` |
| `cd packages/st_client && dart test` | `+17: All tests passed!` |
| `cd app && flutter analyze` | `No issues found!` |
| `cd app && flutter test` | `+60: All tests passed!` |

以上在修复提交上连续执行三轮，三轮结果一致（12 / 17 / 0 issues / 60）。

## 3. 环境与后续

- `pub get` 会改写 `app/linux/flutter/generated_plugin_registrant.*` 与 `generated_plugins.cmake`、`app/pubspec.lock`；这些本机生成差异已还原，不进入提交。
- 本机存在 Android SDK/AVD（`Pixel9_API36`），但无 Android 真机；真机性能与 L3 酒馆验收仍为阻塞/未跑。
- 后续独立任务：R01–R03（M2.1）、R04（M2.2）、R05（M1.5）、R06（M0.5 真机）。
