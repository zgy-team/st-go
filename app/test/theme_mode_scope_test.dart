import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/app/app.dart';
import 'package:st_go/app/router.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/notification_links.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';

const _baseA = 'https://a.example';
const _baseB = 'https://b.example';
const _legacyKey = 'setting|theme_mode';

String _themeKey(String baseUrl) =>
    'setting|theme_mode|${jsonEncode([baseUrl])}';

class _NoopNotificationLinks extends NotificationLinks {
  @override
  void listen(void Function(NotificationTarget target) onOpen) {}

  @override
  Future<NotificationTarget?> takePending() async => null;
}

class _SwitchSession extends SessionNotifier {
  _SwitchSession(this._initial);

  final SessionState _initial;

  @override
  SessionState build() => _initial;

  void switchTo(SessionState next) => state = next;
}

/// 只实现主题需要的 KV 子集；每次读取都卡在独立的 gate 上，复现旧值晚到。
class _DelayedThemeDb implements AppDb {
  final Map<String, ({Object? value, int fetchedAt})> rows = {};
  final List<Completer<void>> gates = [];

  String _id(String key, String account) => '$account|$key';

  @override
  Future<({Object? value, int fetchedAt})?> loadKv(
    String key, {
    String account = '',
  }) async {
    final snapshot = rows[_id(key, account)];
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    return snapshot;
  }

  @override
  Future<void> saveKv(String key, Object? value, {String account = ''}) async {
    rows[_id(key, account)] = (value: value, fetchedAt: 1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(AppDb db, String baseUrl, String handle) =>
    ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(
          StoredSession(
            baseUrl: baseUrl,
            handle: handle,
            client: {
              'baseUrl': baseUrl,
              'cookies': <String, Object?>{},
              'csrf': 'tok',
            },
          ),
        ),
      ],
    );

ProviderContainer _switchContainer(AppDb db, _SwitchSession session) =>
    ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        sessionProvider.overrideWith(() => session),
      ],
    );

ProviderContainer _preloadedContainer(
  AppDb db,
  _SwitchSession session,
  ThemeMode preloaded,
) => ProviderContainer.test(
  overrides: [
    appDbProvider.overrideWithValue(db),
    sessionProvider.overrideWith(() => session),
    initialThemeModeProvider.overrideWithValue(preloaded),
  ],
);

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

