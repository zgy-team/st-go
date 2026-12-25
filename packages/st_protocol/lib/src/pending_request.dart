import 'remote.dart';

/// 待定请求状态（设计稿 §6.2 / §7 `pending_request.state`）。
class PendingRequestState {
  /// 已落库，尚未拿到 enqueue 回复。
  static const queued = 'queued';

  /// enqueue 成功，`job` 有值。
  static const sent = 'sent';

  /// enqueue 明确失败（409/429 等），不自动重试。
  static const failed = 'failed';

  /// 无法确认结果（epoch 变了 / 插件查不到），去电脑核对，不自动重发。
  static const unknown = 'unknown';
}

final RegExp _slashLine = RegExp(r'^[\t ]*/', multiLine: true);

/// 发送前校验，规则对齐插件 `server/st-remote-poc.mjs` 的 send 分支：
/// 非空、≤4000 字、没有一行以 `/` 开头、不含 NUL。
/// 返回 null 表示可以发；否则返回给用户看的中文原因。
String? validateSendText(String text) {
  if (text.trim().isEmpty) return '消息不能为空';
  if (text.length > 4000) return '消息太长了（最多 4000 字）';
  if (text.contains('\u0000')) return '消息里有非法字符';
  if (_slashLine.hasMatch(text.trim())) {
    return '消息不能以 / 开头（会被酒馆当作指令）';
  }
  return null;
}

/// 一条待定请求（本地幂等与恢复记录，设计稿 §7）。
class PendingRequest {
  const PendingRequest({
    required this.requestId,
    required this.target,
    required this.action,
    required this.epoch,
    required this.state,
    this.text = '',
    this.job,
    this.error = '',
    required this.createdAt,
    required this.updatedAt,
  });

  final String requestId;
  final RemoteTarget target;
  final String action;
  final String epoch;
  final String state;
  final String text;
  final RemoteJob? job;

  /// 失败/无法确认时的错误码（插件错误码或本地判定原因）。
  final String error;
  final int createdAt;
  final int updatedAt;

  PendingRequest copyWith({
    String? state,
    RemoteJob? job,
    String? error,
    int? updatedAt,
  }) {
    return PendingRequest(
      requestId: requestId,
      target: target,
      action: action,
      epoch: epoch,
      state: state ?? this.state,
      text: text,
      job: job ?? this.job,
      error: error ?? this.error,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => {
    'requestId': requestId,
    'target': target.toJson(),
    'action': action,
    'epoch': epoch,
    'state': state,
    'text': text,
    'job': job?.toJson(),
    'error': error,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  factory PendingRequest.fromJson(Map<String, Object?> json) {
    final job = json['job'];
    final target = json['target'];
    return PendingRequest(
      requestId: json['requestId'] is String
          ? json['requestId']! as String
          : '',
      target: target is Map
          ? RemoteTarget.fromJson(target.cast<String, Object?>())
          : const RemoteTarget(avatar: '', chat: ''),
      action: json['action'] is String ? json['action']! as String : '',
      epoch: json['epoch'] is String ? json['epoch']! as String : '',
      state: json['state'] is String ? json['state']! as String : '',
      text: json['text'] is String ? json['text']! as String : '',
      job: job is Map ? RemoteJob.fromJson(job.cast<String, Object?>()) : null,
      error: json['error'] is String ? json['error']! as String : '',
      createdAt: json['createdAt'] is int ? json['createdAt']! as int : 0,
      updatedAt: json['updatedAt'] is int ? json['updatedAt']! as int : 0,
    );
  }
}
