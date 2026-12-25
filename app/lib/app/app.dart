import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/providers.dart';
import 'router.dart';

/// 根组件：Material 3，深浅色 + 跟随系统，路由由 [routerProvider] 提供。
class StGoApp extends ConsumerWidget {
  const StGoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final mode = ref.watch(themeModeProvider);
    const seed = Colors.deepPurple;
    return MaterialApp.router(
      title: 'st-go',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
      ),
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
