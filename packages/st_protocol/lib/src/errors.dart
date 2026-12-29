/// 错误来源通道；同一 code 在不同通道语义不同（例如 403 登录失败 vs CSRF 失效）。
enum StChannel { network, protocol, storage }

/// 统一错误：code 用大写蛇形字符串（与设计稿 §12 / 插件错误码同名），
/// 界面用 [userMessage] 显示中文。
class StException implements Exception {
  const StException(this.channel, this.code, {this.statusCode, this.detail});

  final StChannel channel;
  final String code;
  final int? statusCode;

  /// 仅用于日志与诊断，不直接展示正文/凭据。
  final String? detail;

  String get userMessage {
    switch (channel) {
      case StChannel.network:
        switch (code) {
          case 'TIMEOUT':
            return '连接超时，检查网络后再试';
          case 'BAD_CERTIFICATE':
            return '证书不受信任（自签证书需先在设置里信任指纹）';
          case 'NO_ROUTE':
            return '连不上服务器，检查地址和网络';
          case 'OFFLINE':
            return '网络已断开，恢复后会自动同步';
          case 'CANCELED':
            return '请求已取消';
          case 'INSECURE_HTTP':
            return '只允许 HTTPS（localhost 明文仅用于本机调试）';
          case 'REDIRECT_BLOCKED':
            return '服务器要求跳转到其他地址，已阻止以保护登录凭据';
          case 'IMAGE_TOO_LARGE':
            return '配图超过 12 MB 限制，未加载';
          case 'HTTP':
            switch (statusCode) {
              case 401:
              case 403:
                return '登录已失效，请重新登录';
              case 429:
                return '尝试太频繁，等一会儿再试';
              default:
                if ((statusCode ?? 0) >= 500) return '服务器出错了，稍后再试';
                return '请求失败（HTTP ${statusCode ?? '?'}）';
            }
          default:
            return '网络异常，请稍后再试';
        }
      case StChannel.protocol:
        switch (code) {
          case 'INVALID_CREDENTIALS':
            return '账号或密码不对';
          case 'RATE_LIMITED':
            return '登录尝试太频繁，请稍后再试';
          case 'LOGIN_REQUIRED':
            return '需要重新登录';
          case 'SNAPSHOT_UNAVAILABLE':
            return '这个聊天读取不了（可能已被删除或格式不对）';
          case 'BAD_RESPONSE':
            return '服务器返回了看不懂的内容';
          case 'GATEWAY_REQUIRED':
            return '这个地址要先登录站点统一登录页，填站点账号再点登录';
          case 'GATEWAY_INVALID_CREDENTIALS':
            return '站点账号或密码不对';
          case 'GATEWAY_TOTP_REQUIRED':
            return '站点登录要两步验证码，填验证器里的 6 位数';
          case 'GATEWAY_FORBIDDEN':
            return '站点登录被拒（来源不在站点白名单）';
          case 'GATEWAY_BAD_RESPONSE':
            return '站点登录返回了看不懂的内容';
          case 'WORKER_OFFLINE':
            return '电脑页面没接单，先把酒馆页面打开';
          case 'WORKER_BUSY':
            return '电脑正在处理上一条请求，稍等一下';
          case 'WORKER_NOT_READY':
            return '电脑还没就绪，到电脑页看看原因';
          case 'QUEUE_RESET':
            return '电脑端队列已重置，请重新观察后再操作';
          case 'REQUEST_CONFLICT':
            return '这条请求和已有请求冲突，请重新发起';
          case 'INVALID_MESSAGE':
            return '请求内容不合法';
          case 'SWITCH_TARGET_UNAVAILABLE':
            return '目标聊天在电脑上找不到，先刷新列表';
          case 'TEST_QUEUE_LIMIT':
            return '排队的人太多了，稍后再试';
          case 'UNSUPPORTED_CHAT':
            return '这个聊天目标不支持';
          case 'VERSION_MISMATCH':
            return '电脑端插件版本不匹配，请更新插件';
          case 'QUEUE_EXPIRED':
            return '排队超时，请到电脑上核对后再发';
          case 'RECOVERY_UNSUPPORTED':
            return '电脑端无法核对这条请求的结果，请到电脑上确认后再决定是否解除占用';
          case 'RECEIPT_TIMEOUT':
            return '电脑端回执超时，请到电脑上核对结果';
          case 'PENDING_UNRESOLVED':
            return '上一条请求还没有确认结果，请先等待或核对，不要重复发送';
          case 'RUNNER_UNAUTHORIZED':
            return '云执行端令牌无效，请检查令牌设置';
          case 'RUNNER_JOB_NOT_FOUND':
            return '云执行端找不到这条任务，请保留原编号核对';
          case 'TAG_PLUGIN_MISSING':
            return '电脑没有加载柏宝绘，先在电脑启用它';
          case 'TAG_PLUGIN_VERSION':
            return '此功能仅兼容柏宝绘 v0.3.9，请核对电脑版本';
          case 'TAG_PLUGIN_DISABLED':
            return '请先在电脑启用柏宝绘';
          case 'TAG_AUTO_SETTINGS':
            return '请在电脑柏宝绘关闭「自动生成 tag」和「自动生成图片」后再试';
          case 'TAG_FLOOR_NOT_MOUNTED':
            return '电脑还没加载这一楼的原生按钮，请先在电脑翻到该楼';
          case 'TAG_PICKER_UNAVAILABLE':
            return '未确认选段窗口。若电脑随后弹出选段，请取消后重新开启接单';
          case 'TAG_PICKER_CHANGED':
            return '原生选段窗口不是本楼的首次整楼生成，没有点击确认';
          case 'TAG_ALREADY_EXISTS':
            return '这楼已有 tag、不是助手回复，或已编辑；没有覆盖原内容';
          case 'TAG_PENDING':
            return '本楼任务或原生弹窗未结束，请先在电脑核对';
          case 'TAG_NO_CHANGE':
            return '柏宝绘已结束，未写入新 tag，可查看电脑端提示';
          case 'TAG_NOT_OBSERVED':
            return '没检测到已写入的 tag；请在电脑查看柏宝绘结果，不会自动重试';
          case 'TAG_SAVED':
            return '电脑已保存本楼的 tag';
          case 'IMAGE_PATH_BLOCKED':
            return '配图地址不在允许的同源目录内，已拒绝加载';
          case 'IMAGE_INVALID':
            return '服务器返回的不是可显示的图片';
          default:
            return '协议错误：$code';
        }
      case StChannel.storage:
        if (code == 'SECURE_STORAGE_UNAVAILABLE') {
          return '系统安全存储不可用，无法保存登录状态';
        }
        return '本地缓存读写失败：$code';
    }
  }

  @override
  String toString() =>
      'StException(${channel.name}, $code'
      '${statusCode == null ? '' : ', HTTP $statusCode'}'
      '${detail == null ? '' : ', $detail'})';
}
