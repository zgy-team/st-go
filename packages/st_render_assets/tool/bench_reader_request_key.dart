// M1.5 主机侧微基准：模拟阅读器每次列表重建时未变化楼层的请求 key 路径。
// `before` 每次重建都走原 `RenderCache.render`（重算 computeRequestKey）；
// `after` 复用阅读器中同款 memo 命中后的 `RenderCache.renderWithKey`。
// 仅测量 key 计算/缓存命中，不代表真实滚动帧、Android 真机或完整渲染耗时。
//
// 运行（在 packages/st_render_assets 下）：
//   dart run tool/bench_reader_request_key.dart before 1
//   dart run tool/bench_reader_request_key.dart after 1
import 'dart:io';

import 'package:st_render_assets/st_render_assets.dart';

class _Entry {
  const _Entry({
    required this.message,
    required this.shown,
    required this.depth,
    required this.tags,
    required this.regex,
    required this.request,
    required this.key,
  });

  final Object message;
  final int shown;
  final int depth;
  final List<String> tags;
  final DisplayRegexConfig regex;
  final DisplayRequest request;
  final String key;
}

class _RequestMemo {
  final Map<int, _Entry> _entries = {};
  int computations = 0;

  static bool _sameTags(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  _Entry entryFor(
    int index,
    Object message,
    DisplayRequest Function() build,
    int shown,
    int depth,
    List<String> tags,
    DisplayRegexConfig regex,
  ) {
    final cached = _entries[index];
    if (cached != null &&
        identical(cached.message, message) &&
        cached.shown == shown &&
        cached.depth == depth &&
        identical(cached.regex, regex) &&
        _sameTags(cached.tags, tags)) {
      return cached;
    }
    final request = build();
    final key = computeRequestKey(request);
    computations++;
    final entry = _Entry(
      message: message,
      shown: shown,
      depth: depth,
      tags: List<String>.of(tags),
      regex: regex,
      request: request,
      key: key,
    );
    _entries[index] = entry;
    return entry;
  }
}

void main(List<String> args) {
  final mode = args.isNotEmpty ? args.first : 'before';
  final run = args.length > 1 ? args[1] : '1';
  const rebuilds = 300;
  const floorCount = 5;
  const body = '长正文内容，仅用于主机请求 key 微基准。';
  final messages = List<Object>.generate(floorCount, (_) => Object());
  final rawTexts = List<String>.generate(
    floorCount,
    (i) => '<content>${'楼$i$body' * 150}</content>',
  );
  const tags = <String>['正文', '思考', '隐藏'];
  const regex = DisplayRegexConfig();
  const chatKey = 'fixture.png|chat';

  DisplayRequest build(int i) => DisplayRequest(
    rawText: rawTexts[i],
    name: i == 0 ? '你' : '角色',
    characterName: '角色',
    isUser: i == 0,
    depth: floorCount - 1 - i,
    readerTags: tags,
    regex: regex,
    chatKey: chatKey,
  );

  final cache = RenderCache(capacity: 96);
  final memo = _RequestMemo();
  var totalChars = 0;

  // 同一预热路径、同一初始窗口，计时只覆盖重复重建时的 key 路径。
  for (var i = 0; i < floorCount; i++) {
    final request = build(i);
    totalChars += cache.render(request).text.length;
  }
  cache.clear();
  for (var i = 0; i < floorCount; i++) {
    final entry = memo.entryFor(
      i,
      messages[i],
      () => build(i),
      0,
      floorCount - 1 - i,
      tags,
      regex,
    );
    totalChars += cache.renderWithKey(entry.request, entry.key).text.length;
  }
  cache.clear();

  final freshCache = RenderCache(capacity: 96);
  var keyComputations = 0;
  final watch = Stopwatch()..start();
  if (mode == 'before') {
    for (var r = 0; r < rebuilds; r++) {
      for (var i = 0; i < floorCount; i++) {
        final result = freshCache.render(build(i));
        totalChars += result.text.length;
        keyComputations++;
      }
    }
  } else {
    final freshMemo = _RequestMemo();
    for (var r = 0; r < rebuilds; r++) {
      for (var i = 0; i < floorCount; i++) {
        final entry = freshMemo.entryFor(
          i,
          messages[i],
          () => build(i),
          0,
          floorCount - 1 - i,
          tags,
          regex,
        );
        final result = freshCache.renderWithKey(entry.request, entry.key);
        totalChars += result.text.length;
        if (freshMemo.computations > keyComputations) {
          keyComputations = freshMemo.computations;
        }
      }
    }
  }
  watch.stop();
  stdout.writeln(
    'mode=$mode run=$run rebuilds=$rebuilds floors=$floorCount '
    'ms=${watch.elapsedMicroseconds / 1000} keyComputations=$keyComputations '
    'hits=${freshCache.hits} misses=${freshCache.misses} '
    'totalChars=$totalChars',
  );
}
