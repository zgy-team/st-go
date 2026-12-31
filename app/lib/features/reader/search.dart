import 'package:characters/characters.dart';
import 'package:st_protocol/st_protocol.dart';

/// 聊天内搜索命中：楼层号 + 一段单行摘要 + 命中位置（用来高亮）。
class MessageMatch {
  const MessageMatch({
    required this.index,
    required this.name,
    required this.snippet,
    required this.matchStart,
    required this.matchLength,
  });

  final int index;
  final String name;
  final String snippet;
  final int matchStart;
  final int matchLength;
}

const int _snippetRadius = 24;

/// 把摘要起点推到字素簇边界，避免切碎 ZWJ 表情等组合字符。
/// 若单个集群跨过命中起点，则从命中起点开始，保证命中区间可高亮。
int _alignStart(String text, int start, int matchStart) {
  if (start <= 0) return start;
  var consumed = 0;
  for (final cluster in text.characters) {
    final next = consumed + cluster.length;
    if (start < next) {
      if (start == consumed) return start;
      return next <= matchStart ? next : matchStart;
    }
    consumed = next;
    if (consumed >= start) return start;
  }
  return start;
}

/// 把摘要终点收回到字素簇边界，避免结尾留下半个表情或孤立连接符。
int _alignEnd(String text, int end, int matchEnd) {
  if (end >= text.length) return end;
  var consumed = 0;
  for (final cluster in text.characters) {
    final next = consumed + cluster.length;
    if (end <= next) {
      if (end == consumed || end == next) return end;
      return consumed >= matchEnd ? consumed : matchEnd;
    }
    consumed = next;
  }
  return end;
}

/// 查询含空白时按词匹配：词之间至少有一个空白，且间隔只能是空白。
/// 返回实际命中区间（含原有连续空白），供高亮与摘要按真实正文切片。
(int, int)? _findSpacedQuery(String text, List<String> parts) {
  var from = 0;
  while (from < text.length) {
    final start = text.indexOf(parts.first, from);
    if (start < 0) return null;
    var cursor = start + parts.first.length;
    var matched = true;
    for (var i = 1; i < parts.length; i++) {
      final next = text.indexOf(parts[i], cursor);
      if (next < 0) return null;
      final gap = text.substring(cursor, next);
      if (gap.isEmpty || gap.trim().isNotEmpty) {
        // 这处间隔含标点等非空白字符；更靠后的重复词只会在间隔里带入
        // 同样的非空白内容，因此从这个起点无法命中，换下一个首词位置。
        matched = false;
        break;
      }
      cursor = next + parts[i].length;
    }
    if (matched) return (start, cursor - start);
    from = start + 1;
  }
  return null;
}

/// 在本地快照里做不区分大小写的子串搜索（设计稿 §3 搜索聊天内消息）。
///
/// 空查询返回空表；一条消息只报第一次命中；摘要里的换行压成空格，前后截断用「…」标出。
/// 查询内的换行、制表符与连续空格都按任意空白处理（如 `alpha beta` 可命中
/// `alpha\n  beta`）；命中摘要与高亮下标仍落在实际显示正文上。
///
/// 提供 [displayText] 时，原始 `mes` 不参与筛选；是否命中、摘要和高亮位置都只
/// 取自回调返回的当前显示文本。回调返回 null（例如缺失正文）时跳过该楼。
/// 这样显示正则改写的正文、投影或清洗后新增的词都能命中，搜索也不会重新暴露
/// 思考、脚本、代码示例或被显示正则隐藏的内容。
List<MessageMatch> searchMessages(
  List<ChatMessage> messages,
  String query, {
  String? Function(ChatMessage message)? displayText,
  int? batchSize,
  void Function(List<MessageMatch> batch)? onBatch,
}) {
  if (batchSize != null && batchSize <= 0) {
    throw ArgumentError.value(batchSize, 'batchSize', 'must be positive');
  }
  final needle = query.trim();
  if (needle.isEmpty) return const [];
  final parts = [
    for (final part in needle.split(RegExp(r'\s+'))) part.toLowerCase(),
  ];
  final whitespace = RegExp(r'\s');
  final results = <MessageMatch>[];
  final pending = <MessageMatch>[];
  for (var i = 0; i < messages.length; i++) {
    final match = _searchMessageMatch(
      messages[i],
      i,
      parts,
      whitespace,
      displayText,
    );
    if (match != null) {
      results.add(match);
      if (onBatch != null) pending.add(match);
    }
    if (onBatch != null && batchSize != null && (i + 1) % batchSize == 0) {
      _flushSearchBatch(pending, onBatch);
    }
  }
  _flushSearchBatch(pending, onBatch);
  return results;
}

void _flushSearchBatch(
  List<MessageMatch> pending,
  void Function(List<MessageMatch> batch)? onBatch,
) {
  if (pending.isEmpty || onBatch == null) return;
  final batch = List<MessageMatch>.unmodifiable(pending);
  pending.clear();
  onBatch(batch);
}

MessageMatch? _searchMessageMatch(
  ChatMessage m,
  int index,
  List<String> parts,
  RegExp whitespace,
  String? Function(ChatMessage message)? displayText,
) {
  final String flat;
  final int at;
  final int matchLength;
  if (displayText == null) {
    if (m.mes.isEmpty) return null;
    // 换行等空白一律变成单个空格：长度不变，命中下标仍对得上。
    flat = m.mes.replaceAll(whitespace, ' ');
  } else {
    final shown = displayText(m);
    if (shown == null || shown.isEmpty) return null;
    flat = shown.replaceAll(whitespace, ' ');
  }
  final lowerFlat = flat.toLowerCase();
  if (parts.length == 1) {
    at = lowerFlat.indexOf(parts.first);
    matchLength = parts.first.length;
  } else {
    final match = _findSpacedQuery(lowerFlat, parts);
    at = match?.$1 ?? -1;
    matchLength = match?.$2 ?? 0;
  }
  if (at < 0) return null;
  var start = at - _snippetRadius;
  if (start < 0) start = 0;
  start = _alignStart(flat, start, at);
  var end = at + matchLength + _snippetRadius;
  if (end > flat.length) end = flat.length;
  end = _alignEnd(flat, end, at + matchLength);
  final prefix = start > 0 ? '…' : '';
  final suffix = end < flat.length ? '…' : '';
  final snippet = '$prefix${flat.substring(start, end)}$suffix';
  final name = m.name.isEmpty ? (m.isUser ? '用户' : '角色') : m.name;
  return MessageMatch(
    index: index,
    name: name,
    snippet: snippet,
    matchStart: at - start + prefix.length,
    matchLength: matchLength,
  );
}
