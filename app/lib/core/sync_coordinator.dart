import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:st_protocol/st_protocol.dart';

import 'network_status.dart';
import 'repository.dart';
import 'retry.dart';

/// 同步协调器事件（设计稿 §6.2 / §6.4）。
///
/// 任务核对与聊天快照是两条独立通道：快照版本变化只触发读取与增量合并，
/// 不会停止未完成任务的轮询。
sealed class SyncEvent {
  const SyncEvent(this.target);

  final RemoteTarget target;
}

/// 一次 observe 的结果（成功或失败都会发出，保留上一份 observe 便于界面继续显示）。
class SyncObserveEvent extends SyncEvent {
  const SyncObserveEvent(
    super.target, {
    required this.observe,
    required this.error,
    required this.updatedAt,
  });

  final RemoteObserve? observe;
  final StException? error;
  final int updatedAt;
}

/// 开始拉取某目标的最新聊天快照。
class SyncSnapshotStartEvent extends SyncEvent {
  const SyncSnapshotStartEvent(super.target);
}

/// 最新聊天快照已落盘；只列出真正变化的楼层下标（0 基）。
class SyncSnapshotEvent extends SyncEvent {
  const SyncSnapshotEvent(
    super.target, {
    required this.messages,
    required this.fetchedAt,
    required this.chatVersion,
    required this.addedIndexes,
    required this.updatedIndexes,
    required this.removedIndexes,
  });

  final List<ChatMessage> messages;
  final int fetchedAt;
  final String? chatVersion;
  final List<int> addedIndexes;
  final List<int> updatedIndexes;
  final List<int> removedIndexes;

  bool get changed =>
      addedIndexes.isNotEmpty ||
      updatedIndexes.isNotEmpty ||
      removedIndexes.isNotEmpty;
}

/// 快照拉取失败（保留缓存，观察循环继续，下一拍自动重试）。
class SyncSnapshotErrorEvent extends SyncEvent {
  const SyncSnapshotErrorEvent(super.target, this.error);

  final StException error;
}

/// 待定请求状态更新（发件后、每次核对待定请求、或从库中恢复时发出）。
class SyncPendingEvent extends SyncEvent {
  const SyncPendingEvent(super.target, this.pending);

  final PendingRequest? pending;
}

/// 锁屏后台保活回调：由 provider 适配到 [RemoteKeepAlive]。
class SyncKeepAliveHooks {
  const SyncKeepAliveHooks({
    required this.acquire,
    required this.touch,
    required this.release,
    required this.label,
  });

  final Future<void> Function(String text, {String avatar, String chat})
  acquire;
  final void Function() touch;
  final Future<void> Function() release;
  final String Function(RemoteTarget target) label;
}

/// 账号/服务器作用域内的同步协调器。
///
/// 职责：
/// - 统一管理阅读器与电脑页的 observe 循环（single-flight、链式定时器、退避）；
/// - 任务进入终态/unknown 前持续用原 requestId 核对，不因快照版本变化而停止；
/// - 快照读取单独 single-flight，旧版本响应不入库、不覆盖新版本；
/// - 全局前后台切换：回前台立即刷新；后台只轮询待核对任务并维持前台服务。
class SyncCoordinator {
  SyncCoordinator({
    required this.repo,
    this.keepAlive,
    this.network,
    this.idleInterval = const Duration(seconds: 5),
    this.backgroundInterval = const Duration(seconds: 2),
    this.queuePollInterval = const Duration(seconds: 1),
    this.repliedPollInterval = const Duration(seconds: 2),
  }) {
    _bindNetwork();
  }

  final StRepository repo;
  final SyncKeepAliveHooks? keepAlive;
  final NetworkStatusSource? network;
  final Duration idleInterval;
  final Duration backgroundInterval;
  final Duration queuePollInterval;
  final Duration repliedPollInterval;

