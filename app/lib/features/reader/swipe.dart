import 'dart:convert';

import 'package:st_protocol/st_protocol.dart';

/// 楼层 swipe 只读切换（设计稿 §3 P1）：只改本地显示，不回写酒馆当前 swipe。

/// 可浏览的候选文本；没有 swipes（或只有一个）时只有 mes 一条。
List<String> swipeTexts(ChatMessage m) {
  if (m.swipes.length > 1) return m.swipes;
  return [m.mes];
}

/// 初始显示下标：优先图里的 swipe_id，越界夹到范围内。
int initialSwipeIndex(ChatMessage m) {
  final n = swipeTexts(m).length;
  if (n <= 1) return 0;
  final id = m.swipeId;
  if (id < 0) return 0;
  if (id >= n) return n - 1;
  return id;
}

/// 翻一步，夹在 [0, n-1]。
int shiftSwipe(ChatMessage m, int current, int delta) {
  final n = swipeTexts(m).length;
  if (n <= 1) return 0;
  var next = current + delta;
  if (next < 0) next = 0;
  if (next >= n) next = n - 1;
  return next;
}

/// 当前下标要渲染的文本；越界时退回 mes。
String swipeText(ChatMessage m, int index) {
  final texts = swipeTexts(m);
  if (index < 0 || index >= texts.length) return m.mes;
  return texts[index];
}

/// `extra.display_text` 是酒馆的显示层覆盖文本，仅当它是非空字符串时有效。
String? displayTextOverride(ChatMessage m) {
  final extra = m.raw['extra'];
  if (extra is! Map) return null;
  final text = extra['display_text'];
  if (text is! String || text.isEmpty) return null;
  return text;
}

/// 当前展示来源：服务器活跃 swipe 可使用其显示层覆盖文本。
///
/// `extra.display_text` 是 message 级字段，只属于服务器 `swipe_id` 指向的
/// 当前版本；本地只读浏览其他 swipe、swipe_id 越界或显示层文本无效时，
/// 仍显示原始候选文本。原始 `mes` 永远不被改写，供编辑、写入、指纹、
/// 原文导出与 BBI prompt 匹配使用。
String displayTextFor(ChatMessage m, int shown) {
  final original = swipeText(m, shown);
  if (shown != initialSwipeIndex(m) || shown != m.swipeId) return original;
  return displayTextOverride(m) ?? original;
}

/// 只读候选版本下，楼层写操作的统一禁用提示。
const readOnlySwipeHint = '当前查看的是只读版本，切回原文版本后才能操作';

/// 当前显示的是否不是服务器 `swipe_id` 指向的当前版本。
///
/// `viewedSwipe == null` 表示沿用服务器当前版本；任何与当前版本不同的
/// 下标都只是本地浏览的只读候选，不能把写动作套到服务器当前 swipe 上。
bool isReadOnlySwipeView(ChatMessage m, int? viewedSwipe) =>
    viewedSwipe != null && viewedSwipe != initialSwipeIndex(m);

