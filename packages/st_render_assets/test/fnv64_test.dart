import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

/// 优化前的无符号 64 位参考实现，仅用于验证原生 int 回绕语义的等价性。
String _referenceFnv1a64(String input) {
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = BigInt.parse('ffffffffffffffff', radix: 16);
  for (final unit in input.codeUnits) {
    hash ^= BigInt.from(unit);
    hash = (hash * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

void main() {
  group('fnv1a64 原生 64 位实现', () {
    test('标准向量与旧无符号 BigInt 参考实现逐位一致', () {
      final longBody =
          '## Scene\n\n**Bold** and *italic* 长正文 mixed markdown '
              '<div>safe</div> 配图提示 ' *
          150;
      final samples = <String>[
        '',
        'a',
        'foobar',
        'hello',
        '你好世界',
        'hello😀世界',
        longBody,
        'x' * 65537,
      ];
      for (final sample in samples) {
        expect(
          fnv1a64(sample),
          _referenceFnv1a64(sample),
          reason: '长度 ${sample.length} 的哈希与旧实现不一致',
        );
      }
      expect(fnv1a64(''), 'cbf29ce484222325');
      expect(fnv1a64('a'), 'af63dc4c8601ec8c');
      expect(fnv1a64('foobar'), '85944171f73967e8');
      expect(fnv1a64('你好世界'), '4bec0f6a8e22cfd4');
      expect(fnv1a64('hello😀世界'), 'c440dd48843b1754');
    });

    test('请求 key 与渲染 key 金样（v1.22 起普通正则归一化 depth）', () {
      const request = DisplayRequest(
        rawText: '<content>Hello **world**</content>',
        name: 'Mira',
        characterName: 'Mira',
        userName: 'You',
        depth: 2,
        chatKey: 'server|acct|avatar|chat.jsonl',
      );
      final result = renderDisplay(request);
      // v1.22.0：无生效深度显示正则时 depth 不参与请求 key，避免电脑追加
      // 新楼导致旧楼 depth 顺移后整屏缓存失效。输出与 rendererVersion 不变。
      // 该 key 仅是进程内派生缓存键，不写入协议或用户数据。
      // v1.68.0（Issue #1）：标签投影语义变化，rendererVersion 升到 m1.6.0，
      // 请求 key 与渲染 key 随版本金样更新，旧派生缓存键自然失效。
      // v1.96.0：缓存 key 改为长度前缀字段编码，避免分隔符歧义；
      // v1.124.0（Issue #9 R2 混排 Markdown/HTML 与代码字面保护）：
      // v1.130 非 void 自闭合隐藏容器按 HTML 开始标签解析；v1.131 补上
      // 浏览器隐藏原始文本/fallback 容器过滤，rendererVersion 升至 m1.15.0；
      // v1.132 补块级 content-visibility:hidden 语义，升至 m1.16.0；v1.133
      // 补全标准块级标签（menu/dir/center/hgroup/legend/search），升至 m1.17.0，
      // v1.135 hidden 属性覆盖语义升至 m1.19.0；v1.136 opacity:0 隐藏语义
      // 升至 m1.20.0；v1.138 同消息简单样式表选择器隐藏语义升至 m1.21.0；
      // v1.139 安全呈现样式输出升至 m1.22.0，
      // v1.140 Issue #9 R0 额外隐藏标签进入投影/缓存 key，升至 m1.23.0，
      // v1.141 后代/子代选择器隐藏语义升至 m1.24.0，
      // v1.142 属性选择器隐藏语义升至 m1.25.0；
      // v1.143 选择器列表引号逗号不拆分属性值升至 m1.26.0；
      // v1.144 visibility hidden 祖先内硬隐藏子树不再因 visible 后代恢复，升至 m1.27.0，
      // v1.145 屏幕媒体查询隐藏语义升至 m1.28.0，
      // v1.146 :is()/:where()/:not() 逻辑伪类隐藏语义升至 m1.29.0，
      // v1.148 同消息正向结构伪类隐藏语义升至 m1.31.0，
      // v1.149 CSS 标识符/属性/字符串转义隐藏语义升至 m1.32.0，
      // v1.150 nth-child(An+B of S) 过滤结构伪类隐藏语义升至 m1.33.0，
      // v1.155 :is()/:where() 宽容选择器列表隐藏语义升至 m1.34.0，
      // v1.156 :open 展开状态伪类隐藏语义升至 m1.35.0；
      // 旧派生 key 失效重建。
      expect(computeRequestKey(request), '73564776f2be5dcf');
      expect(result.cacheKey, 'd46ad28860a544f0');
      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, 'Hello **world**');
    });

    test('10k 正文哈希与缓存命中不退化为逐字符 BigInt', () {
      // 旧实现 10k 字哈希约 0.7ms，RenderCache 命中每次重算 key 同样约 0.7ms；
      // 原生 64 位实现约 0.01ms，阈值留在中间以抓回退且不依赖精确机器。
      final body =
          '## Scene\n\n**Bold** and *italic* 长正文 mixed markdown '
              '<div>safe</div> 配图提示 ' *
          150;
      final request = DisplayRequest(
        rawText: '<content>$body</content>',
        name: 'Mira',
        characterName: 'Mira',
        userName: 'You',
        depth: 3,
        chatKey: 'server|acct|avatar|chat.jsonl',
      );

      for (var i = 0; i < 20; i++) {
        fnv1a64(body);
        computeRequestKey(request);
      }
      final hashWatch = Stopwatch()..start();
      for (var i = 0; i < 500; i++) {
        fnv1a64(body);
      }
      hashWatch.stop();
      final hashAvgMs = hashWatch.elapsedMicroseconds / 500 / 1000;
      expect(
        hashAvgMs,
        lessThan(0.25),
        reason: 'fnv1a64(10k) 平均 ${hashAvgMs.toStringAsFixed(3)}ms',
      );

      final cache = RenderCache(capacity: 8)..render(request);
      for (var i = 0; i < 20; i++) {
        cache.render(request);
      }
      final hitWatch = Stopwatch()..start();
      for (var i = 0; i < 500; i++) {
        cache.render(request);
      }
      hitWatch.stop();
      final hitAvgMs = hitWatch.elapsedMicroseconds / 500 / 1000;
      expect(
        hitAvgMs,
        lessThan(0.25),
        reason: 'RenderCache 命中平均 ${hitAvgMs.toStringAsFixed(3)}ms',
      );
    });
  });
}