  final _events = StreamController<SyncEvent>.broadcast();
  final _onlineEvents = StreamController<bool>.broadcast();
  final Map<RemoteTarget, _Session> _sessions = {};
  StreamSubscription<bool>? _networkSub;
  bool _disposed = false;
  bool _appActive = true;
  bool _online = true;
  // 网络探测与变化事件共用代次：迟到的 current() 不能覆盖更新事件。
  int _networkGeneration = 0;
  RemoteTarget? _keepAliveTarget;

  Stream<SyncEvent> get events => _events.stream;

  /// 网络传输是否可用；离线时暂停定时轮询，恢复后立即完整对账。
  bool get isOnline => _online;

  /// 网络恢复/断开事件（只在实际变化时发送）。
  Stream<bool> get onlineChanges => _onlineEvents.stream;

  bool get appActive => _appActive;

  /// 当前是否还有需要自动轮询核对的任务（供测试/诊断）。
  bool get hasPendingWork => _sessions.values.any(
    (s) => s.pending != null && StRepository.needsLiveReconcile(s.pending!),
  );

  /// 当前有定时器的目标（测试用）。
  Set<RemoteTarget> get scheduledTargets => {
    for (final s in _sessions.values)
      if (s.timer != null) s.target,
  };

  RemoteObserve? latestObserve(RemoteTarget target) =>
      _sessions[target]?.observe;

  StException? latestError(RemoteTarget target) => _sessions[target]?.error;

  PendingRequest? pendingFor(RemoteTarget target) => _sessions[target]?.pending;

  // ---- 页面挂接 ----

  /// 阅读器进入某聊天：立即 observe，并在首次 get 时拉一份最新快照。
  void attachReader(RemoteTarget target) {
    if (_disposed) return;
    for (final s in _sessions.values.toList()) {
      if (s.readerAttached && s.target != target) {
        s.readerAttached = false;
        _invalidateSnapshot(s);
        _afterDetach(s);
      }
    }
    final s = _session(target);
    s.readerAttached = true;
    s.snapshotForce = true;
    _syncKeepAlive();
    _catchUp(s);
  }

  /// 阅读器离开某聊天：不再同步快照；若该聊天还有待核对任务，任务通道继续。
  void detachReader(RemoteTarget target) {
    final s = _sessions[target];
    if (s == null) return;
    s.readerAttached = false;
    _invalidateSnapshot(s);
    _afterDetach(s);
  }

  /// 电脑页观察某目标；null 表示该页被盖住/离开。
  void setStatusTarget(RemoteTarget? target) {
    if (_disposed) return;
    for (final s in _sessions.values.toList()) {
      if (s.statusAttached && s.target != target) {
        s.statusAttached = false;
        _afterDetach(s);
      }
    }
    if (target == null) return;
    final s = _session(target);
    final isNew = !s.statusAttached;
    s.statusAttached = true;
    _syncKeepAlive();
    if (isNew) _catchUp(s);
  }

  /// 全局前后台：回前台立即刷新所有挂接会话；后台只保留待核对任务的轮询。
  void setAppActive(bool active) {
    if (_disposed || _appActive == active) return;
    _appActive = active;
    for (final s in _sessions.values.toList()) {
      if (active && _shouldPoll(s)) {
        s.nextDelay = null;
        _cancelTimer(s);
        if (!s.inFlight) {
          unawaited(_cycle(s));
        } else {
          // 回前台时后台请求仍在飞：不另起定时器，让当前循环结束后立刻补一轮。
          s.refreshQueued = true;
        }
      } else {
        _cancelTimer(s);
        _schedule(s);
      }
    }
  }

