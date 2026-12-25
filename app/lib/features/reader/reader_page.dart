import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/repository.dart';
import '../../core/sync_coordinator.dart';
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

class _ReaderPageState extends ConsumerState<ReaderPage> {
  List<ChatMessage>? _messages;
  int _fetchedAt = 0;
  bool _fromCache = false;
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

  SyncCoordinator? _coordinator;
  StreamSubscription<SyncEvent>? _syncSub;

  Timer? _draftTimer;
  bool _draftLoaded = false;
  StRepository? _repoRef;
  String _draftSeenText = '';

  @override
  void initState() {
    super.initState();
    _input.addListener(_onInputChanged);
  }

  @override
  void dispose() {
    unawaited(_syncSub?.cancel());
    _syncSub = null;
    _coordinator?.detachReader(_target);
    _coordinator = null;
    _draftTimer?.cancel();
    _input.removeListener(_onInputChanged);
    if (_draftLoaded) unawaited(_persistDraft(_input.text));
    _input.dispose();
    _search.dispose();
    super.dispose();
  }

  // ---- 草稿：按聊天隔离，退出不清；发送成功即清（设计稿 §7） ----

  Future<void> _loadDraft() async {
    if (!mounted) return;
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

  /// 绑定/切换同步协调器。只在 build 或生命周期回调中调用；
  /// 切换账号时立刻丢弃上一个仓库的展示数据，避免短暂串号。
  void _bindCoordinator(SyncCoordinator? next) {
    final old = _coordinator;
    if (identical(old, next)) return;
    final oldSub = _syncSub;
    _syncSub = null;
    if (oldSub != null) unawaited(oldSub.cancel());
    old?.detachReader(_target);
    _coordinator = next;
    _messages = null;
    _fetchedAt = 0;
    _fromCache = false;
    _error = null;
    _loadingFresh = next != null;
    _searchOpen = false;
    _search.clear();
    _focusIndex = null;
    _floorJumped = false;
    _swipeView.clear();
    _pending = null;
    _sendStatus = '';
    _sending = false;
    _draftTimer?.cancel();
    _draftTimer = null;
    _draftLoaded = false;
    _repoRef = null;
    _draftSeenText = '';
    if (_input.text.isNotEmpty) _input.clear();
    if (next == null) return;
    _syncSub = next.events.listen((event) {
      if (!identical(_coordinator, next)) return;
      _onSyncEvent(event);
    });
    scheduleMicrotask(_loadDraft);
    final repo = ref.read(repositoryProvider);
    if (repo != null) unawaited(_loadCache(repo));
    next.attachReader(_target);
  }

  /// 先展示本地缓存；协调器随后推送的新快照会无缝替换，不打断滚动。
  Future<void> _loadCache(StRepository repo) async {
    ({List<ChatMessage> messages, int fetchedAt})? cached;
    try {
      cached = await repo.cachedChat(widget.avatar, widget.chat);
    } on Object {
      cached = null;
    }
    if (!mounted ||
        !identical(ref.read(repositoryProvider), repo) ||
        _messages != null) {
      return;
    }
    if (cached == null) return;
    setState(() {
      _messages = cached!.messages;
      _fetchedAt = cached.fetchedAt;
      _fromCache = true;
      _error = null;
    });
    _jumpToFocusFloor(cached.messages.length);
  }

  void _onSyncEvent(SyncEvent event) {
    if (!mounted || event.target != _target) return;
    if (event is SyncSnapshotStartEvent) {
      // 只有用户主动刷新或首次加载时展示进度条；后台推送的增量更新静默进行。
      if (!_loadingFresh && _messages == null) {
        setState(() => _loadingFresh = true);
      }
      return;
    }
    if (event is SyncSnapshotEvent) {
      final msgs = event.messages;
      setState(() {
        _messages = msgs;
        _fetchedAt = event.fetchedAt;
        _fromCache = false;
        _error = null;
        _loadingFresh = false;
        if (event.removedIndexes.isNotEmpty) _focusIndex = null;
        _swipeView.removeWhere((idx, view) {
          if (idx < 0 || idx >= msgs.length) return true;
          final m = msgs[idx];
          if (m.index != idx) return true;
          return view < 0 || view >= swipeTexts(m).length;
        });
      });
      _jumpToFocusFloor(msgs.length);
      return;
    }
    if (event is SyncSnapshotErrorEvent) {
      setState(() {
        _error = event.error;
        _loadingFresh = false;
      });
      return;
    }
    if (event is SyncObserveEvent) {
      final err = event.error;
      if (err != null) {
        setState(() {
          _error = err;
          _loadingFresh = false;
        });
      }
      return;
    }
    if (event is SyncPendingEvent) {
      _applyPending(event.pending);
    }
  }

  void _applyPending(PendingRequest? resolved) {
    if (!mounted) return;
    if (resolved == null) {
      if (_pending == null) return;
      setState(() {
        _pending = null;
        _sendStatus = '';
      });
      return;
    }
    final old = _pending;
    final changed =
        old == null ||
        old.requestId != resolved.requestId ||
        old.state != resolved.state ||
        old.error != resolved.error ||
        old.job?.state != resolved.job?.state ||
        old.job?.reason != resolved.job?.reason ||
        old.job?.updated != resolved.job?.updated;
    if (!changed) return;
    setState(() {
      _pending = resolved;
      _sendStatus = describePendingRequest(resolved);
    });
  }

  /// 手动刷新：走同一协调器的 single-flight 请求，并强制重读一次快照。
  Future<void> _refresh({bool manual = false}) async {
    final coordinator = _coordinator;
    if (coordinator == null) return;
    if (manual && mounted) {
      setState(() => _loadingFresh = true);
    }
    await coordinator.refreshNow(_target, forceSnapshot: true);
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
      _coordinator?.trackPending(pending, initialObserve: observe);
      if (pending.state == PendingRequestState.sent ||
          pending.state == PendingRequestState.unconfirmed) {
        _input.clear();
        _draftTimer?.cancel();
        unawaited(_persistDraft(''));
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
      await _refresh(manual: true);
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
      _coordinator?.trackPending(pending, initialObserve: observe);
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
    final coordinator = ref.watch(syncCoordinatorProvider);
    _bindCoordinator(coordinator);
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
            onPressed: _loadingFresh ? null : () => _refresh(manual: true),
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
                : ErrorRetry(
                    message: _error!.userMessage,
                    onRetry: () => _refresh(manual: true),
                  ))
          : Column(
              children: [
                if (_error != null)
                  _Banner(
                    text: _error!.channel == StChannel.network
                        ? '刷新失败：${_error!.userMessage}（显示的是本地缓存，会自动重试）'
                        : '刷新失败：${_error!.userMessage}（显示的是本地缓存）',
                    onRetry: () => _refresh(manual: true),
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
