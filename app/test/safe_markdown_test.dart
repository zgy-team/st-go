import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/core/safe_markdown.dart';

const _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

void main() {
  testWidgets('SafeMarkdown 屏蔽 Markdown/HTML/data 图片并保留普通文本', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SafeMarkdown(
              '![png](https://evil.invalid/pixel.png)\n\n'
              '<img src="https://evil.invalid/html.png">\n\n'
              '![data](data:image/png;base64,$_tinyPngBase64)\n\n'
              '<svg><text>EVIL_SVG</text></svg>\n\n'
              '保留 **粗体** 文本',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(Image), findsNothing);
    expect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == 'NetworkSvg'),
      findsNothing,
    );
    expect(find.text(blockedMarkdownImageText), findsNWidgets(3));
    expect(find.textContaining('粗体', findRichText: true), findsOneWidget);
    expect(find.textContaining('EVIL_SVG', findRichText: true), findsNothing);
  });

  testWidgets('SafeMarkdown 对不可信开场白清洗脚本并保留安全 HTML', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SafeMarkdown(
              '<b>安全</b><script>window.evil = 1</script>'
              '<img src="https://evil.invalid/raw.png" onerror="steal()">',
              sanitizeInput: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(Image), findsNothing);
    expect(find.text(blockedMarkdownImageText), findsNothing);
    expect(find.textContaining('安全', findRichText: true), findsOneWidget);
    expect(
      find.textContaining('window.evil', findRichText: true),
      findsNothing,
    );
    expect(find.byType(HtmlElementView), findsNothing);
  });

  testWidgets('SafeMarkdown 把单换行中文正文分段并留出段间距', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 320, child: SafeMarkdown('雨停了。\n她推开门。')),
        ),
      ),
    );
    await tester.pump();

    final first = find.textContaining('雨停了', findRichText: true);
    final second = find.textContaining('她推开门', findRichText: true);
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(
      tester.getRect(second).top,
      greaterThanOrEqualTo(tester.getRect(first).bottom + 8),
      reason: '单换行的两段正文应有可见段间距，而不是挤在同一段内',
    );
  });
}
