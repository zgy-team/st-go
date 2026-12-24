import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/characters/characters_page.dart';
import '../features/chats/chats_page.dart';
import '../features/remote/remote_page.dart';
import '../features/settings/settings_page.dart';
import 'shell.dart';

/// 四栏路由（设计稿 §5）：对话 / 角色 / 电脑 / 我的。
final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/chats',
    routes: [
      ShellRoute(
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          GoRoute(path: '/chats', builder: (_, _) => const ChatsPage()),
          GoRoute(
            path: '/characters',
            builder: (_, _) => const CharactersPage(),
          ),
          GoRoute(path: '/remote', builder: (_, _) => const RemotePage()),
          GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
        ],
      ),
    ],
  );
});
