import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';

class _SwitchSession extends SessionNotifier {
  _SwitchSession(this._initial);

  final SessionState _initial;

  @override
  SessionState build() => _initial;

  void switchTo(SessionState next) => state = next;
}

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'https://st.test');
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('同一会话正文标签弹窗正常写入当前账号', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-tag-normal-');
    final db = (await tester.runAsync(
      () => AppDb.open(path: p.join(tempDir.path, 'state.db')),
    ))!;
    final alice = _FakeClient();
    final session = _SwitchSession(
      SessionState(client: alice, baseUrl: 'https://st.test', handle: 'alice'),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionProvider.overrideWith(() => session),
          repositoryProvider.overrideWithValue(null),
          syncCoordinatorProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(
          home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byTooltip('正文标签'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextFormField), 'narrative');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final aliceRow = await tester.runAsync(
      () => db.loadKv(
        readerCharacterTagsKvKey('https://st.test', 'alice.png'),
        account: 'alice',
      ),
    );
    expect(aliceRow?.value, const ['narrative']);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(db.close);
    alice.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('正文标签弹窗期间切换账号，旧输入不得写入新账号', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-tag-session-');
    final db = (await tester.runAsync(
      () => AppDb.open(path: p.join(tempDir.path, 'state.db')),
    ))!;
    final alice = _FakeClient();
    final bob = _FakeClient();
    final session = _SwitchSession(
      SessionState(client: alice, baseUrl: 'https://st.test', handle: 'alice'),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionProvider.overrideWith(() => session),
          repositoryProvider.overrideWithValue(null),
          syncCoordinatorProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(
          home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byTooltip('正文标签'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.widgetWithText(AlertDialog, '正文标签'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), 'narrative');
    await tester.pump();

    // 弹窗仍打开时账号从 alice 切到同一服务器的 bob。
    session.switchTo(
      SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final bobRow = await tester.runAsync(
      () => db.loadKv(
        readerCharacterTagsKvKey('https://st.test', 'alice.png'),
        account: 'bob',
      ),
    );
    final aliceRow = await tester.runAsync(
      () => db.loadKv(
        readerCharacterTagsKvKey('https://st.test', 'alice.png'),
        account: 'alice',
      ),
    );
    expect(bobRow, isNull, reason: '旧会话弹窗的标签不能写入新账号');
    expect(aliceRow, isNull, reason: '切账号后旧弹窗已失效，不能再改旧账号');
    expect(find.text('标签无效，未应用'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(db.close);
    alice.close();
    bob.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
}
