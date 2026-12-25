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

    setUpAll(() {
      sanitizer = File('lib/src/html_sanitizer.dart').readAsStringSync();
      pipeline = File('lib/src/display_pipeline.dart').readAsStringSync();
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
  });
}
