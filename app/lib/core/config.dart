/// 本机打包时用 `--dart-define=STGO_DEFAULT_SERVER=https://<your-host>:8443`
/// 预填服务器地址；公开仓库里不写死真实地址。
const String kDefaultServer = String.fromEnvironment('STGO_DEFAULT_SERVER');
