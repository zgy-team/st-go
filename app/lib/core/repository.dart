import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';

import 'app_db.dart';

/// 数据仓库：网络优先，失败时退回本地缓存（M1 的快照/角色缓存）。
class StRepository {
  StRepository({required this.client, required this.db});

  final SillyTavernClient client;
  final AppDb db;

  String get baseUrl => client.baseUrl;

  static String _stripJsonl(String chat) =>
      chat.endsWith('.jsonl') ? chat.substring(0, chat.length - 6) : chat;

  // ---- 角色 ----

  Future<List<CharacterCard>> _cachedCharacters() async {
    final row = await db.loadKv('chars|$baseUrl');
    final value = row?.value;
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map) CharacterCard.fromJson(item.cast<String, Object?>()),
    ];
  }

  Future<List<CharacterCard>> loadCharacters() async {
    try {
      final list = await client.charactersAll();
      await db.saveKv('chars|$baseUrl', [for (final c in list) c.toJson()]);
      return list;
    } on StException {
      final cached = await _cachedCharacters();
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  // ---- 聊天列表 ----

  Future<List<ChatSummary>> loadCharacterChats(String avatar) async {
    final key = 'chats|$baseUrl|$avatar';
    try {
      final list = await client.characterChats(avatar);
      await db.saveKv(key, [for (final c in list) c.toJson()]);
      return list;
    } on StException {
      final row = await db.loadKv(key);
      final value = row?.value;
      if (value is List) {
        return [
          for (final item in value)
            if (item is Map) ChatSummary.fromJson(item.cast<String, Object?>()),
        ];
      }
      rethrow;
    }
  }

  // ---- 聊天快照（读本地缓存 + 网络刷新） ----

  Future<({List<ChatMessage> messages, int fetchedAt})?> cachedChat(
    String avatar,
    String chat,
  ) {
    return db.loadSnapshot(baseUrl, avatar, _stripJsonl(chat));
  }

  Future<List<ChatMessage>> fetchChat(String avatar, String chat) async {
    final messages = await client.chatGet(avatar: avatar, chat: chat);
    await db.saveSnapshot(baseUrl, avatar, _stripJsonl(chat), messages);
    return messages;
  }

  // ---- 发送：先落库 pending_request 再 enqueue（设计稿 §6.2） ----

  /// 发送一条消息；等价于 [enqueuePending] 的 send 动作（阅读器输入栏用）。
  Future<PendingRequest> sendPending({
    required RemoteTarget target,
    required String text,
    required String epoch,
  }) => enqueuePending(
    target: target,
    action: RemoteActions.send,
    epoch: epoch,
    text: text,
  );

  /// 任意动作入队（send/edit/delete/roll/tag/switch，设计稿 §12.3）。
  ///
  /// requestId 在调 enqueue 之前就写进本地库 `queued`；enqueue 明确失败
  /// （409/429 等）落 `failed` 并保留错误码，绝不自动重发第二条。
  /// 文本与引用按插件 `server/st-remote-poc.mjs` enqueue 分支在本地先校验，
  /// 不合法直接抛 `INVALID_MESSAGE`，不发网络请求。
  Future<PendingRequest> enqueuePending({
    required RemoteTarget target,
    required String action,
    required String epoch,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
  }) async {
    final invalid = _validateActionInput(
      action: action,
      text: text,
      ref: ref,
      destination: destination,
    );
    if (invalid != null) {
      throw StException(StChannel.protocol, 'INVALID_MESSAGE', detail: invalid);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRequest(
      requestId: generateRequestId(),
      target: target,
      action: action,
      epoch: epoch,
      state: PendingRequestState.queued,
      text: text ?? '',
      createdAt: now,
      updatedAt: now,
    );
    await db.savePending(baseUrl, pending);
    try {
      final job = await client.remoteEnqueue(
        target: target,
        epoch: epoch,
        requestId: pending.requestId,
        action: action,
        text: text,
        ref: ref,
        destination: destination,
      );
      final sent = pending.copyWith(
        state: PendingRequestState.sent,
        job: job,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await db.savePending(baseUrl, sent);
      return sent;
    } on StException catch (e) {
      await db.savePending(
        baseUrl,
        pending.copyWith(
          state: PendingRequestState.failed,
          error: e.code,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      rethrow;
    }
  }

  String? _validateActionInput({
    required String action,
    required String? text,
    required FloorRef? ref,
    required RemoteTarget? destination,
  }) {
    switch (action) {
      case RemoteActions.send:
        return validateSendText(text ?? '');
      case RemoteActions.edit:
        final t = text ?? '';
        if (t.length > 20000) return '消息太长了（最多 20000 字）';
        if (t.contains('\u0000')) return '消息里有非法字符';
        if (ref == null) return '缺少楼层引用';
        return null;
      case RemoteActions.switchChat:
        return destination == null ? '缺少要切换到的聊天目标' : null;
      default:
        return ref == null ? '缺少楼层引用' : null;
    }
  }

  /// 用一次 observe 结果核对待定请求（设计稿 §6.2 第 4 步）。
  ///
  /// - epoch 变了 / 插件查不到 → unknown（去电脑核对，不自动重发）
  /// - 找到了任务 → sent + 最新 job
  /// - 已经 sent 但 observe 的 jobs 列表里没有（列表只保留最近 12 条）→ 保持原样
  ///
  /// send 任务不走 recovery-status：插件对 send 会回 409 REQUEST_CONFLICT，
  /// 它的 id 就是 requestId，直接从 observe.jobs 里找。
  Future<PendingRequest> resolvePending(
    PendingRequest pending,
    RemoteObserve observe,
  ) async {
    if (pending.epoch != observe.epoch) {
      return _markPendingUnknown(pending, 'QUEUE_RESET');
    }
    RemoteJob? job;
    if (pending.action == RemoteActions.send) {
      for (final j in observe.jobs) {
        if (j.id == pending.requestId) {
          job = j;
          break;
        }
      }
    } else {
      try {
        job = await client.remoteRecoveryStatus(
          target: pending.target,
          epoch: observe.epoch,
          requestId: pending.requestId,
        );
      } on StException catch (e) {
        if (e.code == 'QUEUE_RESET' || e.code == 'REQUEST_CONFLICT') {
          return _markPendingUnknown(pending, e.code);
        }
        rethrow;
      }
    }
    if (job == null) {
      if (pending.state == PendingRequestState.sent) return pending;
      return _markPendingUnknown(pending, 'QUEUE_EXPIRED');
    }
    if (pending.state == PendingRequestState.sent &&
        pending.job?.state == job.state &&
        pending.job?.updated == job.updated) {
      return pending;
    }
    final updated = pending.copyWith(
      state: PendingRequestState.sent,
      job: job,
      error: '',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await db.savePending(baseUrl, updated);
    return updated;
  }

  Future<PendingRequest> _markPendingUnknown(
    PendingRequest pending,
    String reason,
  ) async {
    final updated = pending.copyWith(
      state: PendingRequestState.unknown,
      error: reason,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await db.savePending(baseUrl, updated);
    return updated;
  }
}
