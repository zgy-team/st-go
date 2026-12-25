import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/notification_links.dart';
import '../state/providers.dart';
import 'router.dart';

/// 根组件：Material 3，深浅色 + 跟随系统，路由由 [routerProvider] 提供。
/// 同时接管通知点击深链：路由挂上后的第一帧起才真正跳转。
class StGoApp extends ConsumerStatefulWidget {
  const StGoApp({super.key});

  @override
  ConsumerState<StGoApp> createState() => _StGoAppState();
}

class _StGoAppState extends ConsumerState<StGoApp> with WidgetsBindingObserver {
  bool _ready = false;
  NotificationTarget? _pending;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final links = ref.read(notificationLinksProvider);
    links.listen(_openFromNotification);
    unawaited(
      links.takePending().then((t) {
        if (t != null) _openFromNotification(t);
      }),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ready = true;
      final t = _pending;
      _pending = null;
      if (t != null) _navigate(t);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 全局生命周期由同步协调器统一处理：回前台立即刷新，后台仅保留待核对任务。
    ref
        .read(syncCoordinatorProvider)
        ?.setAppActive(state == AppLifecycleState.resumed);
  }

  @override
  void didHaveMemoryPressure() {
    // 先释放配图字节缓存；阅读器通过同一通知清空正文渲染缓存。
    // 不注销会话、不清理草稿/待定请求，网络与任务状态保持不变。
    ref.read(memoryPressureProvider.notifier).onMemoryPressure();
  }

  void _openFromNotification(NotificationTarget target) {
    if (!mounted) return;
    if (!_ready) {
      _pending = target;
      return;
    }
    _navigate(target);
  }

  void _navigate(NotificationTarget target) {
    ref.read(routerProvider).push(target.path);
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final mode = ref.watch(themeModeProvider);
    const seed = Colors.deepPurple;
    return MaterialApp.router(
      title: 'st-go',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: seed)),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
      ),
      themeMode: mode,
      routerConfig: router,
    );
  }
}