  /// 页面入队/发送成功后登记待定请求；任务通道从此独立持续核对直到终态/unknown。
  ///
  /// [ifCurrentRequestId] 用于异步核对/解除占用后的回写：只有协调器当前仍是
  /// 发起操作时的那条任务才允许更新，避免迟到的旧回执覆盖期间新登记的任务。
  /// 当前没有已登记任务时允许写入，以支持电脑页手动核对尚未加载的待办。
  void trackPending(
    PendingRequest pending, {
    RemoteObserve? initialObserve,
    String? ifCurrentRequestId,
  }) {
    if (_disposed) return;
    final s = _session(pending.target);
    if (ifCurrentRequestId != null &&
        s.pending != null &&
        s.pending!.requestId != ifCurrentRequestId) {
      return;
    }
    // 任何页面写入（包括解除占用/人工核对）都晚于进行中的本地待定列表读取；
    // 迟到的旧列表不能覆盖这次写入。
    s.pendingRevision++;
    if (pending.state == PendingRequestState.acknowledged) {
      // 用户已人工解除占用：让读者清掉提示并释放保活，不自动发网络请求。
      s.pending = null;
      s.pendingLoaded = true;
      _emit(SyncPendingEvent(pending.target, null));
      _syncKeepAlive();
      _cleanupIfIdle(s);
      return;
    }
    s.pending = pending;
    s.pendingLoaded = true;
    if (initialObserve != null) {
      if (s.observe == null) {
        s.observe = initialObserve;
        s.observeUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      }
      if (!s.hasSeenVersion) {
        s.hasSeenVersion = true;
        s.seenVersion = initialObserve.chatVersion;
      }
    }
    _emit(SyncPendingEvent(pending.target, pending));
    _syncKeepAlive();
    if (!StRepository.needsLiveReconcile(pending)) {
      _cleanupIfIdle(s);
      return;
    }
    // 第一拍先快问：刚入队的任务不一定已经出现在上一份 observe 里。
    s.nextDelay = queuePollInterval;
    _catchUp(s);
  }

  /// 页面手动刷新/电脑页切换聊天：single-flight 立即 observe；可强制重读快照。
  Future<RemoteObserve?> refreshNow(
    RemoteTarget target, {
    bool forceSnapshot = false,
  }) {
    if (_disposed) return Future.value(null);
    final s = _session(target);
    // 在飞期间加入的等待者必须等到下一轮 observe；不能用当前这轮旧回执
    // 提前完成它（否则手动刷新会把刷新前的结果当成刷新后的结果）。
    final waiter = _ObserveWaiter(s.observeStarted + 1);
    s.waiters.add(waiter);
    s.refreshQueued = true;
    if (forceSnapshot) s.forceSnapshotNext = true;
    if (!s.inFlight) {
      _cancelTimer(s);
      unawaited(_cycle(s));
    }
    return waiter.completer.future;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final networkSub = _networkSub;
    _networkSub = null;
    if (networkSub != null) unawaited(networkSub.cancel());
    for (final s in _sessions.values) {
      s.generation++;
      s.snapshotGeneration++;
      s.snapshotRunId++;
      s.timer?.cancel();
      s.timer = null;
      for (final w in s.waiters) {
        if (!w.completer.isCompleted) w.completer.complete(null);
      }
      s.waiters.clear();
    }
    _sessions.clear();
    _keepAliveTarget = null;
    if (keepAlive != null) unawaited(keepAlive!.release());
    unawaited(_events.close());
    unawaited(_onlineEvents.close());
  }

  // ---- 内部：会话/生命周期 ----

  _Session _session(RemoteTarget target) =>
      _sessions.putIfAbsent(target, () => _Session(target));

  void _bindNetwork() {
    final source = network;
    if (source == null) return;
    _networkSub = source.changes.listen((online) {
      _networkGeneration++;
      _handleNetwork(online);
    }, onError: (Object _) {});
    unawaited(_refreshNetwork());
  }

  Future<void> _refreshNetwork() async {
    final source = network;
    if (source == null) return;
    final generation = ++_networkGeneration;
    bool online;
    try {
      online = await source.current();
    } on Object {
      return;
    }
    if (!_disposed && generation == _networkGeneration) {
      _handleNetwork(online);
    }
  }

