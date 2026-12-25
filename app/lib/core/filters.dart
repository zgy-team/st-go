import 'package:st_protocol/st_protocol.dart';

/// 本地筛选：角色列表按名字、标签、作者搜（设计稿 §3 角色列表本地搜索）。
/// 空查询原样返回；大小写不敏感。
List<CharacterCard> filterCharacters(List<CharacterCard> list, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return list;
  return [
    for (final c in list)
      if (c.name.toLowerCase().contains(q) ||
          c.creator.toLowerCase().contains(q) ||
          c.tags.any((t) => t.toLowerCase().contains(q)))
        c,
  ];
}

/// 本地筛选：对话列表按角色名或最近聊天文件名搜（不改排序，排序由调用方做）。
List<CharacterCard> filterChats(List<CharacterCard> list, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return list;
  return [
    for (final c in list)
      if (c.name.toLowerCase().contains(q) ||
          (c.chat ?? '').toLowerCase().contains(q))
        c,
  ];
}
