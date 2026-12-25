import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage _msg(int i) {
  final body = 'floor $i ${'配套正文' * 12}';
  return ChatMessage(
    index: i,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-25 10:00:00',
    mes: body,
    swipeId: 0,
    swipes: [body],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-25 10:00:00',
      'mes': body,
      'swipe_id': 0,
      'swipes': [body],
    },
  );
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

Future<List<double>> _measure(Future<void> Function() action) async {
  for (var i = 0; i < 2; i++) {
    await action();
  }
  final samples = <double>[];
  for (var i = 0; i < 12; i++) {
    final sw = Stopwatch()..start();
    await action();
    sw.stop();
    samples.add(sw.elapsedMicroseconds / 1000);
  }
  return samples;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('主机微基准：2000 楼全量读取与尾窗读取（非真机门禁）', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://st.test';
    const avatar = 'a.png';
    const chat = 'chat1';
    final all = [for (var i = 0; i < 2000; i++) _msg(i)];
    final swSeed = Stopwatch()..start();
    await db.saveSnapshot(base, 'alice', avatar, chat, all);
    swSeed.stop();

    final fullSamples = await _measure(() async {
      final snap = await db.loadSnapshot(base, 'alice', avatar, chat);
      expect(snap?.messages.length, 2000);
    });
    final windowSamples = <int, List<double>>{};
    for (final limit in [20, 80, 160]) {
      windowSamples[limit] = await _measure(() async {
        final window = await db.loadSnapshotWindow(
          base,
          'alice',
          avatar,
          chat,
          limit: limit,
        );
        expect(window?.messages.length, limit);
        expect(window?.totalCount, 2000);
        expect(window?.hasMore, isTrue);
      });
    }

    String fmt(List<double> samples) {
      final sorted = [...samples]..sort();
      final p50 = _median(samples);
      final p95 = sorted[(samples.length * 0.95).ceil() - 1];
      final p99 = sorted[(samples.length * 0.99).ceil() - 1];
      return 'p50=${p50.toStringAsFixed(2)}ms '
          'p95=${p95.toStringAsFixed(2)}ms '
          'p99=${p99.toStringAsFixed(2)}ms';
    }

    // ignore: avoid_print
    print(
      '[bench] floorCount=2000 seed=${(swSeed.elapsedMilliseconds / 1000).toStringAsFixed(2)}s '
      'iters=12 warmup=2 host=L1(in-memory SQLite, no isolate)',
    );
    // ignore: avoid_print
    print('[bench] loadSnapshot(full) ${fmt(fullSamples)}');
    for (final limit in [20, 80, 160]) {
      // ignore: avoid_print
      print(
        '[bench] loadSnapshotWindow(limit=$limit) ${fmt(windowSamples[limit]!)}',
      );
    }
  });
}
