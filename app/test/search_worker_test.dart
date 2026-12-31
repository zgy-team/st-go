import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/search.dart';
import 'package:st_go/features/reader/search_worker.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

ChatMessage _msg(
  int i,
  String text, {
  bool user = false,
  List<String>? swipes,
  int swipeId = 0,
}) => ChatMessage(
  index: i,
  name: user ? 'User' : 'Alice',
  isUser: user,
  sendDate: '',
  mes: text,
  swipeId: swipeId,
  swipes: swipes ?? [text],
);

ReaderSearchRequest _request(
  List<ChatMessage> messages,
  String query, {
  Map<int, int>? swipes,
}) => ReaderSearchRequest(
  messages: messages,
  query: query,
  swipeView: swipes ?? const {},
  tags: const <String>['content'],
  hiddenTags: const <String>['internal_note'],
  regex: const DisplayRegexConfig(),
  characterName: 'Alice',
  depthByIndex: {
    for (var i = messages.length - 1, d = 0; i >= 0; i--, d++)
      messages[i].index: d,
  },
  chatKey: 'avatar.png|chat1',
);

void main() {
  test('searchReaderMessages 只匹配当前显示正文并按楼层顺序返回摘要', () {
    final messages = [
      _msg(0, '<think>思考秘密 KEY</think><content>可见正文 KEY</content>'),
      _msg(
        1,
        '<content>旧候选 KEY</content>',
        swipes: ['<content>旧候选 KEY</content>', '<content>当前可见 TEXT</content>'],
        swipeId: 1,
      ),
      _msg(2, '<content>用户可见 KEY</content>', user: true),
      _msg(3, '<internal_note>隐藏 KEY</internal_note><content>公开尾</content>'),
    ];
    final hits = searchReaderMessages(_request(messages, 'KEY'));
    expect(hits.map((h) => h.index), [0, 2]);
    expect(hits.map((h) => h.name), ['Alice', 'User']);
    expect(hits.every((h) => !h.snippet.contains('秘密')), isTrue);
    expect(hits.every((h) => !h.snippet.contains('<')), isTrue);

    final swipeHits = searchReaderMessages(
      _request(messages, 'TEXT', swipes: {1: 1}),
    );
    expect(swipeHits.single.index, 1);
    expect(swipeHits.single.snippet, '当前可见 TEXT');

    final oldSwipe = searchReaderMessages(
      _request(messages, 'TEXT', swipes: {1: 0}),
    );
    expect(oldSwipe, isEmpty);
  });

  test('searchReaderMessages 与同步 searchMessages 回调语义一致', () {
    final messages = [
      _msg(0, '<content>公开词 尾巴</content>'),
      _msg(1, '<think>隐藏</think>'),
    ];
    final fromWorker = searchReaderMessages(_request(messages, '公开词   尾巴'));
    final direct = searchMessages(
      messages,
      '公开词   尾巴',
      displayText: (m) => m.index == 0 ? '公开词 尾巴' : '',
    );
    expect(fromWorker.length, direct.length);
    expect(fromWorker.single.index, direct.single.index);
    expect(fromWorker.single.snippet, direct.single.snippet);
    expect(fromWorker.single.matchStart, direct.single.matchStart);
    expect(fromWorker.single.matchLength, direct.single.matchLength);
  });

  test('searchMessages 按批回调当前可见命中且最终结果一致', () {
    final messages = [
      for (var i = 0; i < 6; i++)
        _msg(
          i,
          i == 1 || i == 4
              ? '<content>命中 KEY</content>'
              : '<content>普通正文</content>',
        ),
    ];
    final batches = <List<MessageMatch>>[];
    final hits = searchMessages(
      messages,
      'KEY',
      batchSize: 2,
      onBatch: batches.add,
    );
    expect(batches.map((b) => b.map((m) => m.index).toList()), [
      [1],
      [4],
    ]);
    expect(hits.map((m) => m.index), [1, 4]);
    expect(
      batches.expand((b) => b).map((m) => m.index),
      hits.map((m) => m.index),
    );
  });

  test('searchMessages 拒绝非正 batchSize 以避免边界语义不明', () {
    expect(
      () => searchMessages(const [], 'KEY', batchSize: 0),
      throwsArgumentError,
    );
    expect(
      () => searchMessages(const [], 'KEY', batchSize: -1),
      throwsArgumentError,
    );
  });

  test('真实 isolate 搜索：返回可见命中且不依赖 UI isolate 同步结果', () async {
    final executor = IsolateReaderSearchExecutor(
      jobTimeout: const Duration(seconds: 10),
    );
    addTearDown(executor.dispose);
    final messages = [
      for (var i = 0; i < 120; i++)
        _msg(
          i,
          i == 77 ? '<content>目标 KEY</content>' : '<content>普通正文 $i</content>',
        ),
    ];
    final request = _request(messages, 'KEY');
    expect(executor.searchSync(request), isNull);
    final hits = await executor.search(request);
    expect(hits.map((h) => h.index), [77]);
    expect(executor.debugStartedSearches, 1);
    expect(executor.debugCancelledSearches, 0);
  });

  test('真实 isolate 搜索超时显式失败，不挂起 UI 调用方', () async {
    final executor = IsolateReaderSearchExecutor(
      jobTimeout: const Duration(milliseconds: 1),
    );
    addTearDown(executor.dispose);
    final request = _request([
      for (var i = 0; i < 2000; i++) _msg(i, '<content>正文 $i KEY</content>'),
    ], 'KEY');
    await expectLater(
      executor.search(request),
      throwsA(isA<ReaderSearchTimeout>()),
    );
    expect(executor.debugStartedSearches, 1);
  });

  test('取消搜索：旧请求以 ReaderSearchCancelled 结束，迟到结果不回调', () async {
    final executor = IsolateReaderSearchExecutor(
      jobTimeout: const Duration(seconds: 10),
    );
    addTearDown(executor.dispose);
    final request = _request([
      for (var i = 0; i < 200; i++) _msg(i, '<content>正文 $i KEY</content>'),
    ], 'KEY');
    final first = executor.search(request);
    final firstExpectation = expectLater(
      first,
      throwsA(isA<ReaderSearchCancelled>()),
    );
    executor.cancel();
    await firstExpectation;
    expect(executor.debugCancelledSearches, greaterThan(0));

    final second = await executor.search(request);
    expect(second.length, 200);
  });

  test('新查询替换旧查询：旧任务取消，新任务返回自己的结果', () async {
    final executor = IsolateReaderSearchExecutor(
      jobTimeout: const Duration(seconds: 10),
    );
    addTearDown(executor.dispose);
    final messages = [
      for (var i = 0; i < 160; i++)
        _msg(
          i,
          i == 10
              ? '<content>ALPHA</content>'
              : (i == 140
                    ? '<content>BETA</content>'
                    : '<content>正文</content>'),
        ),
    ];
    final oldTask = executor.search(_request(messages, 'ALPHA'));
    final oldExpectation = expectLater(
      oldTask,
      throwsA(isA<ReaderSearchCancelled>()),
    );
    final newTask = await executor.search(_request(messages, 'BETA'));
    expect(newTask.map((h) => h.index), [140]);
    await oldExpectation;
  });

  test('dispose 后拒绝新搜索并取消活动任务', () async {
    final executor = IsolateReaderSearchExecutor();
    final request = _request([_msg(0, '<content>KEY</content>')], 'KEY');
    final pending = executor.search(
      _request([
        for (var i = 0; i < 300; i++) _msg(i, '<content>正文 $i KEY</content>'),
      ], 'KEY'),
    );
    final pendingExpectation = expectLater(
      pending,
      throwsA(isA<ReaderSearchCancelled>()),
    );
    await executor.dispose();
    await pendingExpectation;
    await expectLater(
      executor.search(request),
      throwsA(isA<ReaderSearchCancelled>()),
    );
  });

  test('真实 isolate 搜索分批回调，并在完成前返回聚合结果', () async {
    final executor = IsolateReaderSearchExecutor(
      jobTimeout: const Duration(seconds: 10),
    );
    addTearDown(executor.dispose);
    final messages = [
      for (var i = 0; i < 300; i++) _msg(i, '<content>正文 $i KEY</content>'),
    ];
    final batches = <List<MessageMatch>>[];
    var done = false;
    var firstBatchBeforeDone = false;
    final firstBatch = Completer<void>();
    final future = executor
        .search(
          _request(messages, 'KEY'),
          onBatch: (batch) {
            batches.add(batch);
            if (!firstBatch.isCompleted) {
              firstBatchBeforeDone = !done;
              firstBatch.complete();
            }
          },
        )
        .whenComplete(() => done = true);
    await firstBatch.future.timeout(const Duration(seconds: 5));
    expect(firstBatchBeforeDone, isTrue);
    final hits = await future;
    expect(batches.map((b) => b.length), [128, 128, 44]);
    expect(hits.length, 300);
    expect(hits.map((m) => m.index), List<int>.generate(300, (i) => i));
    expect(
      batches.expand((b) => b).map((m) => m.index),
      hits.map((m) => m.index),
    );
  });
}
