import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// 底部导航外壳，对应设计稿 §5 的四栏。
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.child});

  final Widget child;

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.chat_bubble_outline), label: '对话'),
    NavigationDestination(icon: Icon(Icons.people_outline), label: '角色'),
    NavigationDestination(icon: Icon(Icons.computer_outlined), label: '电脑'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), label: '我的'),
  ];

  static const _paths = ['/chats', '/characters', '/remote', '/settings'];

  int _indexOf(String location) {
    final i = _paths.indexWhere(location.startsWith);
    return i < 0 ? 0 : i;
  }

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    final index = _indexOf(location);
    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        destinations: _destinations,
        onDestinationSelected: (i) => context.go(_paths[i]),
      ),
    );
  }
}
