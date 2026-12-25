import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/remote_keepalive.dart';
import '../../core/repository.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';
import 'remote_status.dart';

/// 路由观察者：电脑页被别的路由盖住时暂停轮询，回来立刻刷新（设计稿 §8.5）。
final RouteObserver<ModalRoute<void>> remoteRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// 电脑页：选一个聊天作为目标，每 5 秒 observe 一次并显示中文状态（设计稿 §5/§6.1）。
class RemotePage extends ConsumerStatefulWidget {
  const RemotePage({super.key});

  @override
  ConsumerState<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends ConsumerState<RemotePage>
    with RouteAware, WidgetsBindingObserver {
  Timer? _timer;
  RemoteTarget? _watching;
  ModalRoute<void>? _subscribed;
  RemoteObserve? _observe;
  StException? _error;
  int _updatedAt = 0;
  bool _loading = false;
  bool _appActive = true;
  List<PendingRequest> _pendingRows = const [];
  bool _pendingBusy = false;
  bool _switchBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPending();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribed) {
      remoteRouteObserver.unsubscribe(this);
      remoteRouteObserver.subscribe(this, route);
      _subscribed = route;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    remoteRouteObserver.unsubscribe(this);
    _stopTimer();
    unawaited(ref.read(remoteKeepAliveProvider).release());
    super.dispose();
  }

  /// 一次只排一个定时器；后台只在有待回复任务时走 2 秒前台服务轮询（设计稿 §8.5）。
  void _startTimer(RemoteTarget target) {
    _timer?.cancel();
    final delay = _backgroundPending
        ? remoteBackgroundPollInterval
        : remotePollInterval(_observe);
    _timer = Timer(delay, () {
      if (!mounted || _watching != target || !_shouldPoll) return;
      _refresh(target);
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  bool get _routeCurrent {
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  /// 退到后台但还有 queued/claimed/replied 的任务：前台服务继续轮询。
  bool get _backgroundPending => !_appActive && _observe?.activeJob != null;

  bool get _shouldPoll => _routeCurrent && (_appActive || _backgroundPending);

  String get _keepAliveLabel => remoteKeepAliveText(
    _watching?.avatar ?? '',
    _watching?.chat ?? '',
    ref.read(charactersProvider).value ?? const <CharacterCard>[],
  );

  /// 只有退后台且有待回复任务时才挂前台服务；回前台/终态/换页/换目标即放。
  void _syncKeepAlive() {
    final want =
        _watching != null &&
        !_appActive &&
        _routeCurrent &&
        _observe?.activeJob != null;
    if (want) {
      unawaited(
        ref
            .read(remoteKeepAliveProvider)
            .acquire(
              _keepAliveLabel,
              avatar: _watching?.avatar ?? '',
              chat: _watching?.chat ?? '',
            ),
      );
    } else {
      unawaited(ref.read(remoteKeepAliveProvider).release());
    }
  }

  /// 目标变化时切换轮询（空闲前台 5 秒，设计稿 §8.5）。
  void _syncTarget(RemoteTarget? target) {
    if (target == null) {
      _watching = null;
      _stopTimer();
      _syncKeepAlive();
      return;
    }
    if (_watching == target) return;
    _watching = target;
    _observe = null;
    _error = null;
    _updatedAt = 0;
    _stopTimer();
    _syncKeepAlive();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _watching != target) return;
      _refresh(target);
    });
    _startTimer(target);
  }

  @override
  void didPushNext() {
    _stopTimer();
    _syncKeepAlive();
  }

  @override
  void didPopNext() {
    final target = _watching;
    if (target == null) return;
    _syncKeepAlive();
    if (!_shouldPoll) return;
    _refresh(target);
    _startTimer(target);
  }

  @override
  void didPop() {
    _stopTimer();
    _syncKeepAlive();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _appActive) return;
    _appActive = resumed;
    _syncKeepAlive();
    final target = _watching;
    if (target == null) return;
    if (_shouldPoll) {
      if (resumed) _refresh(target);
      _startTimer(target);
    } else {
      _stopTimer();
    }
  }

  Future<void> _refresh(RemoteTarget target) async {
    if (_loading) return;
    final client = ref.read(sessionProvider).client;
    if (client == null) return;
    _loading = true;
    try {
      final observe = await client.remoteObserve(target);
      if (!mounted || _watching != target) return;
      setState(() {
        _observe = observe;
        _error = null;
        _updatedAt = DateTime.now().millisecondsSinceEpoch;
      });
      ref.read(remoteKeepAliveProvider).touch();
      _syncKeepAlive();
    } on StException catch (e) {
      if (!mounted || _watching != target) return;
      setState(() => _error = e);
    } on Object catch (e) {
      if (!mounted || _watching != target) return;
      setState(
        () => _error = StException(
          StChannel.protocol,
          'BAD_RESPONSE',
          detail: '$e',
        ),
      );
    } finally {
      _loading = false;
      unawaited(_loadPending());
      if (mounted) {
        _syncKeepAlive();
        if (_watching == target && _shouldPoll) _startTimer(target);
      }
    }
  }