  void _handleNetwork(bool online) {
    if (_disposed || _online == online) return;
    _online = online;
    if (!_onlineEvents.isClosed) _onlineEvents.add(online);
    if (!online) {
      for (final s in _sessions.values) {
        _cancelTimer(s);
        if (s.readerAttached || s.statusAttached || _pendingActive(s)) {
          _markOffline(s);
        }
      }
      return;
    }
    // 恢复联网：清掉退避计数，立即重新 observe；阅读器额外强制读一次快照，
    // 即使服务端 chatVersion 未变也完成完整对账（可能错过了一次版本抖动）。
    for (final s in _sessions.values.toList()) {
      s.retryAttempt = 0;
      s.nextDelay = null;
      if (s.readerAttached) s.snapshotForce = true;
      if (!_shouldPoll(s)) continue;
      _cancelTimer(s);
      if (s.inFlight) {
        s.refreshQueued = true;
        s.forceSnapshotNext = true;
      } else {
        unawaited(_cycle(s));
      }
    }
  }

  void _markOffline(_Session s) {
    if (s.error?.channel == StChannel.network && s.error?.code == 'OFFLINE') {
      return;
    }
    _observeFailed(s, const StException(StChannel.network, 'OFFLINE'));
  }

  bool _valid(_Session s, int gen) =>
      !_disposed && s.generation == gen && identical(_sessions[s.target], s);

  bool _pendingActive(_Session s) =>
      s.pending != null && StRepository.needsLiveReconcile(s.pending!);

  void _catchUp(_Session s) {
    if (!_online) {
      _markOffline(s);
      return;
    }
    if (!_shouldPoll(s)) {
      _cancelTimer(s);
      return;
    }
    if (s.inFlight) {
      s.refreshQueued = true;
      return;
    }
    _cancelTimer(s);
    unawaited(_cycle(s));
  }

  void _cancelTimer(_Session s) {
    s.timer?.cancel();
    s.timer = null;
  }

  void _invalidateSnapshot(_Session s) {
    s.snapshotGeneration++;
    s.snapshotRunId++;
    s.snapshotInFlight = false;
    s.snapshotQueued = false;
    s.snapshotForce = false;
    s.forceSnapshotNext = false;
  }

  void _afterDetach(_Session s) {
    _syncKeepAlive();
    if (!s.readerAttached && !s.statusAttached && !_pendingActive(s)) {
      _remove(s);
      return;
    }
    _schedule(s);
  }

  void _cleanupIfIdle(_Session s) {
    if (!s.readerAttached && !s.statusAttached && !_pendingActive(s)) {
      _remove(s);
    }
  }

  void _remove(_Session s) {
    if (identical(_sessions[s.target], s)) _sessions.remove(s.target);
    s.generation++;
    s.snapshotGeneration++;
    s.snapshotRunId++;
    _cancelTimer(s);
    for (final w in s.waiters) {
      if (!w.completer.isCompleted) w.completer.complete(null);
    }
    s.waiters.clear();
    _syncKeepAlive();
  }

  // ---- 内部：observe 循环 ----

  void _schedule(_Session s) {
    if (_disposed || s.timer != null) return;
    if (!identical(_sessions[s.target], s)) return;
    final delay = _nextDelay(s);
    if (delay == null) return;
    final gen = s.generation;
    s.timer = Timer(delay, () {
      s.timer = null;
      if (!_valid(s, gen) || !_shouldPoll(s)) {
        _cleanupIfIdle(s);
        return;
      }
      unawaited(_cycle(s));
    });
  }

  bool _shouldPoll(_Session s) {
    if (_disposed || !_online) return false;
    if (_appActive) {
      return s.readerAttached || s.statusAttached || _pendingActive(s);
    }
    // 后台：只轮询还有 queued/unconfirmed/非终态 sent 的任务，不轮询空闲聊天。
    return _pendingActive(s);
  }

