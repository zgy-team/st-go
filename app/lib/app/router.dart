import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/auth/login_page.dart';
import '../features/characters/character_detail_page.dart';
import '../features/characters/characters_page.dart';
import '../features/chats/chats_page.dart';
import '../features/reader/reader_page.dart';
import '../features/remote/remote_page.dart';
import '../features/settings/settings_page.dart';
import '../state/providers.dart';
import 'shell.dart';

/// 四栏路由（设计稿 §5）：对话 / 角色 / 电脑 / 我的；未登录时去 /login。
final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);
  late final GoRouter router;
  ref.listen<SessionState>(sessionProvider, (prev, next) {
    final was = prev?.loggedIn ?? false;
    final now = next.loggedIn;
    final switchedAccount =
        was &&
        now &&
        (prev?.client != next.client ||
            prev?.baseUrl != next.baseUrl ||
            prev?.handle != next.handle);
    if (was != now || switchedAccount) refresh.value++;
    if (switchedAccount) {
      // 同一进程内换号：立刻离开旧账号的阅读/电脑页，避免继续展示旧数据。
      router.go('/chats');
    }
  });

  router = GoRouter(
    initialLocation: '/chats',
    observers: [remoteRouteObserver, readerRouteObserver],
    refreshListenable: refresh,
    redirect: (context, state) {
      final loggedIn = ref.read(sessionProvider).loggedIn;
      final atLogin = state.matchedLocation == '/login';
      if (!loggedIn && !atLogin) return '/login';
      if (loggedIn && atLogin) return '/chats';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(
        path: '/chat',
        builder: (context, state) {
          final q = state.uri.queryParameters;
          final avatar = q['avatar'] ?? '';
          final chat = q['chat'] ?? '';
          final floor = q['floor'] ?? '';
          final latest = q['latest'] == '1' || q['latest'] == 'true';
          final bookmark = int.tryParse(q['bookmark'] ?? '');
          // GoRouter 的 pageKey 只含 matchedPath，不含查询参数；同路径 go 到
          // 另一聊天时会复用 MaterialPage。按目标显式给 ReaderPage 换 key，
          // 让旧 State 被销毁并重新加载，避免新标题下残留旧聊天的正文与输入。
          return ReaderPage(
            key: ValueKey<String>(
              'reader|${avatar.length}:$avatar|${chat.length}:$chat|$floor|${latest ? 'latest' : 'restore'}|bookmark=${bookmark ?? 0}',
            ),
            avatar: avatar,
            chat: chat,
            focusFloor: int.tryParse(floor),
            latest: latest,
            focusBookmarkId: bookmark,
          );
        },
      ),
      GoRoute(
        path: '/character',
        builder: (context, state) => CharacterDetailPage(
          avatar: state.uri.queryParameters['avatar'] ?? '',
        ),
      ),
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
  return router;
});
