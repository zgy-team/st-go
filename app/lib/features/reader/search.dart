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

/// 在本地快照里做不区分大小写的子串搜索（设计稿 §3 搜索聊天内消息）。
///
/// 空查询返回空表；一条消息只报第一次命中；摘要里的换行压成空格，前后截断用「…」标出。
///
/// 提供 [displayText] 时，原始 `mes` 只用于预筛候选楼层；是否命中、摘要和高亮
/// 位置都只取自回调返回的当前显示文本。回调返回 null（例如缺失正文）时跳过该楼。
/// 这样搜索不会重新暴露思考、脚本、代码示例或被显示正则隐藏的内容。
/// 为避免每次按键都投影整个聊天，显示正则“新增”且原文中不存在的词不在预筛范围。
List<MessageMatch> searchMessages(
  List<ChatMessage> messages,
  String query, {
  String? Function(ChatMessage message)? displayText,
}) {
  final needle = query.trim();
  if (needle.isEmpty) return const [];
  final lower = needle.toLowerCase();
  final whitespace = RegExp(r'\s');
  final results = <MessageMatch>[];
  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    if (m.mes.isEmpty) continue;
    // 换行等空白一律变成单个空格：长度不变，命中下标仍对得上。
    final rawFlat = m.mes.replaceAll(whitespace, ' ');
    final rawAt = rawFlat.toLowerCase().indexOf(lower);
    if (rawAt < 0) continue;
    final String flat;
    final int at;
    if (displayText == null) {
      flat = rawFlat;
      at = rawAt;
    } else {
      final shown = displayText(m);
      if (shown == null || shown.isEmpty) continue;
      flat = shown.replaceAll(whitespace, ' ');
      at = flat.toLowerCase().indexOf(lower);
      if (at < 0) continue;
    }
    var start = at - _snippetRadius;
    if (start < 0) start = 0;
    start = _alignStart(flat, start, at);
    var end = at + lower.length + _snippetRadius;
    if (end > flat.length) end = flat.length;
    end = _alignEnd(flat, end, at + lower.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < flat.length ? '…' : '';
    final snippet = '$prefix${flat.substring(start, end)}$suffix';
    final name = m.name.isEmpty ? (m.isUser ? '用户' : '角色') : m.name;
    results.add(
      MessageMatch(
        index: i,
        name: name,
        snippet: snippet,
        matchStart: at - start + prefix.length,
        matchLength: lower.length,
      ),
    );
  }
  return results;
}
