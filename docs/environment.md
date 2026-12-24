# 本机工具链与镜像（2026-12-24）

> 这台机器（J1900 / 8G）上 Flutter 工具链的实际安装结果与踩坑记录。
> 环境变量写在 `~/.local/st-go-env.sh`（新 shell 需 `. ~/.local/st-go-env.sh`）。

## 版本

| 组件 | 版本 / 位置 |
|---|---|
| Flutter | 3.50.4（stable，`~/.local/flutter`，sha256 与官方 manifest 一致 `42e2c5ae…f468`） |
| Dart | 3.14.4（随 Flutter） |
| Engine | `9cd60c2018612c4602571f959abc20236181c996` |
| JDK | OpenJDK 17（apt `openjdk-17-jdk-headless`） |
| Android SDK | `~/.local/android-sdk`：`platform-tools`、`platforms;android-35`、`platforms;android-36`、`build-tools;35.0.0`、`build-tools;36.0.0` |
| Gradle | 9.5.0（wrapper，走腾讯镜像的 bin 包） |
| AGP / Kotlin | 9.3.1 / 2.4.20（Flutter 模板自带） |

## 镜像（机器直连 Google 系超时，必须走）

- Flutter 发行包：`https://mirrors.cloud.tencent.com/flutter/flutter_infra_release/…`（storage.googleapis.com、storage.flutter-io.cn 根路径超时或 403）。
- Flutter 引擎 Maven：`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`（`download.flutter.io` 路径实测 200）。
- Dart pub：`PUB_HOSTED_URL=https://pub.flutter-io.cn`（pub.dev 直连超时）。
- Gradle 发行包：wrapper 已改 `https://mirrors.cloud.tencent.com/gradle/gradle-9.5.0-bin.zip`（官方源实测 1.5 小时级别）。
- Maven：`~/.gradle/init.d/mirrors.gradle` 把阿里云 google/public/gradle-plugin 放在所有仓库之前。
- Android SDK 包：`SDK_TEST_BASE_URL=https://mirrors.cloud.tencent.com/AndroidSDK/`（dl.google.com 超时）。

## 已知差异（相对设计稿 v2.1）

- 设计稿 §4.2 写 `compile/target 35`。Flutter 3.50 的默认 `compileSdk = 36` 且模板依赖 AGP 9.x，故本仓库定为 **compileSdk 36 / targetSdk 35 / minSdk 26**，写在 `app/android/app/build.gradle.kts`。
- Flutter 3.50 模板的 Material 来自 `material_ui` 包（`package:material_ui/material_ui.dart`），不是老版 `package:flutter/material.dart`。
- `flutter doctor` 的 Android toolchain 检查会在 4.5 分钟超时（它在后台探测 Google 源）；构建本身不受影响，以实际 `flutter build apk` 结果为准。
- Gradle 内存已从模板的 `-Xmx8G` 压到 `-Xmx2g`、workers=2、Kotlin daemon 1g（8G 机器）。
- NDK：Flutter 3.50 的 `flutter.ndkVersion` 是 `28.2.13676358`（r28c）。`sdkmanager --install` 走腾讯镜像报 `Error on ZipFile unknown archive`，改为手动下载 `https://mirrors.cloud.tencent.com/AndroidSDK/android-ndk-r28c-linux.zip`（722MB，`unzip -t` 无错）并解到 `~/.local/android-sdk/ndk/28.2.13676358`。`app/android/app/build.gradle.kts` 里没有保留 `ndkVersion` 行。
- 实测构建：`flutter build apk --debug` 约 500 秒出包（`app/build/app/outputs/flutter-apk/app-debug.apk`，154MB，debug 全 ABI 未裁剪，体积预算 §8.1 看 release）。

## 重建命令

```bash
. ~/.local/st-go-env.sh
cd app && flutter pub get && flutter build apk --debug
cd ../packages/st_protocol && dart test
```
