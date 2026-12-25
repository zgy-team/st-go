import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

/// 只用于设置页 Widget 测试：真实注销失败路径由 Provider/存储测试覆盖。
class _FailingLogoutSession extends SessionNotifier {
  @override
  Future<void> logout() async {
    state = const SessionState();
    throw const StException(StChannel.storage, 'SECURE_STORAGE_UNAVAILABLE');
  }
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('退出登录时本机凭据清除失败要在页面明确提示，不能静默成功', (tester) async {
    databaseFactory = databaseFactoryFfiNoIsolate;
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: inMemoryDatabasePath);
    });
    addTearDown(() async {
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionProvider.overrideWith(_FailingLogoutSession.new),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('退出登录'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '退出'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('登录凭据未能清除'), findsOneWidget);
  });
}
