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

bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// 在本地快照里做不区分大小写的子串搜索（设计稿 §3 搜索聊天内消息）。
///
/// 空查询返回空表；一条消息只报第一次命中；摘要里的换行压成空格，前后截断用「…」标出。
List<MessageMatch> searchMessages(List<ChatMessage> messages, String query) {
  final needle = query.trim();
  if (needle.isEmpty) return const [];
  final lower = needle.toLowerCase();
  final results = <MessageMatch>[];
  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    if (m.mes.isEmpty) continue;
    // 换行等空白一律变成单个空格：长度不变，命中下标仍对得上。
    final flat = m.mes.replaceAll(RegExp(r'\s'), ' ');
    final at = flat.toLowerCase().indexOf(lower);
    if (at < 0) continue;
    var start = at - _snippetRadius;
    if (start < 0) start = 0;
    if (start > 0 && _isLowSurrogate(flat.codeUnitAt(start))) start++;
    var end = at + lower.length + _snippetRadius;
    if (end > flat.length) end = flat.length;
    if (end < flat.length && _isLowSurrogate(flat.codeUnitAt(end))) end--;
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
