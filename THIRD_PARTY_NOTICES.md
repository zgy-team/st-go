# 第三方许可与来源声明

ST-Go 原创代码及文档采用 [AGPL-3.0-only](LICENSE)。各第三方材料遵循其原始许可证，原有署名、版权与声明不得删除。本文件记录已明确的上游及资源来源，不替代第三方自身的许可证，也不是完整的发行依赖清单。

## 上游互操作与兼容性参考

| 项目 | 作用 | 许可证或来源说明 |
| --- | --- | --- |
| [SillyTavern](https://github.com/SillyTavern/SillyTavern) | 独立的酒馆服务端/桌面宿主；显示语义与接口的兼容性参考 | 基线 1.19.0：[AGPL v3 许可原文](https://github.com/SillyTavern/SillyTavern/blob/1.19.0/LICENSE)。ST-Go 非其官方客户端；使用其本身的代码须遵守上游许可。 |
| [st-remote](https://github.com/zgy-team/st-remote) | 独立的配套遥控插件；跨语言正文标签金样参考 | 插件独立安装与维护。以其仓库自身授权为准，ST-Go 的许可不替代插件的许可。已记录参考版本与提交：[正文标签金样](packages/st_render_assets/test/goldens/st_remote_0_1_23_reader_tags.json)。 |

## 字体与品牌素材

- Inter：Copyright 2020 The Inter Project Authors；原始字体许可为 SIL Open Font License 1.1，许可及署名保留于 [design/brand/Inter-OFL.txt](design/brand/Inter-OFL.txt)。
- Flutter/Dart SDK、Flutter 插件、图标及其他外部依赖各自适用对应版本的许可证。依赖的具体版本以仓库的 `pubspec.yaml`、`pubspec.lock` 及实际发行构建为准。
- [ST-Go 品牌使用规范](design/brand/README.md)用于识别官方项目，不表示对第三方版本的背书，不附加限制 AGPL v3 已授予的软件权利。

## 发行前依赖合规检查

1. 依据对应发行提交及锁文件盘点直接与传递依赖、SDK、原生库、字体和随包资产，核实来源及许可兼容性。
2. 按各自许可证保留版权、许可全文、NOTICE（若适用）和必要署名；确有对应源代码或其他履约要求的组件按其许可处理。
3. 随发行版本提供 ST-Go AGPL v3 许可、实际 APK/平台包所对应的源码及构建说明，并提供用户可访问的第三方许可清单。修改后的网络交互版本须履行 AGPL v3 第 13 条的义务。
4. 记录实际发布包 SHA、源码提交和依赖清单；授权或许可不清楚的内容在解决前不纳入发行。不把本页视为已通过全面合规审计的证明。
