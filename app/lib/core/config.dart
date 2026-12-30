/// 本机打包时用 `--dart-define=STGO_DEFAULT_SERVER=https://<your-host>:8443`
/// 预填服务器地址；公开仓库里不写死真实地址。
const String kDefaultServer = String.fromEnvironment('STGO_DEFAULT_SERVER');

/// 应用版本号，和 pubspec.yaml 的 `version:` 保持一致（改版本时两处一起改）。
const String kAppVersion = '1.153.0+158';