  Duration? _nextDelay(_Session s) {
    if (!_shouldPoll(s)) return null;
    final pending = _pendingActive(s);
    Duration delay;
    if (!_appActive) {
      if (!pending) return null;
      delay = backgroundInterval;
    } else if (pending) {
      delay = _pendingDelay(s.pending!);
    } else {
      delay = idleInterval;
    }
    final override = s.nextDelay;
    s.nextDelay = null;
    if (override != null && override < delay) delay = override;
    final err = s.error;
    if (err != null && err.channel == StChannel.network) {
      final backoff = retryBackoff(s.retryAttempt - 1);
      if (backoff > delay) delay = backoff;
    }
    return delay;
  }

  Duration _pendingDelay(PendingRequest p) {
    if (p.state == PendingRequestState.queued ||
        p.state == PendingRequestState.unconfirmed) {
      return queuePollInterval;
    }
    final state = p.job?.state;
    if (state == RemoteJobStates.queued ||
        state == RemoteJobStates.claimed ||
        state == null) {
      return queuePollInterval;
    }
    if (state == RemoteJobStates.replied) return repliedPollInterval;
    // 非终态但未知状态：按较快节奏核对，直到明确终态/unknown。
    return queuePollInterval;
  }

  Future<void> _cycle(_Session s) async {
    if (_disposed || s.inFlight) return;
    if (!identical(_sessions[s.target], s)) return;
    s.inFlight = true;
    final gen = s.generation;
    try {
      while (true) {
        if (!_valid(s, gen)) break;
        s.refreshQueued = false;
        final force = s.forceSnapshotNext;
        s.forceSnapshotNext = false;
        final observeSeq = ++s.observeStarted;
        final observe = await _observeOnce(s, gen, forceSnapshot: force);
        s.observeFinished = observeSeq;
        _completeWaiters(s, observe);
        if (s.refreshQueued && _valid(s, gen)) {
          continue;
        }
        break;
      }
    } finally {
      s.inFlight = false;
      if (_valid(s, gen)) {
        s.nextDelay = null;
        _schedule(s);
        if (!s.readerAttached &&
            !s.statusAttached &&
            !_pendingActive(s) &&
            s.waiters.isEmpty) {
          _remove(s);
        }
      }
    }
  }

  void _completeWaiters(_Session s, RemoteObserve? result) {
    if (s.waiters.isEmpty) return;
    final remaining = <_ObserveWaiter>[];
    for (final w in s.waiters) {
      if (w.observe <= s.observeFinished) {
        if (!w.completer.isCompleted) w.completer.complete(result);
      } else {
        remaining.add(w);
      }
    }
    s.waiters
      ..clear()
      ..addAll(remaining);
  }

  Future<RemoteObserve?> _observeOnce(
    _Session s,
    int gen, {
    bool forceSnapshot = false,
  }) async {
    // 已知离线时直接结算等待者，不发起注定失败的网络请求；由网络恢复事件
    // 负责下一轮强制对账，避免手动刷新在离线期间长时间悬挂或重复打网络。
    if (!_online) {
      _markOffline(s);
      return null;
    }
    try {
      // 在飞期间页面可能刚登记了一条新请求；旧 observe 不能用来判定新请求过期。
      final pendingAtStart = s.pending?.requestId;
      final observe = await repo.client.remoteObserve(s.target);
      if (!_valid(s, gen)) return null;
      // 请求在飞期间网络已断开：成功回执也不能清掉离线错误或触发对账，
      // 等联网事件恢复后再由立即补跑的一轮 observe 重新确认服务端状态。
      if (!_online) return null;
      final now = DateTime.now().millisecondsSinceEpoch;
      s.observe = observe;
      s.error = null;
      s.observeUpdatedAt = now;
      s.retryAttempt = 0;
      s.nextDelay = null;
      _emit(
        SyncObserveEvent(
          s.target,
          observe: observe,
          error: null,
          updatedAt: now,
        ),
      );
      if (keepAlive != null && _keepAliveTarget != null) keepAlive!.touch();
      await _ensurePendingLoaded(s, gen);
      if (!_valid(s, gen)) return null;
      if (s.pending?.requestId == pendingAtStart) {
        await _resolvePendingIfAny(s, observe, gen);
        if (!_valid(s, gen)) return null;
      }
      final versionChanged =
          !s.hasSeenVersion || s.seenVersion != observe.chatVersion;
      if (versionChanged) {
        s.hasSeenVersion = true;
        s.seenVersion = observe.chatVersion;
      }
      // 手动强制刷新与“版本已变化”可能需要同一份最新快照；在发起读取前
      // 合并两个原因，避免本轮 observe 后再补设 snapshotForce 造成二次拉取。
      if (forceSnapshot) s.snapshotForce = true;
      if (s.readerAttached && (versionChanged || s.snapshotForce)) {
        unawaited(_runSnapshot(s));
      }
      return observe;
    } on StException catch (e) {
      if (!_valid(s, gen)) return null;
      if (!_online) {
        _markOffline(s);
        return null;
      }
      _observeFailed(s, e);
      return null;
    } on Object catch (e) {
      if (!_valid(s, gen)) return null;
      if (!_online) {
        _markOffline(s);
        return null;
      }
      _observeFailed(
        s,
        StException(StChannel.protocol, 'BAD_RESPONSE', detail: '$e'),
      );
      return null;
    }
  }

