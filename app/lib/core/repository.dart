import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';

import 'app_db.dart';

/// 数据仓库：网络优先，失败时退回本地缓存（M1 的快照/角色缓存）。
class StRepository {
  StRepository({required this.client, required this.db});

  final SillyTavernClient client;
  final AppDb db;

  String get baseUrl => client.baseUrl;

  static String _stripJsonl(String chat) => chat.endsWith('.jsonl')
      ? chat.substring(0, chat.length - 6)
      : chat;

  // ---- 角色 ----

  Future<List<CharacterCard>> _cachedCharacters() async {
    final row = await db.loadKv('chars|$baseUrl');
    final value = row?.value;
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map) CharacterCard.fromJson(item.cast<String, Object?>()),
    ];
  }

  Future<List<CharacterCard>> loadCharacters() async {
    try {
      final list = await client.charactersAll();
      await db.saveKv(
        'chars|$baseUrl',
        [for (final c in list) c.toJson()],
      );
      return list;
    } on StException {
      final cached = await _cachedCharacters();
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  // ---- 聊天列表 ----

  Future<List<ChatSummary>> loadCharacterChats(String avatar) async {
    final key = 'chats|$baseUrl|$avatar';
    try {
      final list = await client.characterChats(avatar);
      await db.saveKv(key, [for (final c in list) c.toJson()]);
      return list;
    } on StException {
      final row = await db.loadKv(key);
      final value = row?.value;
      if (value is List) {
        return [
          for (final item in value)
            if (item is Map)
              ChatSummary.fromJson(item.cast<String, Object?>()),
        ];
      }
      rethrow;
    }
  }

  // ---- 聊天快照（读本地缓存 + 网络刷新） ----

  Future<({List<ChatMessage> messages, int fetchedAt})?> cachedChat(
    String avatar,
    String chat,
  ) {
    return db.loadSnapshot(baseUrl, avatar, _stripJsonl(chat));
  }

  Future<List<ChatMessage>> fetchChat(String avatar, String chat) async {
    final messages = await client.chatGet(avatar: avatar, chat: chat);
    await db.saveSnapshot(baseUrl, avatar, _stripJsonl(chat), messages);
    return messages;
  }
}
