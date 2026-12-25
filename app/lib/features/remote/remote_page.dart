import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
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
    super.dispose();
  }

  void _startTimer(RemoteTarget target) {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || _watching != target || !_visible) return;
      _refresh(target);
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  bool get _visible {
    if (!_appActive) return false;
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  /// 目标变化时切换轮询（空闲前台 5 秒，设计稿 §8.5）。
  void _syncTarget(RemoteTarget? target) {
    if (target == null) {
      _watching = null;
      _stopTimer();
      return;
    }
    if (_watching == target) return;
    _watching = target;
    _observe = null;
    _error = null;
    _updatedAt = 0;
    _stopTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _watching != target) return;
      _refresh(target);
    });
    _startTimer(target);
  }

  @override
  void didPushNext() => _stopTimer();

  @override
  void didPopNext() {
    final target = _watching;
    if (target == null || !_appActive) return;
    _refresh(target);
    _startTimer(target);
  }

  @override
  void didPop() => _stopTimer();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _appActive) return;
    _appActive = resumed;
    final target = _watching;
    if (target == null) return;
    if (resumed && _visible) {
      _refresh(target);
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
    }
  }

  // ---- 待确认请求（电脑页列表；不自动重发，只做 observe 核对） ----

  Future<void> _loadPending() async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    try {
      final rows = await repo.db.listPendingServer(repo.baseUrl);
      if (!mounted) return;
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
      if (!mounted) return;
      final resolved = await repo.resolvePending(p, observe);
      if (!mounted) return;
      setState(() {
        _pendingRows = [
          for (final r in _pendingRows)
            if (r.requestId == resolved.requestId) resolved else r,
        ].where(pendingNeedsAttention).toList();
      });
    } on StException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('核对失败：${e.userMessage}')));
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('核对失败：$e')));
    } finally {
      if (mounted) setState(() => _pendingBusy = false);
    }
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
          ],
          if (_pendingRows.isNotEmpty) ...[
            const SizedBox(height: 12),
            _pendingCard(theme),
          ],
          if (_updatedAt > 0) ...[
            const SizedBox(height: 12),
            Text(
              '每 5 秒自动刷新 · 最后更新 ${_hms(_updatedAt)}',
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