/// 快照替换后把只读 swipe 选择迁到同一楼的新下标。
///
/// 楼层没有协议级唯一 ID；这里只做可证明的一对一匹配，宁可不保留本地
/// 视图也绝不把它套到另一楼：
/// 1. 发送时间非空且在旧/新列表中各自唯一：按发送时间 + isUser 匹配，
///    编辑正文、追加 swipe 或迟到图片都不丢选择；
/// 2. 否则按完整楼层内容指纹（忽略下标、键序）在两侧唯一时匹配；
/// 3. 仍未匹配时仅允许同下标且完整指纹相等（重复内容的保守兜底）。
///
/// 目标楼的可浏览 swipe 数量不足时丢弃该覆盖，由默认 swipe 接管。
Map<int, int> remapSwipeViews({
  required List<ChatMessage> oldMessages,
  required List<ChatMessage> newMessages,
  required Map<int, int> views,
}) {
  if (views.isEmpty) return <int, int>{};

  final oldByIndex = <int, ChatMessage>{
    for (final m in oldMessages) m.index: m,
  };
  final newByIndex = <int, ChatMessage>{
    for (final m in newMessages) m.index: m,
  };
  final targets = <int, int>{};
  final usedNew = <int>{};

  void claim(int oldIndex, int newIndex) {
    if (targets.containsKey(oldIndex) || usedNew.contains(newIndex)) return;
    targets[oldIndex] = newIndex;
    usedNew.add(newIndex);
  }

  final oldUniqueDates = _uniqueDateIndexes(oldMessages);
  final newUniqueDates = _uniqueDateIndexes(newMessages);
  for (final oldIndex in views.keys) {
    final oldMessage = oldByIndex[oldIndex];
    if (oldMessage == null || oldMessage.sendDate.trim().isEmpty) continue;
    if (oldUniqueDates[oldMessage.sendDate] != oldIndex) continue;
    final newIndex = newUniqueDates[oldMessage.sendDate];
    if (newIndex == null) continue;
    final newMessage = newByIndex[newIndex];
    if (newMessage == null || newMessage.isUser != oldMessage.isUser) continue;
    claim(oldIndex, newIndex);
  }

  final unresolved = views.keys
      .where(
        (index) => !targets.containsKey(index) && oldByIndex[index] != null,
      )
      .toList(growable: false);
  if (unresolved.isNotEmpty) {
    final oldUniqueFingerprints = _uniqueFingerprints(oldMessages);
    final newUniqueFingerprints = _uniqueFingerprints(newMessages);
    for (final oldIndex in unresolved) {
      final oldMessage = oldByIndex[oldIndex];
      if (oldMessage == null) continue;
      final fingerprint = _fingerprint(oldMessage);
      if (oldUniqueFingerprints[fingerprint] != oldIndex) continue;
      final newIndex = newUniqueFingerprints[fingerprint];
      if (newIndex != null) claim(oldIndex, newIndex);
    }
    for (final oldIndex in unresolved) {
      if (targets.containsKey(oldIndex) || usedNew.contains(oldIndex)) continue;
      final oldMessage = oldByIndex[oldIndex];
      final newMessage = newByIndex[oldIndex];
      if (oldMessage == null || newMessage == null) continue;
      if (_fingerprint(oldMessage) != _fingerprint(newMessage)) continue;
      claim(oldIndex, oldIndex);
    }
  }

  final remapped = <int, int>{};
  for (final entry in views.entries) {
    final newIndex = targets[entry.key];
    if (newIndex == null) continue;
    final newMessage = newByIndex[newIndex];
    if (newMessage == null) continue;
    if (entry.value < 0 || entry.value >= swipeTexts(newMessage).length) {
      continue;
    }
    remapped[newIndex] = entry.value;
  }
  return remapped;
}

/// 只在某发送时间于本列表中恰好出现一次时记录其楼层下标。
Map<String, int> _uniqueDateIndexes(List<ChatMessage> messages) {
  final counts = <String, int>{};
  final indexes = <String, int>{};
  for (final m in messages) {
    final date = m.sendDate;
    if (date.trim().isEmpty) continue;
    counts[date] = (counts[date] ?? 0) + 1;
    indexes[date] = m.index;
  }
  return {
    for (final entry in indexes.entries)
      if (counts[entry.key] == 1) entry.key: entry.value,
  };
}

/// 只保留本列表中恰好出现一次的完整指纹，值为其楼层下标。
Map<String, int> _uniqueFingerprints(List<ChatMessage> messages) {
  final counts = <String, int>{};
  final indexes = <String, int>{};
  for (final m in messages) {
    final fp = _fingerprint(m);
    counts[fp] = (counts[fp] ?? 0) + 1;
    indexes[fp] = m.index;
  }
  return {
    for (final entry in indexes.entries)
      if (counts[entry.key] == 1) entry.key: entry.value,
  };
}

String _fingerprint(ChatMessage m) {
  final raw = <Object?, Object?>{
    for (final entry in m.raw.entries)
      if (entry.key != 'index') entry.key: entry.value,
  };
  final payload = <String, Object?>{
    'name': m.name,
    'is_user': m.isUser,
    'send_date': m.sendDate,
    'mes': m.mes,
    'swipe_id': m.swipeId,
    'swipes': m.swipes,
    'is_system': m.isSystem,
    'extra_type': m.extraType,
    'raw': raw,
  };
  try {
    return jsonEncode(_canonical(payload));
  } on Object {
    return '${m.name}|${m.isUser}|${m.sendDate}|${m.mes}|'
        '${m.swipeId}|${m.swipes.join('\u0001')}|${m.isSystem}|'
        '${m.extraType}|$raw';
  }
}

Object? _canonical(Object? value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort((a, b) => '${a.key}'.compareTo('${b.key}'));
    return [
      for (final entry in entries) ['${entry.key}', _canonical(entry.value)],
    ];
  }
  if (value is Iterable) {
    return [for (final item in value) _canonical(item)];
  }
  return value;
}
