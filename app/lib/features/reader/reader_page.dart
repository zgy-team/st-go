import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/remote_keepalive.dart';
import '../../core/repository.dart';
import '../../core/retry.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';
import '../remote/remote_status.dart';
import 'export_sheet.dart';
import 'floor_actions.dart';
import 'search.dart';
import 'swipe.dart';

/// 阅读器：先显示本地缓存，再拉最新快照（替换并落盘）。
class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({
    super.key,
    required this.avatar,
    required this.chat,
    this.focusFloor,
  });

  final String avatar;
  final String chat;

  /// 深链要定位的楼层下标（0 = 第一楼）；null 表示不跳。
  final int? focusFloor;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with WidgetsBindingObserver {
  List<ChatMessage>? _messages;
  int _fetchedAt = 0;
  bool _fromCache = false;
  Timer? _retryTimer;
  int _retryAttempt = 0;
  bool _loadingFresh = true;
  StException? _error;

  final _input = TextEditingController();
  final _search = TextEditingController();
  final _itemScroll = ItemScrollController();
  bool _searchOpen = false;
  int? _focusIndex;
  bool _floorJumped = false;
  final Map<int, int> _swipeView = {};
  PendingRequest? _pending;
  String _sendStatus = '';
  bool _sending = false;
  Timer? _pollTimer;
  bool _polling = false;
  int _pollGeneration = 0;
  String? _baselineChatVersion;

  Timer? _draftTimer;
  bool _draftLoaded = false;
  StRepository? _repoRef;
  String _draftSeenText = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _input.addListener(_onInputChanged);
    _load();
    _recoverPending();
    _loadDraft();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    unawaited(ref.read(remoteKeepAliveProvider).release());
    _retryTimer?.cancel();
    _draftTimer?.cancel();
    _input.removeListener(_onInputChanged);
    if (_draftLoaded) unawaited(_persistDraft(_input.text));
    _input.dispose();
    _search.dispose();
    super.dispose();
  }

  // ---- 草稿：按聊天隔离，退出不清；发送成功即清（设计稿 §7） ----

  Future<void> _loadDraft() async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    _repoRef = repo;
    String? loaded;
    try {
      final d = await repo.loadDraft(widget.avatar, _chatId);
      loaded = d?.text;
    } on Object {
      // 草稿读失败不阻塞阅读。
    }
    // 迟到结果只能在仍是同一账号/同一仓库且页面未销毁时应用。
    if (!mounted || !identical(ref.read(repositoryProvider), repo)) return;
    if (loaded != null && loaded.isNotEmpty && _input.text.isEmpty) {
      _input.text = loaded;
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    }
    _draftSeenText = _input.text;
    _draftLoaded = true;
  }

  void _onInputChanged() {
    if (!_draftLoaded) return;
    final repo = _repoRef;
    if (repo == null) return;
    // 光标/选区变动也会通知，内容没变不重复落盘。
    final text = _input.text;
    if (text == _draftSeenText) return;
    _draftSeenText = text;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persistDraft(text));
    });
  }

  Future<void> _persistDraft(String text) async {
    final repo = _repoRef;
    if (repo == null) return;
    try {
      if (text.trim().isEmpty) {
        await repo.deleteDraft(widget.avatar, _chatId);
      } else {
        await repo.saveDraft(widget.avatar, _chatId, text);
      }
    } on Object {
      // 草稿写失败不打扰阅读。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 回前台：先补一次快照；有待确认请求时恢复轮询（保留 baseline）。
      _load();
      final p = _pending;
      if (p != null && _pollTimer == null && pendingNeedsReconcile(p)) {
        _startPolling(p);
      }
    } else {
      // 切后台/失焦：停轮询（设计稿 §6.4），回来再续。
      _stopPolling();
    }
  }

  String get _characterName => widget.avatar.replaceAll(
    RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false),
    '',
  );

  String get _chatId => widget.chat.endsWith('.jsonl')
      ? widget.chat.substring(0, widget.chat.length - 6)
      : widget.chat;

  RemoteTarget get _target =>
      RemoteTarget(avatar: widget.avatar, chat: _chatId);

  bool _isCurrentRepo(StRepository repo) =>
      mounted && identical(ref.read(repositoryProvider), repo);

  Future<void> _load({bool manual = false}) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    if (manual) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryAttempt = 0;
    }
    setState(() => _loadingFresh = true);

    try {
      final cached = await repo.cachedChat(widget.avatar, widget.chat);
      if (!_isCurrentRepo(repo)) return;
      if (cached != null) {
        setState(() {
          _messages = cached.messages;
          _fetchedAt = cached.fetchedAt;
          _fromCache = true;
          _error = null;
        });
        _jumpToFocusFloor(cached.messages.length);
      }
    } on Object {
      // 本地缓存读失败（如损坏行）当没有缓存，继续走网络刷新。
      if (!_isCurrentRepo(repo)) return;
    }

    try {
      final fresh = await repo.fetchChat(widget.avatar, widget.chat);
      if (!_isCurrentRepo(repo)) return;
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryAttempt = 0;
      setState(() {
        _messages = fresh;
        _swipeView.clear();
        _fetchedAt = DateTime.now().millisecondsSinceEpoch;
        _fromCache = false;
        _error = null;
        _loadingFresh = false;
      });
      _jumpToFocusFloor(fresh.length);
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _error = e;
        _loadingFresh = false;
      });
      if (e.channel == StChannel.network) _scheduleRetry();
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _error = StException(StChannel.protocol, 'BAD_RESPONSE', detail: '$e');
        _loadingFresh = false;
      });
    }
  }

  /// 网络失败自动重试：2s→4s→8s→16s→20s（页面被盖住就延后，不堆定时器）。
  void _scheduleRetry() {
    if (_retryTimer != null) return;
    final attempt = _retryAttempt;
    _retryAttempt = attempt + 1;
    _retryTimer = Timer(retryBackoff(attempt), () {
      _retryTimer = null;
      if (!mounted) return;
      if (_loadingFresh || ModalRoute.of(context)?.isCurrent == false) {
        _scheduleRetry();
        return;
      }
      _load();
    });
  }

  /// 通知/深链指定楼层：首次拿到消息后跳一次并高亮；越界就安静忽略。
  void _jumpToFocusFloor(int count) {
    final floor = widget.focusFloor;
    if (_floorJumped || floor == null) return;
    _floorJumped = true;
    if (floor < 0 || floor >= count) return;
    setState(() => _focusIndex = floor);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScroll.isAttached) return;
      _itemScroll.scrollTo(
        index: floor,
        duration: const Duration(milliseconds: 300),
        alignment: 0.1,
      );
    });
  }

  // ---- 发送与待定请求（设计稿 §6.2） ----

  void _stopPolling() {
    _pollGeneration++;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _startPolling(PendingRequest pending, {RemoteObserve? initial}) {
    _stopPolling();
    if (initial != null) _baselineChatVersion = initial.chatVersion;
    _syncKeepAlive();
    // 第一拍先快问：刚入队的任务不一定已经出现在上一份 observe 里。
    _schedulePoll(pending, const Duration(seconds: 1));
  }

  String get _keepAliveLabel => remoteKeepAliveText(
    widget.avatar,
    widget.chat,
    ref.read(charactersProvider).value ?? const <CharacterCard>[],
  );

  /// 待回复期间锁住 Android 前台服务（设计稿 §8.5）：终态 / 离页即放。
  void _syncKeepAlive() {
    final p = _pending;
    if (p != null && pendingNeedsReconcile(p)) {
      unawaited(
        ref
            .read(remoteKeepAliveProvider)
            .acquire(_keepAliveLabel, avatar: widget.avatar, chat: _chatId),
      );
    } else {
      unawaited(ref.read(remoteKeepAliveProvider).release());
    }
  }

  /// 链式定时器：每拍结束按最新 observe 的 remotePollInterval 排下一拍。
  void _schedulePoll(PendingRequest pending, Duration delay) {
    final gen = _pollGeneration;
    _pollTimer?.cancel();
    _pollTimer = Timer(delay, () {
      if (!mounted || gen != _pollGeneration) return;
      _pollOnce(pending, gen);
    });
  }

  Future<void> _pollOnce(PendingRequest pending, int gen) async {
    if (_polling) {
      if (gen == _pollGeneration) {
        _schedulePoll(pending, const Duration(seconds: 1));
      }
      return;
    }
    if (!mounted) {
      _stopPolling();
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == false) {
      if (gen == _pollGeneration) {
        _schedulePoll(pending, const Duration(seconds: 1));
      }
      return;
    }
    final repo = ref.read(repositoryProvider);
    if (repo == null) {
      _stopPolling();
      return;
    }
    if (pending.account.isNotEmpty && pending.account != repo.account) {
      _stopPolling();
      return;
    }
    _polling = true;
    var next = const Duration(seconds: 1);
    try {
      final observe = await repo.client.remoteObserve(pending.target);
      next = remotePollInterval(observe);
      if (!_isCurrentRepo(repo) || _pending?.requestId != pending.requestId) {
        return;
      }
      ref.read(remoteKeepAliveProvider).touch();
      final resolved = await repo.resolvePending(pending, observe);
      if (!_isCurrentRepo(repo) || _pending?.requestId != pending.requestId) {
        return;
      }
      final job = resolved.job;
      final changed =
          resolved.state != pending.state ||
          job?.state != pending.job?.state ||
          job?.reason != pending.job?.reason;
      if (changed) {
        setState(() {
          _pending = resolved;
          _sendStatus = describePendingRequest(resolved);
        });
        _syncKeepAlive();
      }
      if (resolved.state == PendingRequestState.unknown) {
        _stopPolling();
        _syncKeepAlive();
        return;
      }
      final terminal = job != null && RemoteJobStates.isTerminal(job.state);
      final versionChanged =
          observe.chatVersion != null &&
          observe.chatVersion != _baselineChatVersion;
      if (terminal || versionChanged) {
        _stopPolling();
        _syncKeepAlive();
        _baselineChatVersion = observe.chatVersion;
        await _load();
      }
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '轮询失败：${e.userMessage}（稍后重试）');
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '轮询失败：$e（稍后重试）');
    } finally {
      _polling = false;
      if (_isCurrentRepo(repo) &&
          gen == _pollGeneration &&
          _pending?.requestId == pending.requestId) {
        _schedulePoll(pending, next);
      }
    }
  }

  bool _guardUnresolvedPending() {
    final active = _pending;
    if (active != null && pendingNeedsReconcile(active)) {
      _showSnack('上一条请求还没有确认结果，请先等待或到电脑页核对，不要重复发送');
      setState(() => _sendStatus = describePendingRequest(active));
      return false;
    }
    return true;
  }

  Future<void> _send() async {
    if (_sending) return;
    if (!_guardUnresolvedPending()) return;
    final text = _input.text;
    final invalid = validateSendText(text);
    if (invalid != null) {
      _showSnack(invalid);
      return;
    }
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    _repoRef ??= repo;
    setState(() {
      _sending = true;
      _sendStatus = '正在确认电脑状态…';
    });
    try {
      final observe = await repo.client.remoteObserve(_target);
      if (!_isCurrentRepo(repo)) return;
      final view = describeRemoteStatus(observe);
      if (!view.canSend) {
        setState(
          () => _sendStatus =
              '${view.title}${view.hint.isEmpty ? '' : '：${view.hint}'}',
        );
        return;
      }
      final pending = await repo.sendPending(
        target: _target,
        text: text,
        epoch: observe.epoch,
        serverVersion: observe.serverVersion,
      );
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _pending = pending;
        _sendStatus = describePendingRequest(pending);
      });
      if (pending.state == PendingRequestState.sent ||
          pending.state == PendingRequestState.unconfirmed) {
        _input.clear();
        _draftTimer?.cancel();
        unawaited(_persistDraft(''));
        _startPolling(pending, initial: observe);
      }
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '发送失败：${e.userMessage}');
      _showSnack(e.userMessage);
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '发送失败：$e');
    } finally {
      if (_isCurrentRepo(repo)) setState(() => _sending = false);
    }
  }

  Future<void> _recoverPending() async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    List<PendingRequest> rows;
    try {
      rows = await repo.listPendingForTarget(widget.avatar, _chatId);
    } on Object {
      return;
    }
    PendingRequest? active;
    for (final p in rows) {
      if (pendingNeedsReconcile(p)) {
        active = p;
        break;
      }
    }
    if (active == null || !_isCurrentRepo(repo)) return;
    setState(() {
      _pending = active;
      _sendStatus = '有一条待确认的请求，正在核对…';
    });
    _syncKeepAlive();
    final target = active;
    try {
      final observe = await repo.client.remoteObserve(target.target);
      if (!_isCurrentRepo(repo) || _pending?.requestId != target.requestId) {
        return;
      }
      final resolved = await repo.resolvePending(target, observe);
      if (!_isCurrentRepo(repo) || _pending?.requestId != target.requestId) {
        return;
      }
      setState(() {
        _pending = resolved;
        _sendStatus = describePendingRequest(resolved);
      });
      _syncKeepAlive();
      final job = resolved.job;
      if (resolved.state == PendingRequestState.sent &&
          job != null &&
          !RemoteJobStates.isTerminal(job.state)) {
        _startPolling(resolved, initial: observe);
      }
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '核对请求失败：${e.userMessage}');
      final cur = _pending;
      if (cur != null &&
          cur.requestId == target.requestId &&
          pendingNeedsReconcile(cur)) {
        _startPolling(cur);
      }
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '核对请求失败：$e');
    }
  }

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  // ---- 楼层操作（设计稿 §6.3）：长按楼层 → 编辑 / 删除 / 重 roll ----

  IconData _iconFor(FloorActionKind kind) => switch (kind) {
    FloorActionKind.edit => Icons.edit_outlined,
    FloorActionKind.delete => Icons.delete_outline,
    FloorActionKind.roll => Icons.refresh,
  };

  String _labelOf(FloorActionKind kind) => switch (kind) {
    FloorActionKind.edit => '编辑',
    FloorActionKind.delete => '删除',
    FloorActionKind.roll => '重 roll',
  };

  Future<void> _openFloorActions(int index) async {
    final messages = _messages;
    if (messages == null || index < 0 || index >= messages.length) return;
    final options = availableFloorActions(messages, index);
    if (options.isEmpty) {
      _showSnack('这一楼不能操作（缺少时间戳、重复或被系统隐藏）');
      return;
    }
    final ref = floorRef(snapshotRows(messages), index);
    if (ref == null) return;
    final msg = messages[index];
    final who = msg.name.isEmpty ? (msg.isUser ? '用户' : '角色') : msg.name;
    final kind = await showModalBottomSheet<FloorActionKind>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              dense: true,
              title: Text(
                '第 ${index + 1} 楼 · $who',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final o in options)
              ListTile(
                leading: Icon(_iconFor(o.kind)),
                title: Text(o.label),
                onTap: () => Navigator.pop(ctx, o.kind),
              ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;
    if (kind == FloorActionKind.edit) {
      final text = await _promptEdit(msg);
      if (text == null || !mounted) return;
      await _runFloorAction(kind, ref, text: text);
    } else {
      final isDelete = kind == FloorActionKind.delete;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isDelete ? '删除这一楼？' : '重新生成最后一楼？'),
          content: Text(
            isDelete ? '删除后不能恢复，电脑处理完会刷新这条聊天。' : '会让电脑重新生成最后一楼的内容。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      await _runFloorAction(kind, ref);
    }
  }

  Future<String?> _promptEdit(ChatMessage msg) async {
    final ctl = TextEditingController(text: msg.mes);
    try {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('编辑这一楼'),
          content: SizedBox(
            width: double.maxFinite,
            child: TextField(
              controller: ctl,
              minLines: 3,
              maxLines: 10,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              child: const Text('发送编辑'),
            ),
          ],
        ),
      );
      // 等对话框退场动画结束再释放输入控制器。
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return result;
    } finally {
      ctl.dispose();
    }
  }

  Future<void> _runFloorAction(
    FloorActionKind kind,
    FloorRef selectedRef, {
    String? text,
  }) async {
    if (_sending) return;
    if (!_guardUnresolvedPending()) return;
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    final messages = _messages;
    if (messages == null) return;
    final action = switch (kind) {
      FloorActionKind.edit => RemoteActions.edit,
      FloorActionKind.delete => RemoteActions.delete,
      FloorActionKind.roll => RemoteActions.roll,
    };
    if (kind == FloorActionKind.edit) {
      final t = text ?? '';
      if (t.length > 20000 || t.contains('\u0000')) {
        _showSnack('内容不合法：不能含空字符，最多 20000 字');
        return;
      }
    }
    if (!confirmFloorRef(messages, selectedRef, action)) {
      _showSnack('这一楼已经变了，已刷新，请重新选择');
      await _load();
      return;
    }
    setState(() {
      _sending = true;
      _sendStatus = '正在确认电脑状态…';
    });
    try {
      final observe = await repo.client.remoteObserve(_target);
      if (!_isCurrentRepo(repo)) return;
      final view = describeRemoteStatus(observe);
      if (!view.canSend) {
        final why = view.hint.isEmpty
            ? view.title
            : '${view.title}：${view.hint}';
        setState(() => _sendStatus = why);
        _showSnack(why);
        return;
      }
      final pending = await repo.enqueuePending(
        target: _target,
        action: action,
        epoch: observe.epoch,
        text: kind == FloorActionKind.edit ? text : null,
        ref: selectedRef,
        serverVersion: observe.serverVersion,
      );
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _pending = pending;
        _sendStatus = describePendingRequest(pending);
      });
      _startPolling(pending, initial: observe);
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '${_labelOf(kind)}失败：${e.userMessage}');
      _showSnack(e.userMessage);
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '${_labelOf(kind)}失败：$e');
    } finally {
      if (_isCurrentRepo(repo)) setState(() => _sending = false);
    }
  }

  void _shiftSwipeView(ChatMessage m, int delta) {
    final count = swipeTexts(m).length;
    if (count <= 1) return;
    final shown = _swipeView[m.index] ?? initialSwipeIndex(m);
    final next = shiftSwipe(m, shown, delta);
    if (next == shown) return;
    setState(() => _swipeView[m.index] = next);
  }

  void _jumpToFloor(int index) {
    FocusScope.of(context).unfocus();
    setState(() {
      _searchOpen = false;
      _search.clear();
      _focusIndex = index;
    });
    // 搜索结果视图里没有消息列表：等这一帧重建出列表后再跳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScroll.isAttached) return;
      _itemScroll.scrollTo(
        index: index,
        duration: const Duration(milliseconds: 300),
        alignment: 0.1,
      );
    });
  }

  Widget _buildSearchResults(List<ChatMessage> messages) {
    final matches = searchMessages(messages, _search.text);
    if (matches.isEmpty) {
      return const EmptyHint('本地快照里没有找到这个词');
    }
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      itemCount: matches.length,
      separatorBuilder: (context, i) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final m = matches[i];
        final tail = m.matchStart + m.matchLength;
        return ListTile(
          leading: Text('#${m.index + 1}'),
          title: Text(
            m.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium,
          ),
          subtitle: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: m.snippet.substring(0, m.matchStart)),
                TextSpan(
                  text: m.snippet.substring(m.matchStart, tail),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                    backgroundColor: scheme.primaryContainer,
                  ),
                ),
                TextSpan(text: m.snippet.substring(tail)),
              ],
            ),
          ),
          onTap: () => _jumpToFloor(m.index),
        );
      },
    );
  }

  Widget _buildComposer() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_sendStatus.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    _sendStatus,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: scheme.outline),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      enabled: !_sending,
                      minLines: 1,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        hintText: '输入消息…',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton.filled(
                    tooltip: '发送',
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send),
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.chat.endsWith('.jsonl')
        ? widget.chat.substring(0, widget.chat.length - 6)
        : widget.chat;
    final messages = _messages;
    final style = ref.watch(readerStyleProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '搜索消息',
            icon: Icon(_searchOpen ? Icons.search_off : Icons.search),
            onPressed: messages == null
                ? null
                : () => setState(() {
                    _searchOpen = !_searchOpen;
                    if (!_searchOpen) _search.clear();
                  }),
          ),
          IconButton(
            tooltip: '导出',
            icon: const Icon(Icons.ios_share),
            onPressed: messages == null
                ? null
                : () => showExportDialog(
                    context,
                    characterName: _characterName,
                    messages: messages,
                  ),
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _loadingFresh ? null : () => _load(manual: true),
          ),
        ],
        bottom: _loadingFresh
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: messages == null
          ? (_error == null
                ? const Center(child: CircularProgressIndicator())
                : ErrorRetry(message: _error!.userMessage, onRetry: _load))
          : Column(
              children: [
                if (_error != null)
                  _Banner(
                    text: _error!.channel == StChannel.network
                        ? '刷新失败：${_error!.userMessage}（显示的是本地缓存，会自动重试）'
                        : '刷新失败：${_error!.userMessage}（显示的是本地缓存）',
                    onRetry: () => _load(manual: true),
                  ),
                if (_error == null && _fromCache)
                  _Banner(text: '离线缓存 · 更新于 ${formatDateTime(_fetchedAt)}'),
                if (_searchOpen)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: TextField(
                      controller: _search,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: '搜索消息…',
                        prefixIcon: const Icon(Icons.search),
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除',
                                icon: const Icon(Icons.clear),
                                onPressed: () => setState(_search.clear),
                              ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                Expanded(
                  child: _searchOpen && _search.text.trim().isNotEmpty
                      ? _buildSearchResults(messages)
                      : messages.isEmpty
                      ? const EmptyHint('这个聊天还没有消息')
                      : ScrollablePositionedList.builder(
                          itemScrollController: _itemScroll,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: messages.length,
                          itemBuilder: (context, i) {
                            final m = messages[i];
                            final count = swipeTexts(m).length;
                            final shown =
                                _swipeView[m.index] ?? initialSwipeIndex(m);
                            return _MessageTile(
                              message: m,
                              highlight: _focusIndex == i,
                              onLongPress: () => _openFloorActions(i),
                              displayText: swipeText(m, shown),
                              swipeIndex: count > 1 ? shown : -1,
                              swipeCount: count,
                              onShiftSwipe: (d) => _shiftSwipeView(m, d),
                              textStyle: TextStyle(
                                fontSize: style.fontSize,
                                height: style.lineHeight,
                              ),
                            );
                          },
                        ),
                ),
                _buildComposer(),
              ],
            ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    required this.message,
    required this.onLongPress,
    required this.displayText,
    required this.swipeIndex,
    required this.swipeCount,
    required this.onShiftSwipe,
    required this.textStyle,
    this.highlight = false,
  });

  final ChatMessage message;
  final VoidCallback onLongPress;

  /// 当前要渲染的文本（可能是只读切换后的另一个 swipe）。
  final String displayText;

  /// 当前 swipe 下标；-1 表示不显示切换条。
  final int swipeIndex;
  final int swipeCount;
  final ValueChanged<int> onShiftSwipe;
  final TextStyle textStyle;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.isUser;
    final scheme = theme.colorScheme;
    final bg = isUser
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.86;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Column(
          crossAxisAlignment: isUser
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 3, left: 2, right: 2),
              child: Text(
                message.sendDate.isEmpty
                    ? message.name
                    : '${message.name} · ${message.sendDate}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.outline,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: highlight ? scheme.tertiaryContainer : bg,
                  border: highlight
                      ? Border.all(color: scheme.tertiary, width: 1.5)
                      : null,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(14),
                    topRight: const Radius.circular(14),
                    bottomLeft: Radius.circular(isUser ? 14 : 4),
                    bottomRight: Radius.circular(isUser ? 4 : 14),
                  ),
                ),
                child: displayText.trim().isEmpty
                    ? const SizedBox.shrink()
                    : GptMarkdown(displayText, style: textStyle),
              ),
            ),
            if (swipeCount > 1)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '上一版（只读）',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      onPressed: swipeIndex > 0 ? () => onShiftSwipe(-1) : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(
                      '${swipeIndex + 1}/$swipeCount',
                      style: theme.textTheme.labelSmall,
                    ),
                    IconButton(
                      tooltip: '下一版（只读）',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      onPressed: swipeIndex < swipeCount - 1
                          ? () => onShiftSwipe(1)
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
