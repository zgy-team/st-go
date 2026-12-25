// M1.5 主机侧微基准：只测量纯 Dart 显示投影管线与窗口缓存，不代表 Android 真机。
//
// 运行：cd packages/st_render_assets && dart run tool/bench_render.dart
import 'dart:convert';
import 'dart:io';

import 'package:st_render_assets/st_render_assets.dart';

String _summary(List<int> micros) {
  if (micros.isEmpty) return '-';
  final sorted = [...micros]..sort();
  int pct(double p) => sorted[((sorted.length - 1) * p).round()];
  final total = micros.fold<int>(0, (a, b) => a + b);
  return 'n=${sorted.length} total=${(total / 1000).toStringAsFixed(1)}ms '
      'p50=${(pct(0.5) / 1000).toStringAsFixed(3)}ms '
      'p95=${(pct(0.95) / 1000).toStringAsFixed(3)}ms '
      'p99=${(pct(0.99) / 1000).toStringAsFixed(3)}ms '
      'max=${(sorted.last / 1000).toStringAsFixed(3)}ms';
}

void main() {
  const floors = 2000;
  final regex = DisplayRegexConfig(
    scripts: [
      for (var i = 0; i < 4; i++)
        DisplayRegexScript(
          id: 'r$i',
          name: 'rule$i',
          findRegex: '/词语$i/g',
          replaceString: '替换$i',
          placement: const [regexPlacementAiOutput],
          markdownOnly: true,
        ),
    ],
  );
  final messages = <DisplayRequest>[];
  for (var i = 0; i < floors; i++) {
    final kind = i % 10;
    final String raw;
    if (kind < 6) {
      raw =
          '<content>第$i楼 正文 <think>思考内容不应显示</think> 词语0 '
          '${'普通文本 ' * 20}<bbi_image prompt="x">提示</bbi_image></content>';
    } else if (kind < 8) {
      raw = '用户消息 $i ${'输入内容 ' * 8}';
    } else if (kind == 8) {
      raw =
          '<content><div class="x"><b>HTML 第$i楼</b><script>evil()</script>'
          '<p>${'段落 ' * 15}</p></div></content>';
    } else {
      raw = '<content>${'超长正文' * 4000} 第$i楼结尾</content>';
    }
    messages.add(
      DisplayRequest(
        rawText: raw,
        name: kind < 8 && kind >= 6 ? 'You' : 'Alice',
        characterName: 'Alice',
        isUser: kind >= 6 && kind < 8,
        depth: floors - 1 - i,
        readerTags: const ['content'],
        regex: regex,
        chatKey: 'bench|chat',
      ),
    );
  }

  final result = StringBuffer();
  result.writeln('# M1.5 host microbenchmark');
  result.writeln('floors=$floors renderer=$rendererVersion');
  result.writeln(
    'device=${Platform.operatingSystem} dart=${Platform.version.split(' ').first}',
  );

  // 1) 冷启动：顺序渲染全部楼层，缓存容量 160 只做剪枝。
  final cold = RenderCache(capacity: 160);
  final coldTimes = <int>[];
  var totalChars = 0;
  for (final req in messages) {
    final sw = Stopwatch()..start();
    final r = cold.render(req);
    sw.stop();
    coldTimes.add(sw.elapsedMicroseconds);
    totalChars += r.text.length;
  }
  result.writeln('cold_all: ${_summary(coldTimes)}');
  result.writeln(
    'cold_all: misses=${cold.misses} hits=${cold.hits} '
    'retained=${cold.length} totalChars=$totalChars',
  );

  // 2) 窗口滑动：16 楼窗口，步长 8；每个窗口后 retainOnly 模拟可视窗口清理。
  final sliding = RenderCache(capacity: 160);
  final missTimes = <int>[];
  final hitTimes = <int>[];
  var retainCalls = 0;
  for (var start = 0; start + 16 <= messages.length; start += 8) {
    final window = messages.sublist(start, start + 16);
    final keys = <String>{};
    for (final req in window) {
      keys.add(computeRequestKey(req));
      final beforeMiss = sliding.misses;
      final sw = Stopwatch()..start();
      sliding.render(req);
      sw.stop();
      if (sliding.misses > beforeMiss) {
        missTimes.add(sw.elapsedMicroseconds);
      } else {
        hitTimes.add(sw.elapsedMicroseconds);
      }
    }
    sliding.retainOnly(keys);
    retainCalls++;
  }
  result.writeln('window_misses: ${_summary(missTimes)}');
  result.writeln('window_hits: ${_summary(hitTimes)}');
  result.writeln(
    'window_total: misses=${sliding.misses} hits=${sliding.hits} '
    'retainCalls=$retainCalls retained=${sliding.length}',
  );

  // 3) 输入/重建重绘：同一窗口反复请求只命中缓存。
  final reuse = RenderCache(capacity: 160);
  final window = messages.sublist(100, 120);
  for (final req in window) {
    reuse.render(req);
  }
  final reuseTimes = <int>[];
  for (var round = 0; round < 200; round++) {
    for (final req in window) {
      final sw = Stopwatch()..start();
      reuse.render(req);
      sw.stop();
      reuseTimes.add(sw.elapsedMicroseconds);
    }
  }
  result.writeln(
    'reuse_20floors_x200: ${_summary(reuseTimes)} '
    'hits=${reuse.hits} misses=${reuse.misses}',
  );

  // 3b) 尾部追加：12 楼窗口，电脑连续追加 10 楼。旧楼 depth 随总楼数顺移，
  // 但普通显示正则输出不变；模拟 itemBuilder + retainOnly 的整窗更新耗时。
  DisplayRequest withDepth(DisplayRequest r, int depth) => DisplayRequest(
    rawText: r.rawText,
    name: r.name,
    characterName: r.characterName,
    userName: r.userName,
    isUser: r.isUser,
    isSystem: r.isSystem,
    extraType: r.extraType,
    depth: depth,
    placement: r.placement,
    readerTags: r.readerTags,
    regex: r.regex,
    swipeIndex: r.swipeIndex,
    chatKey: r.chatKey,
  );
  final appendCache = RenderCache(capacity: 160);
  for (var i = floors - 12; i < floors; i++) {
    appendCache.render(messages[i]);
  }
  final appendTimes = <int>[];
  for (var k = 1; k <= 10; k++) {
    final window = <DisplayRequest>[
      for (var i = floors - 12 + k; i < floors; i++)
        withDepth(messages[i], messages[i].depth! + k),
      for (var j = floors; j < floors + k; j++)
        DisplayRequest(
          rawText:
              '<content>追加第${j - floors + 1}楼 正文 词语0 '
              '${'普通文本 ' * 20}</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: floors + k - 1 - j,
          readerTags: const ['content'],
          regex: regex,
          chatKey: 'bench|chat',
        ),
    ];
    final sw = Stopwatch()..start();
    final keys = <String>{};
    for (final req in window) {
      keys.add(computeRequestKey(req));
      appendCache.render(req);
    }
    appendCache.retainOnly(keys);
    sw.stop();
    appendTimes.add(sw.elapsedMicroseconds);
  }
  result.writeln(
    'append_shift_updates(12floors x10): ${_summary(appendTimes)}',
  );
  result.writeln(
    'append_shift_total: misses=${appendCache.misses} '
    'hits=${appendCache.hits} retained=${appendCache.length}',
  );

  // 4) 单个超长正文冷渲染，以及 2000 楼请求 key 计算（用于 LRU 维护）。
  final longReq = messages.firstWhere((r) => r.rawText.length > 10000);
  final longTimes = <int>[];
  for (var round = 0; round < 20; round++) {
    final sw = Stopwatch()..start();
    renderDisplay(longReq);
    sw.stop();
    longTimes.add(sw.elapsedMicroseconds);
  }
  result.writeln(
    'long_body(${longReq.rawText.length}chars): ${_summary(longTimes)}',
  );
  final keyTimes = <int>[];
  for (final req in messages) {
    final sw = Stopwatch()..start();
    computeRequestKey(req);
    sw.stop();
    keyTimes.add(sw.elapsedMicroseconds);
  }
  result.writeln('request_key_all: ${_summary(keyTimes)}');

  final raw = result.toString();
  stdout.write(raw);
  final out = Platform.environment['BENCH_OUT'];
  if (out != null && out.isNotEmpty) {
    File(out).writeAsStringSync(raw);
  }
  // 保持 dart:convert 导入被使用，便于未来输出 JSON。
  assert(jsonEncode(const ['ok']).isNotEmpty);
}
