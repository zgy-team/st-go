import 'dart:convert';
import 'dart:io';

import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

void main() {
  final golden = jsonDecode(
    File('test/goldens/st_remote_0_1_26_reader_code.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  test('R0 金样记录 st-remote 0.1.26 词法器来源', () {
    final source = golden['source'] as Map<String, dynamic>;
    expect(source['repo'], 'https://github.com/zgy-team/st-remote');
    expect(source['version'], 'st-remote-poc 0.1.26');
    expect(source['file'], 'st-remote-poc/extension/reader-tags.js');
    expect(source['commit'], matches(RegExp(r'^[0-9a-f]{40}$')));
  });

  final cases = (golden['cases'] as List).cast<Map<String, dynamic>>();
  test('R0 金样包含 18 个 Markdown 代码字面场景', () {
    expect(cases, hasLength(18));
  });

  group('R0 Markdown 代码字面与正文投影跨语言金样一致', () {
    for (final item in cases) {
      final name = item['name'] as String;
      final raw = item['raw'] as String;
      final tags = (item['tags'] as List).cast<String>();
      final expected = item['expected'] as Map<String, dynamic>;
      final expectedRanges = (expected['codeRanges'] as List)
          .cast<Map<String, dynamic>>()
          .map(
            (range) => {
              'start': range['start'],
              'end': range['end'],
              'kind': range['kind'],
            },
          )
          .toList();

      test(name, () {
        expect(
          readerCodeRanges(raw)
              .map(
                (range) => {
                  'start': range.start,
                  'end': range.end,
                  'kind': range.kind.name,
                },
              )
              .toList(),
          expectedRanges,
        );
        final inspection = inspectReaderText(raw, tags: tags);
        expect(inspection.text, expected['text']);
        expect(inspection.state.name, expected['state']);
        expect(inspection.reason?.name, expected['reason']);
        expect(inspection.openings, expected['openings']);
        expect(inspection.closings, expected['closings']);
        expect(projectReaderText(raw, tags: tags), expected['text']);
        expect(
          inspection.text == null
              ? null
              : unwrapReaderTags(inspection.text!, tags),
          expected['unwrapped'],
        );
      });
    }
  });
}
