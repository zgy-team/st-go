import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/export.dart';
import 'package:st_protocol/st_protocol.dart';

void main() {
  final messages = [
    const ChatMessage(
      index: 0,
      name: 'Alice',
      isUser: false,
      sendDate: '2025-12-24 12:00:00',
      mes: '你好',
      swipeId: 0,
    ),
    const ChatMessage(
      index: 1,
      name: 'Me',
      isUser: true,
      sendDate: '',
      mes: 'hi there',
      swipeId: 0,
    ),
  ];
  final now = DateTime(2025, 12, 25, 13, 31, 0);

  test('txt 带发送者与时间，空时间不显示', () {
    final out = buildExport(
      ChatExportFormat.txt,
      characterName: 'Alice',
      messages: messages,
      now: now,
    );
    expect(out, contains('=== Alice ==='));
    expect(out, contains('[Alice · 2025-12-24 12:00:00]\n你好'));
    expect(out, contains('[我]\nhi there'));
  });

  test('md 加标题，includeDates=false 不带时间', () {
    final out = buildExport(
      ChatExportFormat.md,
      characterName: 'Alice',
      messages: messages,
      now: now,
      includeDates: false,
    );
    expect(out, startsWith('# Alice\n'));
    expect(out, contains('## Alice\n\n你好'));
    expect(out, contains('## 我\n\nhi there'));
    expect(out, isNot(contains('2025-12-24')));
  });

  test('json 可解析，字段齐全，可选去掉 send_date', () {
    final withDates = jsonDecode(
      buildExport(
        ChatExportFormat.json,
        characterName: 'Alice',
        messages: messages,
        now: now,
      ),
    ) as Map<String, Object?>;
    expect(withDates['format'], 'st-go-chat-export');
    expect(withDates['version'], 1);
    expect(withDates['exported_at'], '2025-12-25T13:31:00.000');
    final rows = withDates['messages']! as List;
    expect(rows.length, 2);
    expect((rows[0] as Map)['send_date'], '2025-12-24 12:00:00');

    final noDates = jsonDecode(
      buildExport(
        ChatExportFormat.json,
        characterName: 'Alice',
        messages: messages,
        now: now,
        includeDates: false,
      ),
    ) as Map<String, Object?>;
    expect(
      ((noDates['messages']! as List)[0] as Map).containsKey('send_date'),
      isFalse,
    );
  });

  test('文件名去掉非法字符并截断', () {
    expect(
      exportFileName(
        ChatExportFormat.txt,
        characterName: 'a/b:c*? d',
        now: now,
      ),
      'st-go-a_b_c_d-20251225-133100.txt',
    );
    expect(
      exportFileName(ChatExportFormat.json, characterName: '   ', now: now),
      'st-go-chat-20251225-133100.json',
    );
    expect(
      exportFileName(
        ChatExportFormat.md,
        characterName: '角色' * 30,
        now: now,
      ).length,
      lessThan(80),
    );
  });
}