  void _observeFailed(_Session s, StException e) {
    final now = DateTime.now().millisecondsSinceEpoch;
    s.error = e;
    s.retryAttempt++;
    s.observeUpdatedAt = now;
    _emit(
      SyncObserveEvent(s.target, observe: s.observe, error: e, updatedAt: now),
    );
  }

  Future<void> _ensurePendingLoaded(_Session s, int gen) async {
    if (s.pendingLoaded) return;
    s.pendingLoaded = true;
    final revisionAtStart = s.pendingRevision;
    List<PendingRequest> rows;
    try {
      rows = await repo.listPendingForTarget(s.target.avatar, s.target.chat);
    } on Object {
      if (s.pendingRevision == revisionAtStart) s.pendingLoaded = false;
      return;
    }
    if (!_valid(s, gen)) return;
    // 读取期间页面已经登记新请求或解除占用：以页面这次写入为准。
    if (s.pendingRevision != revisionAtStart) return;
    PendingRequest? active;
    for (final p in rows) {
      if (StRepository.blocksNewRequest(p)) {
        active = p;
        break;
      }
    }
    if (active != null) {
      s.pending = active;
      _emit(SyncPendingEvent(s.target, active));
      _syncKeepAlive();
    }
  }

  Future<void> _resolvePendingIfAny(
    _Session s,
    RemoteObserve observe,
    int gen,
  ) async {
    final p = s.pending;
    if (p == null || !StRepository.needsLiveReconcile(p)) {
      _syncKeepAlive();
      return;
    }
    // 作用域保险：不把别的账号的请求发到当前服务器核对。
    if (p.account.isNotEmpty && p.account != repo.account) {
      s.pending = null;
      _emit(SyncPendingEvent(s.target, null));
      _syncKeepAlive();
      return;
    }
    final PendingRequest resolved;
    try {
      resolved = await repo.resolvePending(p, observe);
    } on StException {
      // 核对本身超时/断网/5xx：保留原待定请求，下一轮继续用原 ID 核对；
      // 不能把观察到的聊天数据或快照当作失败回执。
      _syncKeepAlive();
      return;
    }
    if (!_valid(s, gen)) return;
    if (s.pending?.requestId != p.requestId) return;
    final oldJob = p.job;
    final newJob = resolved.job;
    final wasTerminal =
        oldJob != null && RemoteJobStates.isTerminal(oldJob.state);
    final isTerminal =
        newJob != null && RemoteJobStates.isTerminal(newJob.state);
    final changed =
        resolved.state != p.state ||
        resolved.error != p.error ||
        newJob?.state != oldJob?.state ||
        newJob?.reason != oldJob?.reason ||
        newJob?.updated != oldJob?.updated;
    s.pending = resolved;
    if (isTerminal && !wasTerminal) s.snapshotForce = true;
    if (changed || (isTerminal && !wasTerminal)) {
      _emit(SyncPendingEvent(s.target, resolved));
    }
    _syncKeepAlive();
    if (!StRepository.needsLiveReconcile(resolved)) {
      _cleanupIfIdle(s);
    }
  }

