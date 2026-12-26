import 'dart:convert';

import 'package:st_protocol/st_protocol.dart';

/// 聊天导出格式（只写本地文件 / 剪贴板，不上传）。
enum ChatExportFormat { txt, md, json }

/// 生成导出内容。`includeDates=false` 时不带时间戳（脱敏选项）。
String buildExport(
  ChatExportFormat format, {
  required String characterName,
  required List<ChatMessage> messages,
  DateTime? now,
  bool includeDates = true,
}) {
  final stamp = now ?? DateTime.now();
  switch (format) {
    case ChatExportFormat.txt:
      final sb = StringBuffer()
        ..writeln('=== $characterName ===')
        ..writeln();
      for (final m in messages) {
        final who = m.isUser ? '我' : m.name;
        final head = includeDates && m.sendDate.isNotEmpty
            ? '$who · ${m.sendDate}'
            : who;
        sb
          ..writeln('[$head]')
          ..writeln(m.mes)
          ..writeln();
      }
      return '${sb.toString().trimRight()}\n';
    case ChatExportFormat.md:
      final sb = StringBuffer()
        ..writeln('# $characterName')
        ..writeln();
      for (final m in messages) {
        final who = m.isUser ? '我' : m.name;
        final head = includeDates && m.sendDate.isNotEmpty
            ? '$who · ${m.sendDate}'
            : who;
        sb
          ..writeln('## $head')
          ..writeln()
          ..writeln(m.mes)
          ..writeln();
      }
      return '${sb.toString().trimRight()}\n';
    case ChatExportFormat.json:
      final rows = <Map<String, Object?>>[];
      for (final m in messages) {
        rows.add({
          'index': m.index,
          'name': m.name,
          'is_user': m.isUser,
          if (includeDates) 'send_date': m.sendDate,
          'mes': m.mes,
          'swipe_id': m.swipeId,
        });
      }
      return const JsonEncoder.withIndent('  ').convert({
        'format': 'st-go-chat-export',
        'version': 1,
        'character': characterName,
        if (includeDates) 'exported_at': stamp.toIso8601String(),
        'messages': rows,
      });
  }
}

/// 系统分享时用的 MIME 类型。
String exportMimeType(ChatExportFormat format) => switch (format) {
  ChatExportFormat.txt => 'text/plain',
  ChatExportFormat.md => 'text/markdown',
  ChatExportFormat.json => 'application/json',
};

/// 导出文件名：`st-go-角色-20261225-133100.txt`，非法字符换 `_`。
String exportFileName(
  ChatExportFormat format, {
  required String characterName,
  DateTime? now,
  bool includeDates = true,
}) {
  final safe = characterName
      .replaceAll(RegExp(r'[^A-Za-z0-9\u4e00-\u9fff_-]'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final trimmed = safe.length > 40 ? safe.substring(0, 40) : safe;
  final base = trimmed.isEmpty ? 'chat' : trimmed;
  if (!includeDates) return 'st-go-$base.${format.name}';
  final t = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final ts =
      '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
  return 'st-go-$base-$ts.${format.name}';
}