Future<String> _newPath() async {
  final dir = await Directory.systemTemp.createTemp('stgo_theme_scope_');
  addTearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上 FFI 句柄释放可能稍有延迟，临时目录由系统回收。
    }
  });
  return p.join(dir.path, 'stgo.db');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('主题按服务器+账号保存，重开后各自恢复，旧全局键不自动认领', () async {
    final path = await _newPath();
    var db = await AppDb.open(path: path);
    await db.saveKv(_legacyKey, 'light');

    final containerA = _container(db, _baseA, 'alice');
    containerA.listen(themeModeProvider, (_, _) {});
    await _settle();
    expect(
      containerA.read(themeModeProvider),
      ThemeMode.system,
      reason: '旧的无服务器/账号全局键不能认领给当前账号',
    );
    await containerA.read(themeModeProvider.notifier).setMode(ThemeMode.dark);
    expect(containerA.read(themeModeProvider), ThemeMode.dark);
    expect(
      (await db.loadKv(_themeKey(_baseA), account: 'alice'))?.value,
      'dark',
    );
    expect(
      (await db.loadKv(_legacyKey))?.value,
      'light',
      reason: '新主题保存不能改写无身份的旧全局键',
    );
    containerA.dispose();
    await db.close();

    db = await AppDb.open(path: path);
    addTearDown(db.close);

    // 另一服务器上的同名账号不继承 A 的深色。
    final containerB = _container(db, _baseB, 'alice');
    containerB.listen(themeModeProvider, (_, _) {});
    await _settle();
    expect(containerB.read(themeModeProvider), ThemeMode.system);
    await containerB.read(themeModeProvider.notifier).setMode(ThemeMode.light);
    expect(
      (await db.loadKv(_themeKey(_baseB), account: 'alice'))?.value,
      'light',
    );
    containerB.dispose();

    // 同一服务器的同名账号也不继承 A 的深色。
    final containerBob = _container(db, _baseA, 'bob');
    containerBob.listen(themeModeProvider, (_, _) {});
    await _settle();
    expect(containerBob.read(themeModeProvider), ThemeMode.system);
    containerBob.dispose();

    // 重开后 A 的 alice 从自己的服务器+账号键恢复深色。
    final containerAAgain = _container(db, _baseA, 'alice');
    containerAAgain.listen(themeModeProvider, (_, _) {});
    await _settle();
    expect(containerAAgain.read(themeModeProvider), ThemeMode.dark);
    expect((await db.loadKv(_legacyKey))?.value, 'light');
    containerAAgain.dispose();
  });

  test('主题加载按当前账号作用域，切换账号与注销立即回默认且不沿用旧主题', () async {
    final db = _DelayedThemeDb();
    db.rows['alice|${_themeKey(_baseA)}'] = (value: 'dark', fetchedAt: 1);
    db.rows['bob|${_themeKey(_baseB)}'] = (value: 'light', fetchedAt: 1);
    final clientA = SillyTavernClient(baseUrl: _baseA);
    final clientB = SillyTavernClient(baseUrl: _baseB);
    addTearDown(clientA.close);
    addTearDown(clientB.close);
    final session = _SwitchSession(
      SessionState(client: clientA, baseUrl: _baseA, handle: 'alice'),
    );
    final container = _switchContainer(db, session);
    container.listen(themeModeProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);

    expect(db.gates, hasLength(1), reason: '登录后应加载当前服务器+账号的主题');
    expect(container.read(themeModeProvider), ThemeMode.system);
    db.gates[0].complete();
    await _settle();
    expect(container.read(themeModeProvider), ThemeMode.dark);

    session.switchTo(
      SessionState(client: clientB, baseUrl: _baseB, handle: 'bob'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(themeModeProvider),
      ThemeMode.system,
      reason: '切到新账号后先回到跟随系统，不能继续显示上一账号的深色',
    );
    expect(db.gates, hasLength(2));
    db.gates[1].complete();
    await _settle();
    expect(container.read(themeModeProvider), ThemeMode.light);

    session.switchTo(const SessionState());
    await Future<void>.delayed(Duration.zero);
    expect(container.read(themeModeProvider), ThemeMode.system);
  });

  test('主题初始加载晚到不覆盖用户刚选的主题，切换账号后旧加载不写错账号', () async {
    final db = _DelayedThemeDb();
    db.rows['alice|${_themeKey(_baseA)}'] = (value: 'dark', fetchedAt: 1);
    db.rows['bob|${_themeKey(_baseB)}'] = (value: 'light', fetchedAt: 1);
    final clientA = SillyTavernClient(baseUrl: _baseA);
    final clientB = SillyTavernClient(baseUrl: _baseB);
    addTearDown(clientA.close);
    addTearDown(clientB.close);
    final session = _SwitchSession(
      SessionState(client: clientA, baseUrl: _baseA, handle: 'alice'),
    );
    final container = _switchContainer(db, session);
    container.listen(themeModeProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(db.gates, hasLength(1));

    // 初始的 dark 还没回来，用户先选择 light：写入 A 的作用域并提升 revision。
    await container.read(themeModeProvider.notifier).setMode(ThemeMode.light);
    expect(container.read(themeModeProvider), ThemeMode.light);
    expect(db.rows['alice|${_themeKey(_baseA)}']?.value, 'light');
    db.gates[0].complete();
    await _settle();
    expect(
      container.read(themeModeProvider),
      ThemeMode.light,
      reason: '晚到的旧主题 dark 不能覆盖用户刚选择的 light',
    );

    session.switchTo(
      SessionState(client: clientB, baseUrl: _baseB, handle: 'bob'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(db.gates, hasLength(2));
    expect(container.read(themeModeProvider), ThemeMode.system);

    // B 的 light 还在路上，用户先选择 dark：只写 B 的作用域。
    await container.read(themeModeProvider.notifier).setMode(ThemeMode.dark);
    expect(container.read(themeModeProvider), ThemeMode.dark);
    expect(db.rows['bob|${_themeKey(_baseB)}']?.value, 'dark');
    expect(db.rows['alice|${_themeKey(_baseA)}']?.value, 'light');
    db.gates[1].complete();
    await _settle();
    expect(
      container.read(themeModeProvider),
      ThemeMode.dark,
      reason: 'B 的旧加载 light 不能覆盖用户刚选择的 dark',
    );
    expect(db.rows['alice|${_themeKey(_baseA)}']?.value, 'light');
    expect(db.rows['bob|${_themeKey(_baseB)}']?.value, 'dark');
  });

  test('启动预载只用于首个会话，重启立即用保存主题，切账号不沿用预载值', () async {
    expect(themeModeFromKv('dark'), ThemeMode.dark);
    expect(themeModeFromKv('bogus'), ThemeMode.system);
    expect(themeModeFromKv(null), ThemeMode.system);

    final db = _DelayedThemeDb();
    db.rows['alice|${_themeKey(_baseA)}'] = (value: 'dark', fetchedAt: 1);
    db.rows['bob|${_themeKey(_baseB)}'] = (value: 'light', fetchedAt: 1);
    final storedA = StoredSession(
      baseUrl: _baseA,
      handle: 'alice',
      client: const {'baseUrl': _baseA, 'cookies': {}, 'csrf': 'tok'},
    );
    final storedB = StoredSession(
      baseUrl: _baseB,
      handle: 'bob',
      client: const {'baseUrl': _baseB, 'cookies': {}, 'csrf': 'tok'},
    );
    final clientA = SillyTavernClient(baseUrl: _baseA);
    final clientB = SillyTavernClient(baseUrl: _baseB);
    addTearDown(clientA.close);
    addTearDown(clientB.close);
    final session = _SwitchSession(
      SessionState(client: clientA, baseUrl: _baseA, handle: 'alice'),
    );
    final container = _preloadedContainer(db, session, ThemeMode.dark);
    container.listen(themeModeProvider, (_, _) {});
    expect(
      container.read(themeModeProvider),
      ThemeMode.dark,
      reason: 'main 预读 A 的深色后首帧直接显示，不先闪回浅色',
    );
    await Future<void>.delayed(Duration.zero);
    expect(db.gates, hasLength(1));
    db.gates[0].complete();
    await _settle();
    expect(container.read(themeModeProvider), ThemeMode.dark);

    session.switchTo(
      SessionState(client: clientB, baseUrl: _baseB, handle: 'bob'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(themeModeProvider),
      ThemeMode.system,
      reason: '切换账号后不能继续沿用启动时预载的旧账号主题',
    );
    expect(db.gates, hasLength(2));
    db.gates[1].complete();
    await _settle();
    expect(container.read(themeModeProvider), ThemeMode.light);

    // 真实 FFI：main 的启动预读 helper 只认服务器+账号键，旧全局键不认领。
    final path = await _newPath();
    final realDb = await AppDb.open(path: path);
    addTearDown(realDb.close);
    await realDb.saveKv(_legacyKey, 'dark');
    expect(await loadInitialThemeMode(realDb, storedA), ThemeMode.system);
    await realDb.saveKv(_themeKey(_baseA), 'dark', account: 'alice');
    await realDb.saveKv(_themeKey(_baseB), 'light', account: 'bob');
    expect(await loadInitialThemeMode(realDb, storedA), ThemeMode.dark);
    expect(await loadInitialThemeMode(realDb, storedB), ThemeMode.light);
    expect(await loadInitialThemeMode(realDb, null), ThemeMode.system);
  });

  testWidgets('设置页切换深色立即生效，切账号后 StGoApp 回到跟随系统且不串用', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    databaseFactory = databaseFactoryFfiNoIsolate;

    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: inMemoryDatabasePath);
    });
    addTearDown(() async {
      await tester.runAsync(db.close);
    });
    final clientA = SillyTavernClient(baseUrl: _baseA);
    final clientB = SillyTavernClient(baseUrl: _baseB);
    addTearDown(clientA.close);
    addTearDown(clientB.close);
    final session = _SwitchSession(
      SessionState(client: clientA, baseUrl: _baseA, handle: 'alice'),
    );
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionProvider.overrideWith(() => session),
          routerProvider.overrideWithValue(router),
          notificationLinksProvider.overrideWithValue(_NoopNotificationLinks()),
        ],
        child: const StGoApp(),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(StGoApp)),
    );
    expect(container.read(themeModeProvider), ThemeMode.system);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.light,
    );

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(container.read(themeModeProvider), ThemeMode.dark);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.dark,
    );
    expect(
      (await db.loadKv(_themeKey(_baseA), account: 'alice'))?.value,
      'dark',
    );
    expect(await db.loadKv(_legacyKey), isNull);

    session.switchTo(
      SessionState(client: clientB, baseUrl: _baseB, handle: 'bob'),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(themeModeProvider),
      ThemeMode.system,
      reason: '切换账号后不能沿用上一账号的深色',
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.light,
    );
    expect(await db.loadKv(_themeKey(_baseB), account: 'bob'), isNull);
    expect(
      (await db.loadKv(_themeKey(_baseA), account: 'alice'))?.value,
      'dark',
    );
  });
}
