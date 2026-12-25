/// 遥控插件（st-remote-poc）协议模型（设计稿 §12.3，基线插件 0.1.22）。
library;

/// 聊天目标：`{avatar, chat}`，chat 不含 `.jsonl`。
class RemoteTarget {
  const RemoteTarget({required this.avatar, required this.chat});

  final String avatar;
  final String chat;

  Map<String, Object?> toJson() => {'avatar': avatar, 'chat': chat};

  factory RemoteTarget.fromJson(Map<String, Object?> json) => RemoteTarget(
    avatar: json['avatar'] is String ? json['avatar']! as String : '',
    chat: json['chat'] is String ? json['chat']! as String : '',
  );

  @override
  bool operator ==(Object other) =>
      other is RemoteTarget && other.avatar == avatar && other.chat == chat;

  @override
  int get hashCode => Object.hash(avatar, chat);
}

/// 任务状态（设计稿 §12.3；未列出的值保留原文，不猜语义）。
class RemoteJobStates {
  /// 非终态。
  static const queued = 'queued';
  static const claimed = 'claimed';
  static const replied = 'replied';

  /// 终态。
  static const done = 'done';
  static const blocked = 'blocked';
  static const unknown = 'unknown';
  static const textDone = 'text_done';
  static const imageTimeout = 'image_timeout';
  static const noTags = 'no_tags';

  static const terminal = {
    done,
    blocked,
    unknown,
    textDone,
    imageTimeout,
    noTags,
  };

  static bool isTerminal(String state) => terminal.contains(state);

  static bool isActive(String state) =>
      state == queued || state == claimed || state == replied;
}

/// 动作名（设计稿 §12.3）。
class RemoteActions {
  static const send = 'send';
  static const delete = 'delete';
  static const roll = 'roll';
  static const edit = 'edit';
  static const switchChat = 'switch';
  static const tag = 'tag';

  static const all = {send, delete, roll, edit, switchChat, tag};
}

/// 柏宝绘手动 tag 的协议版本；`observe.tagProtocol` 必须逐位一致。
/// 对应 st-remote-poc 0.1.22 `extension/manual-tag.js` 的 `TAG_PROTOCOL`。
const int remoteTagProtocol = 2;

/// 一步状态迁移记录。
class RemoteJobStep {
  const RemoteJobStep({
    required this.state,
    required this.time,
    this.reason = '',
  });

  final String state;
  final int time;
  final String reason;

  Map<String, Object?> toJson() => {
    'state': state,
    'time': time,
    'reason': reason,
  };

  factory RemoteJobStep.fromJson(Map<String, Object?> json) => RemoteJobStep(
    state: _str(json['state']) ?? '',
    time: _int(json['time']) ?? 0,
    reason: _str(json['reason']) ?? '',
  );
}

/// 任务（`safe(job)`：id/action/state/created/updated/reason/steps）。
class RemoteJob {
  const RemoteJob({
    required this.id,
    required this.action,
    required this.state,
    this.created = 0,
    this.updated = 0,
    this.reason = '',
    this.steps = const [],
  });

  final String id;
  final String action;
  final String state;
  final int created;
  final int updated;
  final String reason;
  final List<RemoteJobStep> steps;

  Map<String, Object?> toJson() => {
    'id': id,
    'action': action,
    'state': state,
    'created': created,
    'updated': updated,
    'reason': reason,
    'steps': [for (final s in steps) s.toJson()],
  };

  factory RemoteJob.fromJson(Map<String, Object?> json) => RemoteJob(
    id: _str(json['id']) ?? '',
    action: _str(json['action']) ?? '',
    state: _str(json['state']) ?? '',
    created: _int(json['created']) ?? 0,
    updated: _int(json['updated']) ?? 0,
    reason: _str(json['reason']) ?? '',
    steps: json['steps'] is List
        ? [
            for (final e in json['steps'] as List)
              if (e is Map) RemoteJobStep.fromJson(e.cast<String, Object?>()),
          ]
        : const [],
  );
}

