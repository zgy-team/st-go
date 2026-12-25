import 'dart:io';

import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

/// 取两个顶层声明之间的源码片段，用于防止把静态正则重新写回逐标签热路径。
String _section(String source, String startMarker, String endMarker) {
  final start = source.indexOf(startMarker);
  expect(start, isNonNegative, reason: '找不到声明起点 $startMarker');
  if (endMarker.isEmpty) return source.substring(start);
  final end = source.indexOf(endMarker, start);
  expect(end, isNonNegative, reason: '找不到声明终点 $endMarker');
  return source.substring(start, end);
}

void main() {
  group('渲染清洗热路径正则预编译', () {
    late String sanitizer;
    late String pipeline;
    late String readerTags;

    setUpAll(() {
      sanitizer = File('lib/src/html_sanitizer.dart').readAsStringSync();
      pipeline = File('lib/src/display_pipeline.dart').readAsStringSync();
      readerTags = File('lib/src/reader_tags.dart').readAsStringSync();
    });

    test('逐标签清洗与属性处理函数体内不构造 RegExp', () {
      // 回归：旧实现每遇到一个开/闭标签都会 new RegExp，并给无属性标签也编译
      // 属性正则。若这里重新出现 `RegExp(`，说明热路径退化回逐次编译。
      final sections = <String, String>{
        'sanitizeHtml': _section(
          sanitizer,
          'String sanitizeHtml(',
          'int _findTagEnd(',
        ),
        '_sanitizeAttrs': _section(
          sanitizer,
          'String _sanitizeAttrs(',
          'String _escapeText(',
        ),
      };
      for (final entry in sections.entries) {
        expect(
          entry.value.contains('RegExp('),
          isFalse,
          reason: '${entry.key} 热路径不应在函数体内逐次构造 RegExp',
        );
      }
    });

    test('文档识别/围栏投影与配图提示替换不逐次编译静态正则', () {
      final sections = <String, String>{
        'isFullHtmlDocument': _section(
          sanitizer,
          'bool isFullHtmlDocument(',
          'bool isInteractiveHtmlFragment(',
        ),
        'isInteractiveHtmlFragment': _section(
          sanitizer,
          'bool isInteractiveHtmlFragment(',
          'String passiveDocumentBody(',
        ),
        '_projectPlainBlocks': _section(
          sanitizer,
          'String _projectPlainBlocks(',
          '',
        ),
        'hideImageTagPrompt': _section(
          pipeline,
          'String hideImageTagPrompt(',
          'bool _looksLikeHtml(',
        ),
        '_looksLikeHtml': _section(
          pipeline,
          'bool _looksLikeHtml(',
          'DisplayResult renderDisplay(',
        ),
      };
      for (final entry in sections.entries) {
        expect(
          entry.value.contains('RegExp('),
          isFalse,
          reason: '${entry.key} 应复用文件级静态 RegExp',
        );
      }
    });

    test('无属性标签快路径保持清洗结果与关闭标签补齐', () {
      expect(
        sanitizeHtml('<div><b>你好</b><div>世界</div>'),
        '<div><b>你好</b><div>世界</div></div>',
      );
      expect(sanitizeHtml('<div>safe</div>'), '<div>safe</div>');
      expect(
        sanitizeHtml('<div class="ok" onclick="x()">safe</div>'),
        '<div class="ok">safe</div>',
      );
      expect(
        sanitizeHtml('<div>safe<script>alert(1)</script>'),
        '<div>safe</div>',
      );
    });

    test('正文标签投影与 unwrap 热路径不在函数体内构造 RegExp', () {
      final sections = <String, String>{
        'parseReaderTags': _section(
          readerTags,
          'List<String>? parseReaderTags(',
          'String _cleanTagName(',
        ),
        '_cleanTagName': _section(
          readerTags,
          'String _cleanTagName(',
          'String unwrapReaderTags(',
        ),
        'unwrapReaderTags': _section(
          readerTags,
          'String unwrapReaderTags(',
          'String? projectReaderText(',
        ),
        'projectReaderText': _section(
          readerTags,
          'String? projectReaderText(',
          'int _findTagEnd(',
        ),
      };
      for (final entry in sections.entries) {
        expect(
          entry.value.contains('RegExp('),
          isFalse,
          reason: '${entry.key} 热路径不应在函数体内逐次构造 RegExp',
        );
      }
    });

    test('危险容器跳过、被动正文剥离与围栏关闭不逐次构造 RegExp', () {
      final sections = <String, String>{
        '_skipElement': _section(
          sanitizer,
          'int _skipElement(',
          'String _sanitizeAttrs(',
        ),
        'passiveDocumentBody': _section(
          sanitizer,
          'String passiveDocumentBody(',
          'String projectDocuments(',
        ),
        'projectDocuments': _section(
          sanitizer,
          'String projectDocuments(',
          'bool _isClosingFence(',
        ),
        '_isClosingFence': _section(
          sanitizer,
          'bool _isClosingFence(',
          'String _projectPlainBlocks(',
        ),
      };
      for (final entry in sections.entries) {
        expect(
          entry.value.contains('RegExp('),
          isFalse,
          reason: '${entry.key} 不应逐次构造 RegExp',
        );
      }
    });

    bool projectsInteractive(String close, {String newline = '\n'}) {
      const body = '<div>hi</div><script>evil()</script>';
      final out = projectDocuments(
        '```html$newline$body$newline$close$newline',
        (source) => '[OMITTED]',
      );
      return out.contains('[OMITTED]') && !out.contains('evil()');
    }

    test('围栏关闭识别保持 0-3 空格缩进、长度、空白与 CRLF 语义', () {
      for (final close in ['```', '   ```', '````', '``` \t', '```\r']) {
        expect(
          projectsInteractive(close),
          isTrue,
          reason: '应识别为关闭围栏: ${close.replaceAll('\r', r'\r')}',
        );
      }
      expect(projectsInteractive('```', newline: '\r\n'), isTrue);
      expect(
        projectDocuments(
          '~~~html\n<div>hi</div><script>evil()</script>\n~~~~\n',
          (source) => '[OMITTED]',
        ),
        contains('[OMITTED]'),
      );
      for (final close in ['    ```', '``', '``~', '```\r ', '~~~~']) {
        expect(
          projectsInteractive(close),
          isFalse,
          reason: '不应识别为关闭围栏: ${close.replaceAll('\r', r'\r')}',
        );
      }
    });

    test('被动正文剥离与嵌套危险容器跳过多轮保持一致', () {
      const html =
          '<!doctype html><html><body>A<!-- c --><script>x</script>B'
          '<style>y</style>C<IFRAME src=x>z</IFRAME>D<object>o</object>E'
          '<noscript>n</noscript>F<template>t</template>G</body></html>';
      for (var i = 0; i < 3; i++) {
        expect(passiveDocumentBody(html), 'ABCDEFG');
      }
      for (var i = 0; i < 3; i++) {
        expect(
          sanitizeHtml(
            '<div>A<SCRIPT>x<Svg>nested</SVG></SCRIPT>B</div>'
            '<svg><svg>inner</svg><text>bad</text></svg>'
            '<p>b</p>',
          ),
          '<div>AB</div><p>b</p>',
        );
      }
    });
  });
}
