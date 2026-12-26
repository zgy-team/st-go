import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/app/app.dart';
import 'package:st_go/app/router.dart';
import 'package:st_go/core/notification_links.dart';
import 'package:st_go/features/auth/login_page.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';

class _FakeNotificationLinks extends NotificationLinks {
  NotificationTarget? pending;
  void Function(NotificationTarget target)? _onOpen;

  @override
  void listen(void Function(NotificationTarget target) onOpen) {
    _onOpen = onOpen;
  }

  @override
  Future<NotificationTarget?> takePending() async => pending;

  void emit(NotificationTarget target) {
    _onOpen?.call(target);
  }
}

class _FakeSessionNotifier extends SessionNotifier {
  final List<SillyTavernClient> _clients = [];

  @override
  SessionState build() => const SessionState();

  void signIn() {
    final client = SillyTavernClient(baseUrl: 'https://st.test');
    _clients.add(client);
    state = SessionState(
      client: client,
      baseUrl: 'https://st.test',
      handle: 'alice',
    );
  }

  void signOut() {
    state = const SessionState();
  }

  void close() {
    for (final client in _clients) {
      client.close();
    }
  }
}

const _target = NotificationTarget(avatar: 'a b.png', chat: 'c&d', floor: 7);

const _newerTarget = NotificationTarget(
  avatar: 'newer.png',
  chat: 'new-chat',
  floor: 12,
);

Future<ProviderContainer> _pumpApp(
  WidgetTester tester,
  _FakeNotificationLinks links,
  _FakeSessionNotifier session,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(() => session),
        notificationLinksProvider.overrideWithValue(links),
        repositoryProvider.overrideWithValue(null),
      ],
      child: const StGoApp(),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(StGoApp)));
}

Future<void> _advance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('未登录冷启动通知在登录后打开原目标聊天楼层', (tester) async {
    final links = _FakeNotificationLinks()..pending = _target;
    final session = _FakeSessionNotifier();
    addTearDown(session.close);

    await _pumpApp(tester, links, session);
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);

    session.signIn();
    await _advance(tester);

    expect(find.byType(ReaderPage), findsOneWidget);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.avatar, _target.avatar);
    expect(reader.chat, _target.chat);
    expect(reader.focusFloor, _target.floor);
  });

  testWidgets('未登录暖通知保留到登录成功，且不会在再次登录时重放', (tester) async {
    final links = _FakeNotificationLinks();
    final session = _FakeSessionNotifier();
    addTearDown(session.close);

    final container = await _pumpApp(tester, links, session);
    expect(find.byType(LoginPage), findsOneWidget);

    links.emit(_target);
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);

    session.signIn();
    await _advance(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.avatar, _target.avatar);
    expect(reader.chat, _target.chat);
    expect(reader.focusFloor, _target.floor);

    final router = container.read(routerProvider);
    router.go('/chats');
    await tester.pumpAndSettle();
    session.signOut();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    session.signIn();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(LoginPage), findsNothing);
  });

  testWidgets('未登录期间连续收到通知时只打开最新目标', (tester) async {
    final links = _FakeNotificationLinks()..pending = _target;
    final session = _FakeSessionNotifier();
    addTearDown(session.close);

    await _pumpApp(tester, links, session);
    expect(find.byType(LoginPage), findsOneWidget);
    links.emit(_newerTarget);
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);

    session.signIn();
    await _advance(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.avatar, _newerTarget.avatar);
    expect(reader.chat, _newerTarget.chat);
    expect(reader.focusFloor, _newerTarget.floor);
  });

  testWidgets('已登录时通知立即打开原目标聊天楼层', (tester) async {
    final links = _FakeNotificationLinks();
    final session = _FakeSessionNotifier();
    addTearDown(session.close);
    final container = await _pumpApp(tester, links, session);
    session.signIn();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsNothing);

    links.emit(_target);
    await _advance(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.avatar, _target.avatar);
    expect(reader.chat, _target.chat);
    expect(reader.focusFloor, _target.floor);
    expect(container.read(sessionProvider).loggedIn, isTrue);
  });
}