  // ---- 内部：快照读取（独立 single-flight，不阻塞 observe） ----

  bool _snapshotNeeded(_Session s) {
    if (s.snapshotForce) return true;
    if (!s.hasFetchedSnapshot) return true;
    if (s.hasSeenVersion && s.fetchedVersion != s.seenVersion) return true;
    return false;
  }

  Future<void> _runSnapshot(_Session s) async {
    if (s.snapshotInFlight) {
      s.snapshotQueued = true;
      return;
    }
    s.snapshotInFlight = true;
    final runId = ++s.snapshotRunId;
    try {
      while (!_disposed && s.readerAttached && _snapshotNeeded(s)) {
        final gen = s.generation;
        final snapGen = s.snapshotGeneration;
        final requestedVersion = s.seenVersion;
        s.snapshotForce = false;
        s.snapshotQueued = false;
        _emit(SyncSnapshotStartEvent(s.target));
        try {
          final messages = await repo.client.chatGet(
            avatar: s.target.avatar,
            chat: s.target.chat,
          );
          if (!_valid(s, gen) ||
              s.snapshotGeneration != snapGen ||
              !s.readerAttached) {
            break;
          }
          // 在飞期间聊天版本已前进：这份旧快照丢弃，直接重取最新。
          if (s.seenVersion != requestedVersion) continue;
          List<ChatMessage> old = const [];
          try {
            old =
                (await repo.cachedChat(
                  s.target.avatar,
                  s.target.chat,
                ))?.messages ??
                const [];
          } on Object {
            old = const [];
          }
          if (!_valid(s, gen) ||
              s.snapshotGeneration != snapGen ||
              !s.readerAttached ||
              s.seenVersion != requestedVersion) {
            continue;
          }
          final fetchedAt = DateTime.now().millisecondsSinceEpoch;
          final saved = await repo.db.saveSnapshot(
            repo.baseUrl,
            repo.account,
            s.target.avatar,
            _stripChat(s.target.chat),
            messages,
            stillCurrent: () =>
                _valid(s, gen) &&
                s.snapshotGeneration == snapGen &&
                s.readerAttached &&
                s.seenVersion == requestedVersion,
          );
          if (!_valid(s, gen) ||
              s.snapshotGeneration != snapGen ||
              !s.readerAttached) {
            break;
          }
          // 落盘期间版本又前进了：数据库已回滚旧快照，立即重取新版本。
          if (!saved) continue;
          if (s.seenVersion != requestedVersion) continue;
          s.fetchedVersion = requestedVersion;
          s.hasFetchedSnapshot = true;
          final diff = _diffMessages(old, messages);
          _emit(
            SyncSnapshotEvent(
              s.target,
              messages: messages,
              fetchedAt: fetchedAt,
              chatVersion: requestedVersion,
              addedIndexes: diff.added,
              updatedIndexes: diff.updated,
              removedIndexes: diff.removed,
            ),
          );
        } on StException catch (e) {
          if (!_valid(s, gen) || s.snapshotGeneration != snapGen) break;
          s.snapshotForce = true;
          _emit(SyncSnapshotErrorEvent(s.target, e));
          break;
        } on Object catch (e) {
          if (!_valid(s, gen) || s.snapshotGeneration != snapGen) break;
          s.snapshotForce = true;
          _emit(
            SyncSnapshotErrorEvent(
              s.target,
              StException(StChannel.protocol, 'BAD_RESPONSE', detail: '$e'),
            ),
          );
          break;
        }
      }
    } finally {
      if (s.snapshotRunId == runId) {
        s.snapshotInFlight = false;
        s.snapshotQueued = false;
      }
    }
  }

