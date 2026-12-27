import 'dart:async';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

import 'app_db.dart';
import 'bookmarks.dart';
import 'reading_progress.dart';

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

  // ---- 本地续读进度（派生数据；绝不写回服务器聊天） ----

  Future<void> saveReadingProgress(ReadingProgress progress) {
    // 调用方从当前仓库捕获分组字段；此处仍以仓库身份为准，拒绝误写到
    // 另一服务器/账号的分区。
    if (progress.baseUrl != baseUrl ||
        progress.account != account ||
        progress.avatar.isEmpty ||
        progress.chat.isEmpty) {
      return Future<void>.error(StateError('READING_PROGRESS_SCOPE_MISMATCH'));
    }
    return db.saveReadingProgress(progress);
  }

  Future<ReadingProgress?> loadReadingProgress(String avatar, String chat) =>
      db.loadReadingProgress(
        baseUrl,
        account,
        avatar,
        normalizeChatName(_stripJsonl(chat)),
      );

  Future<List<ReadingProgress>> listReadingProgress({int limit = 20}) =>
      db.listReadingProgress(baseUrl, account, limit: limit);

  Future<void> deleteReadingProgress(String avatar, String chat) =>
      db.deleteReadingProgress(
        baseUrl,
        account,
        avatar,
        normalizeChatName(_stripJsonl(chat)),
      );

  // ---- 本地楼层书签（只读原楼书签；仅写本机派生库，绝不写服务器） ----

  Future<int> saveBookmark(FloorBookmark bookmark) {
    if (SillyTavernClient.normalizeBaseUrl(bookmark.baseUrl) != baseUrl ||
        bookmark.account != account ||
        bookmark.avatar.isEmpty ||
        bookmark.chat.isEmpty ||
        bookmark.sendDate.trim().isEmpty) {
      return Future<int>.error(StateError('BOOKMARK_SCOPE_MISMATCH'));
    }
    // 尾斜杠已按客户端同规则归一化；落盘仍使用仓库已认证的规范化身份，
    // 其他账号/服务器一律拒绝，不能静默改归当前仓库。
    final canonical = bookmark.copyWith(baseUrl: baseUrl);
    return db.saveBookmark(canonical);
  }

  Future<FloorBookmark?> loadBookmark(int id) =>
      db.loadBookmark(id, baseUrl, account);

  Future<List<FloorBookmark>> listBookmarks({
    String? avatar,
    int limit = 100,
  }) => db.listBookmarks(baseUrl, account, avatar: avatar, limit: limit);

  Future<int> deleteBookmark(int id) => db.deleteBookmark(id, baseUrl, account);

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

  /// 是否还要自动轮询核对：queued / unconfirmed / 非终态 sent。
  ///
  /// unknown、failed 与 acknowledged 已交人工或已有定论，不再自动打网络。
  static bool needsLiveReconcile(PendingRequest p) {
    if (p.state == PendingRequestState.queued ||
        p.state == PendingRequestState.unconfirmed) {
      return true;
    }
    if (p.state != PendingRequestState.sent) return false;
    final job = p.job;
    return job == null || !RemoteJobStates.isTerminal(job.state);
  }

  /// 同一聊天是否还有未定论的本地请求（queued / unconfirmed / unknown /
  /// 非终态 sent）。unknown 虽然不再自动轮询，但确认结果前不能盲目放行新发送。
  static bool blocksNewRequest(PendingRequest p) {
    if (p.state == PendingRequestState.queued ||
        p.state == PendingRequestState.unconfirmed ||
        p.state == PendingRequestState.unknown) {
      return true;
    }
    if (p.state != PendingRequestState.sent) return false;
    final job = p.job;
    return job == null || !RemoteJobStates.isTerminal(job.state);
  }

  /// 用户在电脑端确认结果后解除本地 unknown 阻塞。
  ///
  /// 只改本地状态，不重发、不删除电脑端任务；与核对共用串行队列，若服务端
  /// 已经推进到终态/其它状态则返回当前行，避免旧界面回调覆盖新结果。
  Future<PendingRequest> acknowledgePending(PendingRequest pending) {
    return _serialized(() async {
      final stored = await db.loadPending(baseUrl, account, pending.requestId);
      final current = stored ?? pending;
      if (current.state != PendingRequestState.unknown) return current;
      final updated = current.copyWith(
        state: PendingRequestState.acknowledged,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await db.savePending(baseUrl, account, updated);
      return updated;
    });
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
  /// - epoch 变了 / 插件版本变了 / send 精确查询查不到或旧插件不支持核对 →
  ///   unknown（去电脑核对，不自动重发）
  /// - 找到了任务 → sent + 最新 job
  /// - 非 send 已确认 sent 但 observe.jobs 里没有（只保留最近若干条）→ 保持原样
  /// - 精确回执的 id/action 必须与本地待定请求完全一致；任何动作错配都保持
  ///   unknown，不能把别的任务回执当成本任务已完成并释放新写入
  /// - 已保存终态回执的任务不会因 recovery 异常、查无、旧插件不支持或回执
  ///   错配降级为 unknown；没有确认结果时保持原终态，不释放/篡改结果
  ///
  /// send 先在 observe.jobs 按 requestId 找；列表截断没找到时再调用
  /// recovery-status 精确查询（st-remote 0.1.23+）。旧版 0.1.22 对 send 会回
  /// 409 REQUEST_CONFLICT 或 {job:null}，只能保留 unknown 让人工核对，绝不能
  /// 当作失败或自动重发。
  Future<PendingRequest> resolvePending(
    PendingRequest pending,
    RemoteObserve observe,
  ) {
    return _serialized(() async {
      final stored = await db.loadPending(baseUrl, account, pending.requestId);
      // 用户已在电脑确认结果并解除占用：迟到/并发的旧核对不能把它复活。
      if (stored?.state == PendingRequestState.acknowledged) return stored!;
      final base = stored ?? pending;
      final existingJob = base.job;
      final existingTerminal =
          existingJob != null && RemoteJobStates.isTerminal(existingJob.state);
      if (base.epoch != observe.epoch) {
        // 已拿到服务器终态回执的任务不会因队列重启而失去结果；但尚未终态的
        // 旧任务必须进入人工核对，不能拿新 epoch 的书签回执去猜它。
        if (existingTerminal) return base;
        return _markPendingUnknown(base, 'QUEUE_RESET');
      }
      if (base.serverVersion.isNotEmpty &&
          observe.serverVersion != base.serverVersion) {
        if (existingTerminal) return base;
        return _markPendingUnknown(base, 'VERSION_MISMATCH');
      }
      // 队列代次/插件版本不匹配是已确认的阻断结论，迟到的旧作用域观察不能
      // 把 unknown 改回 sent 并清掉占用；需要用户明确解除占用后重新核对。
      if (base.state == PendingRequestState.unknown &&
          (base.error == 'QUEUE_RESET' || base.error == 'VERSION_MISMATCH')) {
        return base;
      }
      RemoteJob? job;
      if (base.action == RemoteActions.send) {
        for (final j in observe.jobs) {
          if (j.id == base.requestId) {
            job = j;
            break;
          }
        }
      }
      if (job == null) {
        try {
          job = await client.remoteRecoveryStatus(
            target: base.target,
            epoch: observe.epoch,
            requestId: base.requestId,
          );
        } on StException catch (e) {
          if (e.code == 'QUEUE_RESET') {
            if (existingTerminal) return base;
            return _markPendingUnknown(base, 'QUEUE_RESET');
          }
          if (base.action == RemoteActions.send) {
            if (_isRecoveryUnsupported(e)) {
              if (existingTerminal) return base;
              return _markPendingUnknown(base, 'RECOVERY_UNSUPPORTED');
            }
            rethrow;
          }
          if (e.code == 'REQUEST_CONFLICT') {
            if (existingTerminal) return base;
            return _markPendingUnknown(base, e.code);
          }
          rethrow;
        }
      }
      if (job == null) {
        if (base.action == RemoteActions.send) {
          // 服务端明确查无此任务：不能据此断言未执行或按失败放行新请求。
          if (existingTerminal) return base;
          return _markPendingUnknown(base, 'QUEUE_EXPIRED');
        }
        if (base.state == PendingRequestState.sent) return base;
        return _markPendingUnknown(base, 'QUEUE_EXPIRED');
      }
      if (job.id != base.requestId || job.action != base.action) {
        if (existingTerminal) return base;
        return _markPendingUnknown(base, 'RECOVERY_UNSUPPORTED');
      }
      if (existingJob != null) {
        // 迟到/并发的旧 observe 或旧回执只能落后，不能把终态降回处理中，
        // 也不能回退到更早的服务器更新时间。
        if (job.updated < existingJob.updated) return base;
        if (existingTerminal && !RemoteJobStates.isTerminal(job.state)) {
          return base;
        }
      }
      if (base.state == PendingRequestState.sent &&
          base.job?.state == job.state &&
          base.job?.updated == job.updated) {
        return base;
      }
      final updated = base.copyWith(
        state: PendingRequestState.sent,
        job: job,
        error: '',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await db.savePending(baseUrl, account, updated);
      return updated;
    });
  }

  /// 旧版插件可能把 send 的精确核对拒绝为参数/目标冲突，或直接没有该路由。
  /// 只有这几类能力缺失才转人工核对；鉴权、限流、超时、5xx 等仍让调用方重试。
  static bool _isRecoveryUnsupported(StException e) {
    if (e.channel == StChannel.protocol) {
      return e.code == 'REQUEST_CONFLICT' ||
          e.code == 'INVALID_MESSAGE' ||
          e.code == 'VERSION_MISMATCH' ||
          e.code == 'UNSUPPORTED_CHAT';
    }
    if (e.channel == StChannel.network && e.code == 'HTTP') {
      return e.statusCode == 404 || e.statusCode == 405 || e.statusCode == 501;
    }
    return false;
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
