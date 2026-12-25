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

class _StGoAppState extends ConsumerState<StGoApp> {
  bool _ready = false;
  NotificationTarget? _pending;

  @override
  void initState() {
    super.initState();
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