  // ---- 待确认请求（电脑页列表；不自动重发，只做 observe 核对） ----

  bool _isCurrentRepo(StRepository repo) =>
      mounted && identical(ref.read(repositoryProvider), repo);

  Future<void> _loadPending() async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    try {
      final rows = await repo.listPendingServer();
      if (!_isCurrentRepo(repo)) return;
      final filtered = rows.where(pendingNeedsAttention).toList();
      setState(() => _pendingRows = filtered);
    } on Object {
      // 读不到就保持现状。
    }
  }

  Future<void> _reconcilePending(PendingRequest p) async {
    if (_pendingBusy) return;
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    setState(() => _pendingBusy = true);
    try {
      final observe = await repo.client.remoteObserve(p.target);
      if (!_isCurrentRepo(repo)) return;
      final resolved = await repo.resolvePending(p, observe);
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _pendingRows = [
          for (final r in _pendingRows)
            if (r.requestId == resolved.requestId) resolved else r,
        ].where(pendingNeedsAttention).toList();
      });
    } on StException catch (e) {
      if (!_isCurrentRepo(repo) || !mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('核对失败：${e.userMessage}')));
    } on Object catch (e) {
      if (!_isCurrentRepo(repo) || !mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('核对失败：$e')));
    } finally {
      if (_isCurrentRepo(repo)) setState(() => _pendingBusy = false);
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
  }

  /// 选同角色下的另一条聊天，让电脑端切过去（设计稿 §5「切聊天」）。
  Future<void> _pickSwitchDestination(RemoteTarget target) async {
    if (_switchBusy) return;
    final dest = await showModalBottomSheet<RemoteTarget>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SwitchSheet(source: target),
    );
    if (dest == null || !mounted) return;
    await _runSwitch(target, dest);
  }

  Future<void> _runSwitch(RemoteTarget target, RemoteTarget dest) async {
    final observe = _observe;
    final repo = ref.read(repositoryProvider);
    if (observe == null || repo == null || _switchBusy) return;
    if (!observe.canSwitch) {
      _snack('电脑端还没上报切聊天能力（插件版本旧或页面不在当前聊天）');
      return;
    }
    final view = describeRemoteStatus(observe);
    if (!view.canSend) {
      _snack('现在不能切：${view.title}');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('切换电脑聊天'),
        content: Text('把电脑端从「${target.chat}」切到「${dest.chat}」？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('切换'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _switchBusy = true);
    try {
      var p = await repo.enqueuePending(
        target: target,
        action: RemoteActions.switchChat,
        epoch: observe.epoch,
        destination: dest,
        serverVersion: observe.serverVersion,
      );
      if (!_isCurrentRepo(repo) || _watching != target) return;
      // 切聊天 claim 回执超时是 90 秒（设计稿 §12.3）；最多等 30 秒，超了交给轮询与队列卡。
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (mounted &&
          _watching == target &&
          !pendingSettled(p) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (!mounted || _watching != target) break;
        final fresh = await repo.client.remoteObserve(target);
        if (!_isCurrentRepo(repo) || _watching != target) break;
        setState(() {
          _observe = fresh;
          _error = null;
          _updatedAt = DateTime.now().millisecondsSinceEpoch;
        });
        p = await repo.resolvePending(p, fresh);
        if (!_isCurrentRepo(repo) || _watching != target) return;
      }
      if (!_isCurrentRepo(repo)) return;
      final job = p.job;
      if (job != null && job.state == RemoteJobStates.done) {
        // 电脑已经在新聊天里：手机端目标跟着切过去。
        ref.read(remoteTargetProvider.notifier).select(dest);
        _snack('电脑已切到 ${dest.chat}');
      } else if (p.state == PendingRequestState.failed) {
        _snack('切聊天失败：${StException(StChannel.protocol, p.error).userMessage}');
      } else if (job != null && RemoteJobStates.isTerminal(job.state)) {
        _snack(
          '电脑没能切过去：${remoteJobStateLabel(job.state)}'
          '${job.reason.isEmpty ? '' : '（${job.reason}）'}',
        );
      } else {
        _snack('电脑还没回执，稍后看队列或刷新');
      }
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      _snack('切聊天失败：${e.userMessage}');
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      _snack('切聊天出错：$e');
    } finally {
      if (_isCurrentRepo(repo)) setState(() => _switchBusy = false);
      unawaited(_loadPending());
    }
  }

  Widget _switchCard(ThemeData theme, RemoteTarget target, RemoteObserve o) {
    final view = describeRemoteStatus(o);
    final enabled = o.canSwitch && view.canSend && !_switchBusy;
    final hint = !o.canSwitch
        ? '电脑端还没上报切聊天能力（插件版本旧或页面不在当前聊天）。'
        : view.canSend
        ? '让电脑端切到同一角色下的另一条已保存聊天。'
        : '现在不能切：${view.title}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('切换电脑聊天', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(hint, style: theme.textTheme.bodySmall),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: enabled
                    ? () => _pickSwitchDestination(target)
                    : null,
                icon: _switchBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.swap_horiz),
                label: const Text('换一条聊天'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pendingCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '待确认请求（${_pendingRows.length}）',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              '断网或重启留下的请求，不会自动重发；点「核对」只查电脑端结果。',
              style: theme.textTheme.bodySmall,
            ),
            for (final p in _pendingRows) ...[
              const Divider(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${p.target.avatar} / ${p.target.chat}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          describePendingRequest(p),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (pendingNeedsReconcile(p))
                    TextButton(
                      onPressed: _pendingBusy
                          ? null
                          : () => _reconcilePending(p),
                      child: const Text('核对'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = ref.watch(remoteTargetProvider);
    _syncTarget(target);
    return Scaffold(
      appBar: AppBar(
        title: const Text('电脑'),
        actions: [
          if (target != null) ...[
            IconButton(
              tooltip: '更换目标',
              icon: const Icon(Icons.swap_horiz),
              onPressed: () {
                _syncTarget(null);
                ref.read(remoteTargetProvider.notifier).clear();
              },
            ),
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: () => _refresh(target),
            ),
          ],
        ],
      ),
      body: target == null
          ? _TargetPicker(
              onPick: (t) => ref.read(remoteTargetProvider.notifier).select(t),
            )
          : _buildStatus(context, target),
    );
  }

  Widget _buildStatus(BuildContext context, RemoteTarget target) {
    final theme = Theme.of(context);
    final observe = _observe;
    final error = _error;
    final view = observe == null ? null : describeRemoteStatus(observe);
    return RefreshIndicator(
      onRefresh: () => _refresh(target),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '目标：${target.chat}',
            style: theme.textTheme.titleMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          Text(target.avatar, style: theme.textTheme.bodySmall),
          const SizedBox(height: 12),
          if (view == null && error == null)
            const Card(
              child: ListTile(
                leading: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                title: Text('正在观察电脑状态…'),
              ),
            ),
          if (view != null) _statusCard(theme, view, observe!),
          if (error != null) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline,
                      color: theme.colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '观察失败：${error.userMessage}',
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _refresh(target),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (observe != null) ...[
            const SizedBox(height: 12),
            _rawCard(theme, observe),
            const SizedBox(height: 12),
            _queueCard(theme, observe),
            const SizedBox(height: 12),
            _switchCard(theme, target, observe),
          ],
          if (_pendingRows.isNotEmpty) ...[
            const SizedBox(height: 12),
            _pendingCard(theme),
          ],
          if (_updatedAt > 0) ...[
            const SizedBox(height: 12),
            Text(
              '自动刷新（任务中更快）· 最后更新 ${_hms(_updatedAt)}',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusCard(ThemeData theme, RemoteStatusView view, RemoteObserve o) {
    final (IconData icon, Color color) = switch (view.tone) {
      RemoteTone.ready => (
        Icons.check_circle_outline,
        theme.colorScheme.primary,
      ),
      RemoteTone.waiting => (Icons.hourglass_empty, theme.colorScheme.tertiary),
      RemoteTone.blocked => (Icons.block_outlined, theme.colorScheme.error),
      RemoteTone.offline => (
        Icons.cloud_off_outlined,
        theme.colorScheme.outline,
      ),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 40, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(view.title, style: theme.textTheme.titleMedium),
                  if (view.hint.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(view.hint, style: theme.textTheme.bodySmall),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    view.canSend ? '可以发送' : '现在不能发送',
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rawCard(ThemeData theme, RemoteObserve o) {
    final rows = <(String, String)>[
      ('插件版本', o.serverVersion),
      ('会话 epoch', o.epoch),
      ('页面状态', o.workerPresence),
      ('阻塞原因', o.workerBlocker.isEmpty ? '无' : o.workerBlocker),
      ('电脑可切换', o.canSwitch ? '是' : '否'),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('连接状态', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            for (final (k, v) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 88,
                      child: Text(k, style: theme.textTheme.bodySmall),
                    ),
                    Expanded(
                      child: Text(
                        v,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _queueCard(ThemeData theme, RemoteObserve o) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('任务队列', style: theme.textTheme.titleSmall),
            ),
            if (o.jobs.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text('暂无任务', style: theme.textTheme.bodySmall),
              )
            else
              for (final job in o.jobs)
                ListTile(
                  dense: true,
                  title: Text(
                    '${remoteActionLabel(job.action)} · '
                    '${remoteJobStateLabel(job.state)}',
                  ),
                  subtitle: Text(
                    job.reason.isNotEmpty
                        ? job.reason
                        : formatDateTime(job.created),
                  ),
                  trailing: Text(
                    job.id.length > 8 ? job.id.substring(0, 8) : job.id,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

String _hms(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

/// 选目标：角色 → 它的聊天列表。
class _TargetPicker extends ConsumerWidget {
  const _TargetPicker({required this.onPick});

  final ValueChanged<RemoteTarget> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chars = ref.watch(charactersProvider);
    return chars.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorRetry(
        message: e is StException ? e.userMessage : '$e',
        onRetry: () => ref.invalidate(charactersProvider),
      ),
      data: (list) {
        if (list.isEmpty) {
          return const EmptyHint(
            '服务器上还没有角色卡，去「角色」页刷新看看',
            icon: Icons.people_outline,
          );
        }
        final sorted = [...list]..sort((a, b) => a.name.compareTo(b.name));
        return ListView.separated(
          itemCount: sorted.length + 1,
          separatorBuilder: (_, i) =>
              i == 0 ? const SizedBox.shrink() : const Divider(height: 1),
          itemBuilder: (context, i) {
            if (i == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  '选择要观察的聊天目标',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              );
            }
            final card = sorted[i - 1];
            final hasChat = card.chat != null && card.chat!.isNotEmpty;
            return ListTile(
              leading: CircleAvatar(child: Text(firstChar(card.name))),
              title: Text(
                card.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                hasChat ? card.chat! : '还没有聊天',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: hasChat ? const Icon(Icons.chevron_right) : null,
              enabled: hasChat,
              onTap: hasChat ? () => _pickChat(context, ref, card) : null,
            );
          },
        );
      },
    );
  }

  Future<void> _pickChat(
    BuildContext context,
    WidgetRef ref,
    CharacterCard card,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: Consumer(
            builder: (ctx, sheetRef, _) {
              final chats = sheetRef.watch(characterChatsProvider(card.avatar));
              return chats.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => ErrorRetry(
                  message: e is StException ? e.userMessage : '$e',
                  onRetry: () =>
                      sheetRef.invalidate(characterChatsProvider(card.avatar)),
                ),
                data: (list) {
                  if (list.isEmpty) {
                    return Center(
                      child: Text(
                        '「${card.name}」还没有聊天',
                        style: Theme.of(ctx).textTheme.bodyMedium,
                      ),
                    );
                  }
                  final sorted = [...list]
                    ..sort((a, b) => b.lastMes.compareTo(a.lastMes));
                  return Column(
                    children: [
                      ListTile(
                        title: Text(
                          card.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text('选择一个聊天 (${sorted.length})'),
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: ListView.separated(
                          itemCount: sorted.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final s = sorted[i];
                            return ListTile(
                              title: Text(
                                s.fileId,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${formatDateTime(s.lastMes)} · '
                                '${s.chatItems} 楼',
                              ),
                              onTap: () {
                                Navigator.of(ctx).pop();
                                onPick(
                                  RemoteTarget(
                                    avatar: card.avatar,
                                    chat: s.fileId,
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 切聊天目标选择：同角色下、不是当前那条的已保存聊天。
class _SwitchSheet extends ConsumerWidget {
  const _SwitchSheet({required this.source});

  final RemoteTarget source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final chats = ref.watch(characterChatsProvider(source.avatar));
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('切到哪条聊天？', style: theme.textTheme.titleMedium),
            ),
            Expanded(
              child: chats.when(
                data: (list) {
                  final others = [
                    for (final c in list)
                      if (c.fileId != source.chat) c,
                  ];
                  if (others.isEmpty) {
                    return const Center(child: Text('这个角色下没有别的聊天'));
                  }
                  return ListView.separated(
                    itemCount: others.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final c = others[i];
                      return ListTile(
                        title: Text(
                          c.fileId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${c.chatItems} 条${c.mes.isEmpty ? '' : ' · ${c.mes}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => Navigator.pop(
                          context,
                          RemoteTarget(avatar: source.avatar, chat: c.fileId),
                        ),
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('读不到聊天列表：$e')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
