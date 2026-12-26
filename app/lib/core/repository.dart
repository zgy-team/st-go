import 'dart:async';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

import 'app_db.dart';

/// 数据仓库：网络优先，失败时退回本地缓存。
///
/// 所有本地数据都按 规范化服务器地址 + 已认证账号 [account] 隔离。
class StRepository {
  StRepository({required this.client, required this.db, required this.account})
    : assert(account != '');

  final SillyTavernClient client;
  final AppDb db;
  final String account;

  String get baseUrl => client.baseUrl;

  static String _stripJsonl(String chat) =>
      chat.endsWith('.jsonl') ? chat.substring(0, chat.length - 6) : chat;

  String _charsKey() => 'chars|$baseUrl|$account';
  String _chatsKey(String avatar) => 'chats|$baseUrl|$account|$avatar';
  String _regexConfigKey() => 'regex_config|$baseUrl|$account';

  // ---- 角色 ----

  Future<List<CharacterCard>> _cachedCharacters() async {
    final row = await db.loadKv(_charsKey(), account: account);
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
      await db.saveKv(_charsKey(), [
        for (final c in list) c.toJson(),
      ], account: account);
      return list;
    } on StException {
      final cached = await _cachedCharacters();
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  // ---- 聊天列表 ----

  Future<List<ChatSummary>> loadCharacterChats(String avatar) async {
    final key = _chatsKey(avatar);
    try {
      final list = await client.characterChats(avatar);
      await db.saveKv(key, [
        for (final c in list) c.toJson(),
      ], account: account);
      return list;
    } on StException {
      final row = await db.loadKv(key, account: account);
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
    return db.loadSnapshot(baseUrl, account, avatar, _stripJsonl(chat));
  }

  /// 只读取缓存聊天的一页（最新页或更早页），供窗口化阅读按需加载。
  Future<MessageWindow?> cachedChatWindow(
    String avatar,
    String chat, {
    int? beforeIndex,
    int limit = 80,
  }) {
    return db.loadSnapshotWindow(
      baseUrl,
      account,
      avatar,
      _stripJsonl(chat),
      beforeIndex: beforeIndex,
      limit: limit,
    );
  }

  Future<List<ChatMessage>> fetchChat(String avatar, String chat) async {
    final messages = await client.chatGet(avatar: avatar, chat: chat);
    await db.saveSnapshot(
      baseUrl,
      account,
      avatar,
      _stripJsonl(chat),
      messages,
    );
    return messages;
  }

  // ---- 显示正则配置（只缓存脱敏后的显示规则，不落盘原始设置/API Key） ----

  Future<DisplayRegexConfig> loadDisplayRegexConfig() async {
    try {
      final config = DisplayRegexConfig.fromSettings(
        await client.settingsGet(),
      );
      await db.saveKv(_regexConfigKey(), config.toJson(), account: account);
      return config;
    } on StException {
      final row = await db.loadKv(_regexConfigKey(), account: account);
      final value = row?.value;
      if (value is Map) {
        return DisplayRegexConfig.fromCacheJson(value.cast<String, Object?>());
      }
      rethrow;
    }
  }

  // ---- 草稿（不清除未确认草稿；按账号隔离） ----

  Future<void> saveDraft(String avatar, String chat, String text) =>
      db.saveDraft(baseUrl, account, avatar, _stripJsonl(chat), text);

  Future<({String text, int updatedAt})?> loadDraft(
    String avatar,
    String chat,
  ) => db.loadDraft(baseUrl, account, avatar, _stripJsonl(chat));

  Future<void> deleteDraft(String avatar, String chat) =>
      db.deleteDraft(baseUrl, account, avatar, _stripJsonl(chat));

  // ---- 持久渲染缓存（派生数据；按 requestKey 校验，账号隔离） ----

  /// 写入派生显示结果。`chatKey` 与阅读器的 `DisplayRequest.chatKey` 相同
  /// （`avatar|chat`），`requestKey` 已包含正文、标签、正则、swipe、深度与
  /// 渲染器版本；不是当前输入的旧结果永远不会被误命中。
  Future<void> saveRenderCache(
    String chatKey,
    Map<String, DisplayResult> results,
  ) {
    if (results.isEmpty) return Future<void>.value();
    return db.saveRenderCache(baseUrl, account, chatKey, [
      for (final entry in results.entries)
        RenderCacheRow(
          requestKey: entry.key,
          kind: entry.value.mode.name,
          output: entry.value.text,
          missingBody: entry.value.missingBody,
          cacheKey: entry.value.cacheKey,
        ),
    ]);
  }

  /// 恢复最近使用的渲染结果；未知 kind（未来版本/损坏行）按未命中跳过。
  Future<List<({String requestKey, DisplayResult result})>> loadRenderCache(
    String chatKey, {
    int limit = 300,
  }) async {
    final rows = await db.loadRenderCache(
      baseUrl,
      account,
      chatKey,
      limit: limit,
    );
    return [
      for (final row in rows)
        if (_displayMode(row.kind) case final mode?)
          (
            requestKey: row.requestKey,
            result: DisplayResult(
              text: row.output,
              mode: mode,
              cacheKey: row.cacheKey,
              missingBody: row.missingBody,
            ),
          ),
    ];
  }

  static DisplayRenderMode? _displayMode(String kind) {
    for (final mode in DisplayRenderMode.values) {
      if (mode.name == kind) return mode;
    }
    return null;
  }

  // ---- 待定请求 ----

  Future<void> _pendingTail = Future<void>.value();

  /// 把待定请求的「检查未解决 → 落库 → 发送 → 写回」串行化，避免连点并发时
  /// 两条请求同时通过未解决检查而被重复发起。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _pendingTail;
    _pendingTail = previous.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<List<PendingRequest>> listPendingForTarget(
    String avatar,
    String chat,
  ) => db.listPending(baseUrl, account, avatar, _stripJsonl(chat));

  Future<List<PendingRequest>> listPendingServer({int limit = 50}) =>
      db.listPendingServer(baseUrl, account, limit: limit);

  /// 同一聊天是否还有未定论的本地请求（queued / unconfirmed / 非终态 sent）。
  static bool blocksNewRequest(PendingRequest p) {
    if (p.state == PendingRequestState.queued ||
        p.state == PendingRequestState.unconfirmed) {
      return true;
    }
    if (p.state != PendingRequestState.sent) return false;
    final job = p.job;
    return job == null || !RemoteJobStates.isTerminal(job.state);
  }

  void _ensureNoneBlocking(List<PendingRequest> rows) {
    for (final p in rows) {
      if (blocksNewRequest(p)) {
        throw StException(
          StChannel.protocol,
          'PENDING_UNRESOLVED',
          detail: p.requestId,
        );
      }
    }
  }

  /// 发送一条消息；等价于 [enqueuePending] 的 send 动作（阅读器输入栏用）。
  Future<PendingRequest> sendPending({
    required RemoteTarget target,
    required String text,
    required String epoch,
    String? serverVersion,
  }) => enqueuePending(
    target: target,
    action: RemoteActions.send,
    epoch: epoch,
    text: text,
    serverVersion: serverVersion,
  );

  /// 任意动作入队（send/edit/delete/roll/tag/switch，设计稿 §12.3）。
  ///
  /// - `requestId` 在调 enqueue 之前就写进本地库 `queued`；
  /// - 结果不明（超时/断线/取消/5xx/408/响应损坏）落 `unconfirmed` 并返回，
  ///   绝不自动新建第二条，后续必须用原 requestId 对账；
  /// - 只有明确拒绝（协议错误码、HTTP 4xx）才落 `failed` 并抛出。
  Future<PendingRequest> enqueuePending({
    required RemoteTarget target,
    required String action,
    required String epoch,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
    String? serverVersion,
  }) {
    return _serialized(() async {
      final invalid = _validateActionInput(
        action: action,
        text: text,
        ref: ref,
        destination: destination,
      );
      if (invalid != null) {
        throw StException(
          StChannel.protocol,
          'INVALID_MESSAGE',
          detail: invalid,
        );
      }
      _ensureNoneBlocking(
        await listPendingForTarget(target.avatar, target.chat),
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final pending = PendingRequest(
        requestId: generateRequestId(),
        target: target,
        action: action,
        epoch: epoch,
        state: PendingRequestState.queued,
        text: text ?? '',
        ref: ref,
        destination: destination,
        account: account,
        serverVersion: serverVersion ?? '',
        createdAt: now,
        updatedAt: now,
      );
      await db.savePending(baseUrl, account, pending);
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
          error: '',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await db.savePending(baseUrl, account, sent);
        return sent;
      } on StException catch (e) {
        final updatedAt = DateTime.now().millisecondsSinceEpoch;
        if (_isDefinitiveRejection(e)) {
          final failed = pending.copyWith(
            state: PendingRequestState.failed,
            error: e.code,
            updatedAt: updatedAt,
          );
          await db.savePending(baseUrl, account, failed);
          rethrow;
        }
        // 结果未知：请求可能已在电脑上排队/执行，保留原 requestId 等核对。
        final unconfirmed = pending.copyWith(
          state: PendingRequestState.unconfirmed,
          error: e.code,
          updatedAt: updatedAt,
        );
        await db.savePending(baseUrl, account, unconfirmed);
        return unconfirmed;
      }
    });
  }

  /// 服务端/协议明确拒绝了这次入队，可以确定没有产生任务。
  static bool _isDefinitiveRejection(StException e) {
    if (e.channel == StChannel.protocol) {
      final s = e.statusCode;
      if (s != null && (s >= 500 || s == 408)) {
        // 结果未知的 HTTP 状态即使携带协议错误体，也不能释放阻塞。
        return false;
      }
      // BAD_RESPONSE 可能是「已接单但响应体损坏」，按结果未知处理。
      return e.code != 'BAD_RESPONSE';
    }
    if (e.channel == StChannel.network && e.code == 'HTTP') {
      final s = e.statusCode ?? 0;
      return s >= 400 && s < 500 && s != 408;
    }
    return false;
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
  /// - epoch 变了 / 插件版本变了 / 非 send 查不到 → unknown（去电脑核对，不自动重发）
  /// - 找到了任务 → sent + 最新 job
  /// - 已确认 sent 但 observe.jobs 里没有（只保留最近若干条）→ 保持原样
  ///
  /// send 任务不走 recovery-status：插件对 send 会回 409 REQUEST_CONFLICT，
  /// 它的 id 就是 requestId，直接从 observe.jobs 里找。
  Future<PendingRequest> resolvePending(
    PendingRequest pending,
    RemoteObserve observe,
  ) {
    return _serialized(() async {
      if (pending.epoch != observe.epoch) {
        return _markPendingUnknown(pending, 'QUEUE_RESET');
      }
      if (pending.serverVersion.isNotEmpty &&
          observe.serverVersion != pending.serverVersion) {
        return _markPendingUnknown(pending, 'VERSION_MISMATCH');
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
      await db.savePending(baseUrl, account, updated);
      return updated;
    });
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
    await db.savePending(baseUrl, account, updated);
    return updated;
  }
}
