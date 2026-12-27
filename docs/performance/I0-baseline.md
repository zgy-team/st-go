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

## 4. CI 门禁补强（2026-12-27，v1.99.0+104，Issue #3）

- 原 CI 只在 `test` job 里运行 `st_protocol` 与 `st_client` 的 test 和 app analyze/test/format，`st_render_assets` 测试未运行，三个纯 Dart 包也没有 analyze、版本一致性检查、CI 契约检查或 tooling 单测；render 包内失败会绕过 CI。
- 新增 `tooling/check_version_consistency.py`：校验 `app/pubspec.yaml`、`app/lib/core/config.dart` 版本相等且为 `X.Y.Z+N`，Android `build.gradle.kts` 保留 `flutter.versionCode`/`flutter.versionName` 动态接线，否则失败。新增 `tooling/check_ci_contract.py`：12 条必需 format/analyze/test/version/CI 契约/tooling 测试命令缺少即失败。新增 `tooling/test_tooling_contracts.py` 7 项单测验证版本一致、失配、畸形、Gradle 硬编码及仓库/缺失 render test/缺失 render analyze 的契约。
- 负例证据：修复前 workflow 运行 `check_ci_contract` 输出 7 条缺失（protocol/client/render analyze、render test、version check、CI contract check、tooling tests），`old_contract_errors=7`，见 [raw/v1.99-ci-contract-old-fail-2026-12-27.txt](raw/v1.99-ci-contract-old-fail-2026-12-27.txt)；在 render 包临时加入红探针测试 `expect(1, 2)`，直接运行 `dart test` 返回 `exit=1`、`Some tests failed`（确认该包测试可捕获失败），证据 [raw/v1.99-ci-render-red-probe-2026-12-27.txt](raw/v1.99-ci-render-red-probe-2026-12-27.txt)，探针已删除，未入库。
- 修复后本地与 GitHub CI：版本检查 PASS（`1.99.0+104` matches pubspec/config/Android Gradle wiring），CI 契约 PASS（12 条），tooling `Ran 7 tests` OK；独立运行三包 analyze + test 三轮 `19/40/124`、app analyze + test 三轮 `354`、format 146 files 0 changed、lockfile OK、tracked diff whitespace OK（`core.whitespace=cr-at-eol` 兼容仓库历史 CRLF）。提交 `307ede2cabfd951749dcf63c67d8c9a9b74234c0`（基点 `2f12db8c2a6515cc67e64148335b01c5b1ba05b6`）推送后，GitHub Actions run `52075343842` 的 `test` job 全步骤 success（含 format、`check versions and CI contract`、`analyze packages`、`test packages`、`analyze app`、`test app`），随后在该实际 SHA 上再次全量 `VALIDATION OK v1.99.0+104`；完整日志 [raw/v1.99-validation-pre-2026-12-27.txt](raw/v1.99-validation-pre-2026-12-27.txt)、[raw/v1.99-validation-post-2026-12-27.txt](raw/v1.99-validation-post-2026-12-27.txt)。
- 范围与未跑：仅 CI/工具链/版本与文档，不改业务代码、协议 DTO、DB schema、依赖锁或 st-remote；Windows 本地、Android RC/AAB 构建、真机与真实酒馆 L3、性能/省电仍未跑，Issue #1/#2 OPEN 与 M0.5/M1.5/M2/M3 阶段门禁不变。

## 5. 跨平台 CI 矩阵与锁文件门禁（2026-12-27，v1.101.0+106，Issue #3）

- 原 CI 只在 `ubuntu-latest` 跑一个 `test` job，Windows 构建/测试从未被自动验收；同时 `app/pubspec.lock` 113 处依赖 URL 指向镜像 `https://pub.flutter-io.cn`，新增锁文件检查后会被 `pub get` 改写造成漂移。
- `.github/workflows/ci.yml` 改为 `fail-fast: false` 的 `matrix.os: [ubuntu-latest, windows-latest]`，`runs-on: ${{ matrix.os }}`，`defaults.run.shell: bash`，job 级 `PUB_HOSTED_URL: https://pub.dev`，增加 `actions/setup-python@v5`（Python 3.12），统一 `python tooling/...` 与 `python -m unittest` 调用；全部平台执行四包 `pub get`、版本/CI 契约/tooling 单测、三包 `dart analyze`/`dart test`、app `flutter analyze`/`flutter test`，Linux 才执行 `dart format`（避免 Windows CRLF 差异），并新增 `git diff --exit-code -- '*.lock'` 锁文件门禁。`app/pubspec.lock` 113 处 URL 从镜像统一为 `https://pub.dev`，依赖版本与 sha256 未改。
- `tooling/check_ci_contract.py` 的 REQUIRED 扩为 13 项（跨平台 python 与锁文件门禁）；`tooling/test_tooling_contracts.py` 9 项单测覆盖 Linux/Windows 矩阵、bash、setup-python、`PUB_HOSTED_URL`、Linux-only format 与 lockfile 缺失负例。旧 workflow 在新契约下有 6 项失败（3 条 `python3` 命令、缺 lockfile 检查、缺 Windows 矩阵/统一锁源），raw [raw/v1101-ci-contract-old-fail-2026-12-27.txt](raw/v1101-ci-contract-old-fail-2026-12-27.txt)；新契约 tooling 9×3 通过，raw [raw/v1101-tooling-3x-2026-12-27.txt](raw/v1101-tooling-3x-2026-12-27.txt)。
- 本地 Windows 宿主（Git Bash、Flutter 3.50.4、`PUB_HOSTED_URL=https://pub.dev`）用离线 `pub get` 模拟 CI，三轮：protocol 19×3、client 40×3、render 124×3、app 全量 363×3，四包 analyze 0 issues，tooling 9×3，format 148 files 0 changed，lockfile 与 tracked diff whitespace 检查通过；app 全量单轮耗时 pre 2:16/1:37/1:39、post 1:53/1:31/1:58（仅 Windows 宿主机 CI 时耗参考，不是设备性能验收）。pre/post 原始日志见 [raw/v1101-validation-pre-2026-12-27.txt](raw/v1101-validation-pre-2026-12-27.txt) 与 [raw/v1101-validation-post-2026-12-27.txt](raw/v1101-validation-post-2026-12-27.txt)。
- GitHub Actions 代码提交 `9230eb95894b3cf470cf5f75072a0a69d041101e`（基点 `cb7fd13a861f14ee454f84803f1f22d0ad41b929`），CI run `52085950359`：`test (ubuntu-latest)` 09:09:09Z–09:12:31Z success（16 步全部成功），`test (windows-latest)` 09:09:05Z–09:15:17Z success（按设计跳过 format check，其余步骤成功），完整 JSON [raw/v1101-ci-run-2026-12-27.json](raw/v1101-ci-run-2026-12-27.json)。实际 SHA 推送后本地全量 post 复跑 `VALIDATION OK v1.101.0+106`。
- 范围与未跑：仅 CI/tooling/锁源/版本与文档，不改业务代码、协议 DTO、DB schema、依赖版本或 st-remote；Android RC 签名/AAB/真实升级链、真机性能/省电、真实酒馆 L3 仍未跑，Issue #1/#2 OPEN 与 M0.5/M1.5/M2/M3 阶段门禁不变。