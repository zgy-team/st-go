import 'dart:convert';
import 'dart:io';

import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

Map<String, dynamic> _loadGolden() {
  final file = File('test/goldens/st_remote_0_1_23_reader_tags.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final golden = _loadGolden();
  // Dart 投影阶段保持既有严格隐藏过滤：选中正文内的 raw style 也在投影时
  // 剥离；参考 JS 透传该 token，交给后续 HTML 清洗。两者最终展示正文一致。
  // 这两项是显式记录的 Dart 更严格差异，其余金样逐字段一致。
  const stricterProjection = <String, (String, String)>{
    'reference_custom_style_body': ('<story-body>body</story-body>', 'body'),
    'reference_style_fake_close': ('<content>正文</content>', '正文'),
  };

  test('金样记录固定的 st-remote 参考版本与来源文件', () {
    final source = golden['source'] as Map<String, dynamic>;
    expect(source['repo'], 'https://github.com/zgy-team/st-remote');
    expect(source['version'], 'st-remote-poc 0.1.23');
    expect(source['commit'], 'fad750b5cd92ae1b462f8c0dd260aa2a44c0c761');
    expect(source['file'], 'st-remote-poc/extension/reader-tags.js');
  });

  group('正文标签投影与 st-remote 0.1.23 跨语言金样一致', () {
    final cases = (golden['cases'] as List).cast<Map<String, dynamic>>();
    test('金样包含 9 个 Issue 场景与完整边界集', () {
      expect(cases.length, 34);
      for (final name in [
        'issue_broken_child',
        'issue_inline_example',
        'issue_code_fence_example',
        'issue_escaped_example',
        'issue_long_fence_example',
        'issue_mixed_example_and_real',
        'issue_normal_nested',
        'issue_unclosed_body',
        'issue_hidden_example',
        'reference_fence_close_lone_cr_before_text',
        'reference_fence_close_lone_cr_line_start',
        'reference_fence_close_u2028_before_text',
        'reference_fence_close_u2029_line_start',
      ]) {
        expect(cases.map((c) => c['name']), contains(name));
      }
    });

    for (final item in cases) {
      final name = item['name'] as String;
      final raw = item['raw'] as String;
      final tags = (item['tags'] as List).cast<String>();
      final expected = item['expected'] as Map<String, dynamic>;
      final strict = stricterProjection[name];

      test(name, () {
        final inspection = inspectReaderText(raw, tags: tags);
        final projectedText = strict?.$1 ?? expected['text'] as String?;
        expect(inspection.text, projectedText);
        expect(inspection.state.name, expected['state']);
        expect(inspection.reason?.name, expected['reason']);
        expect(inspection.openings, expected['openings']);
        expect(inspection.closings, expected['closings']);
        expect(projectReaderText(raw, tags: tags), projectedText);

        final expectedUnwrapped =
            strict?.$2 ?? expected['unwrapped'] as String?;
        expect(
          projectedText == null ? null : unwrapReaderTags(projectedText, tags),
          expectedUnwrapped,
        );
        if (strict != null) {
          expect(
            renderDisplay(
              DisplayRequest(
                rawText: raw,
                name: 'Mira',
                characterName: 'Mira',
                readerTags: tags,
              ),
            ).text,
            expectedUnwrapped,
          );
        }
      });
    }
  });

  group('标签清单解析保持兼容', () {
    final parseCases = (golden['parseCases'] as List)
        .cast<Map<String, dynamic>>();
    for (final item in parseCases) {
      final input = item['input'] as String;
      final expected = item['expected'];
      if (expected == null && input.isNotEmpty) continue;
      test('解析 "$input"', () {
        expect(parseReaderTags(input), expected);
      });
    }
  });
}