/// `POST /api/plugins/st-remote-poc/observe` 返回（设计稿 §12.3）。
class RemoteObserve {
  const RemoteObserve({
    required this.epoch,
    required this.serverVersion,
    this.recoveryProtocol = 0,
    this.tagProtocol = 0,
    this.tagStatus,
    this.online = false,
    this.workerPresence = 'absent',
    this.ready = false,
    this.canSwitch = false,
    this.workerBlocker = '',
    this.jobs = const [],
    this.chatVersion,
    this.draftScope = '',
    this.readerScope = '',
  });

  final String epoch;
  final String serverVersion;
  final int recoveryProtocol;
  final int tagProtocol;

  /// 断线时为 null；否则是插件给的状态（ready 或 TAG_* 原因）。
  final String? tagStatus;
  final bool online;

  /// fresh | delayed | other-chat | expired | absent。
  final String workerPresence;
  final bool ready;
  final bool canSwitch;

  /// 空串表示没有阻塞；否则为 BUSY 或具体原因。
  final String workerBlocker;
  final List<RemoteJob> jobs;

  /// 目标聊天的版本串（`v1:size:mtime:ctime`）；文件不存在时为 null。
  final String? chatVersion;
  final String draftScope;
  final String readerScope;

  factory RemoteObserve.fromJson(Map<String, Object?> json) => RemoteObserve(
    epoch: _str(json['epoch']) ?? '',
    serverVersion: _str(json['serverVersion']) ?? '',
    recoveryProtocol: _int(json['recoveryProtocol']) ?? 0,
    tagProtocol: _int(json['tagProtocol']) ?? 0,
    tagStatus: _str(json['tagStatus']),
    online: _bool(json['online']),
    workerPresence: _str(json['workerPresence']) ?? 'absent',
    ready: _bool(json['ready']),
    canSwitch: _bool(json['canSwitch']),
    workerBlocker: _str(json['workerBlocker']) ?? '',
    jobs: json['jobs'] is List
        ? [
            for (final e in json['jobs'] as List)
              if (e is Map) RemoteJob.fromJson(e.cast<String, Object?>()),
          ]
        : const [],
    chatVersion: _str(json['chatVersion']),
    draftScope: _str(json['draftScope']) ?? '',
    readerScope: _str(json['readerScope']) ?? '',
  );

  /// 当前该目标是否有活跃任务（queued/claimed/replied）。
  RemoteJob? get activeJob {
    for (final job in jobs) {
      if (RemoteJobStates.isActive(job.state)) return job;
    }
    return null;
  }
}

/// 插件已知错误码（设计稿 §12.3）。[userMessage] 在 errors.dart 里映射中文。
const Set<String> remoteErrorCodes = {
  'WORKER_OFFLINE',
  'WORKER_BUSY',
  'WORKER_NOT_READY',
  'QUEUE_RESET',
  'REQUEST_CONFLICT',
  'INVALID_MESSAGE',
  'SWITCH_TARGET_UNAVAILABLE',
  'TEST_QUEUE_LIMIT',
  'LOGIN_REQUIRED',
  'UNSUPPORTED_CHAT',
  'VERSION_MISMATCH',
  'QUEUE_EXPIRED',
  'RECEIPT_TIMEOUT',
  'TAG_PLUGIN_MISSING',
  'TAG_PLUGIN_VERSION',
  'TAG_PLUGIN_DISABLED',
  'TAG_AUTO_SETTINGS',
  'TAG_FLOOR_NOT_MOUNTED',
  'TAG_PICKER_UNAVAILABLE',
  'TAG_PICKER_CHANGED',
  'TAG_ALREADY_EXISTS',
  'TAG_PENDING',
  'TAG_NO_CHANGE',
  'TAG_NOT_OBSERVED',
  'TAG_SAVED',
};

String? _str(Object? v) => v is String ? v : null;

int? _int(Object? v) => v is int
    ? v
    : v is double
    ? v.toInt()
    : v is String
    ? int.tryParse(v)
    : null;

bool _bool(Object? v) => v == true || v == 'true';
