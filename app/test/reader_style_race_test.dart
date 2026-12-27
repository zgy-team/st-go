import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reader_style.dart';
import 'package:st_go/core/safe_markdown.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';

const _base = 'https://st.test';
const _handle = 'alice';

/// 只实现阅读样式所需的 KV 子集；加载可以卡在 gate 上，复现旧值晚到。
class _DelayedStyleDb implements AppDb {
  final Completer<void> gate = Completer<void>();
  final Map<String, ({Object? value, int fetchedAt})> rows = {};

  String _id(String key, String account) => '$account|$key';

  @override
  Future<({Object? value, int fetchedAt})?> loadKv(
    String key, {
    String account = '',
  }) async {
    // 在等待前取到旧快照，模拟查询已读到旧样式、结果晚于用户调整才送达。
    final snapshot = rows[_id(key, account)];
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

ProviderContainer _container(_DelayedStyleDb db) => ProviderContainer.test(
  overrides: [
    appDbProvider.overrideWithValue(db),
    initialSessionProvider.overrideWithValue(
      StoredSession(
        baseUrl: _base,
        handle: _handle,
        client: {
          'baseUrl': _base,
          'cookies': <String, Object?>{},
          'csrf': 'tok',
        },
      ),
    ),
  ],
);

_DelayedStyleDb _dbWithOldStyle() {
  final db = _DelayedStyleDb();
  db.rows['$_handle|${readerStyleKvKey(_base)}'] = (
    value: <String, Object?>{'font': 20.0, 'line': 1.8},
    fetchedAt: 1,
  );
  return db;
}

void main() {
  test('阅读样式：初始加载晚到不会覆盖刚调整的字号', () async {
    final db = _dbWithOldStyle();
    final container = _container(db);

    // 触发 build 后先让微任务里的 _load 跑到 gate；此刻旧样式还没回来。
    container.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    await container.read(readerStyleProvider.notifier).setFontSize(22);
    expect(
      container.read(readerStyleProvider),
      const ReaderStyle(fontSize: 22, lineHeight: 1.45),
    );

    // 旧值随后到达：必须被丢弃，不能把用户刚保存的字号改回去。
    db.gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(readerStyleProvider),
      const ReaderStyle(fontSize: 22, lineHeight: 1.45),
      reason: '旧加载结果晚到不能覆盖刚调整的字号',
    );
    expect(db.rows['$_handle|${readerStyleKvKey(_base)}']!.value, {
      'font': 22.0,
      'line': 1.45,
      'para': 1.2,
    });
  });

  test('阅读样式：段间距调整立即保存，旧加载晚到不会改回', () async {
    final db = _dbWithOldStyle();
    final container = _container(db);

    container.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    await container
        .read(readerStyleProvider.notifier)
        .setParagraphSpacing(1.75);
    expect(container.read(readerStyleProvider).paragraphSpacing, 1.75);

    db.gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(readerStyleProvider).paragraphSpacing, 1.75);
    expect(db.rows['$_handle|${readerStyleKvKey(_base)}']!.value, {
      'font': 15.0,
      'line': 1.45,
      'para': 1.75,
    });
  });

  test('阅读样式：恢复默认后旧加载结果晚到不会把默认样式改回去', () async {
    final db = _dbWithOldStyle();
    final container = _container(db);

    container.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    await container.read(readerStyleProvider.notifier).reset();
    expect(container.read(readerStyleProvider), const ReaderStyle());

    db.gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(readerStyleProvider),
      const ReaderStyle(),
      reason: '旧加载结果晚到不能覆盖用户刚恢复的默认样式',
    );
    expect(db.rows['$_handle|${readerStyleKvKey(_base)}']!.value, {
      'font': 15.0,
      'line': 1.45,
      'para': 1.2,
    });
  });

  testWidgets('设置页：初始样式加载晚到时拖动字号滑杆仍保持用户选择', (tester) async {
    final db = _dbWithOldStyle();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          initialSessionProvider.overrideWithValue(
            StoredSession(
              baseUrl: _base,
              handle: _handle,
              client: {
                'baseUrl': _base,
                'cookies': <String, Object?>{},
                'csrf': 'tok',
              },
            ),
          ),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();

    // 初始加载还没返回，默认字号 15；在真实设置页拖动字号滑杆到最大值。
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 15);
    final rect = tester.getRect(find.byType(Slider).first);
    await tester.tapAt(Offset(rect.right - 24, rect.center.dy));
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 24);
    expect(db.rows['$_handle|${readerStyleKvKey(_base)}']!.value, {
      'font': 24.0,
      'line': 1.45,
      'para': 1.2,
    });

    // 旧样式加载随后返回：页面预览、滑杆值都不能被旧值覆盖。
    db.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.widget<Slider>(find.byType(Slider).first).value,
      24,
      reason: '设置页字号滑杆不能因旧加载晚到回退',
    );
    final preview = tester.widget<SafeMarkdown>(
      find.byKey(const ValueKey('settings-paragraph-preview')),
    );
    expect(preview.style?.fontSize, 24);
    expect(preview.paragraphSpacing, closeTo(24 * 1.2, 0.001));
  });
}