  String _stripChat(String chat) =>
      chat.endsWith('.jsonl') ? chat.substring(0, chat.length - 6) : chat;

  ({List<int> added, List<int> updated, List<int> removed}) _diffMessages(
    List<ChatMessage> old,
    List<ChatMessage> next,
  ) {
    final added = <int>[];
    final updated = <int>[];
    final removed = <int>[];
    final shared = math.min(old.length, next.length);
    for (var i = 0; i < shared; i++) {
      if (!_sameMessage(old[i], next[i])) updated.add(i);
    }
    for (var i = shared; i < next.length; i++) {
      added.add(i);
    }
    for (var i = shared; i < old.length; i++) {
      removed.add(i);
    }
    return (added: added, updated: updated, removed: removed);
  }

  bool _sameMessage(ChatMessage a, ChatMessage b) {
    if (a.index != b.index ||
        a.name != b.name ||
        a.isUser != b.isUser ||
        a.sendDate != b.sendDate ||
        a.mes != b.mes ||
        a.swipeId != b.swipeId ||
        a.isSystem != b.isSystem ||
        a.extraType != b.extraType ||
        a.swipes.length != b.swipes.length) {
      return false;
    }
    for (var i = 0; i < a.swipes.length; i++) {
      if (a.swipes[i] != b.swipes[i]) return false;
    }
    // 原始行里的扩展字段（图片、extra 等）也要参与比较。
    try {
      return jsonEncode(a.raw) == jsonEncode(b.raw);
    } on Object {
      return a.raw.toString() == b.raw.toString();
    }
  }

  // ---- 内部：keepalive ----

  void _syncKeepAlive() {
    if (_disposed || keepAlive == null) return;
    _Session? owner;
    for (final s in _sessions.values) {
      if (!_pendingActive(s)) continue;
      if (owner == null) {
        owner = s;
        continue;
      }
      final sScore = (s.readerAttached ? 2 : 0) + (s.statusAttached ? 1 : 0);
      final oScore =
          (owner.readerAttached ? 2 : 0) + (owner.statusAttached ? 1 : 0);
      if (sScore > oScore) owner = s;
    }
    if (owner == null) {
      if (_keepAliveTarget != null) {
        _keepAliveTarget = null;
        unawaited(keepAlive!.release());
      }
      return;
    }
    _keepAliveTarget = owner.target;
    final t = owner.target;
    // 同一目标也可能遇到通道暂时失败或角色名稍后才加载：每次同步都交给
    // RemoteKeepAlive 按文案与目标去重，而不是在目标未变时永久跳过重试。
    unawaited(
      keepAlive!.acquire(keepAlive!.label(t), avatar: t.avatar, chat: t.chat),
    );
  }

  void _emit(SyncEvent event) {
    if (_disposed || _events.isClosed) return;
    _events.add(event);
  }
}

class _Session {
  _Session(this.target);

  final RemoteTarget target;
  bool readerAttached = false;
  bool statusAttached = false;
  Timer? timer;
  int generation = 0;
  int snapshotGeneration = 0;
  bool inFlight = false;
  bool refreshQueued = false;
  bool forceSnapshotNext = false;
  int observeStarted = 0;
  int observeFinished = 0;
  Duration? nextDelay;
  int retryAttempt = 0;
  RemoteObserve? observe;
  StException? error;
  int observeUpdatedAt = 0;
  final List<_ObserveWaiter> waiters = [];

  bool pendingLoaded = false;
  PendingRequest? pending;
  int pendingRevision = 0;

  bool snapshotInFlight = false;
  bool snapshotQueued = false;
  bool snapshotForce = false;
  int snapshotRunId = 0;
  bool hasFetchedSnapshot = false;
  bool hasSeenVersion = false;
  String? seenVersion;
  String? fetchedVersion;
}

class _ObserveWaiter {
  _ObserveWaiter(this.observe);

  final int observe;
  final Completer<RemoteObserve?> completer = Completer<RemoteObserve?>();
}
