import 'dart:convert';

import 'errors.dart';

/// 角色卡（`POST /api/characters/all` 数组元素，字段对齐 SillyTavern 1.19.0）。
class CharacterCard {
  const CharacterCard({
    required this.avatar,
    required this.name,
    this.chat,
    this.description = '',
    this.firstMes = '',
    this.personality = '',
    this.scenario = '',
    this.tags = const [],
    this.fav = false,
    this.dateLastChat = 0,
    this.chatSize = 0,
    this.creatorNotes = '',
    this.creator = '',
    this.characterVersion = '',
  });

  /// 头像文件名，例如 `Alice.png`；聊天目录名是去掉 `.png` 的部分。
  final String avatar;
  final String name;

  /// 当前/最近一次聊天文件名，**不含** `.jsonl`（SillyTavern `char.chat`）。
  final String? chat;
  final String description;
  final String firstMes;
  final String personality;
  final String scenario;
  final List<String> tags;
  final bool fav;

  /// 毫秒时间戳；0 表示没有聊天。
  final int dateLastChat;
  final int chatSize;
  final String creatorNotes;
  final String creator;
  final String characterVersion;

  factory CharacterCard.fromJson(Map<String, Object?> json) {
    final data = json['data'] is Map
        ? (json['data'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    String pick(String key) => _str(json[key]) ?? _str(data[key]) ?? '';
    final ext = data['extensions'] is Map
        ? (data['extensions'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final rawTags = json['tags'] ?? data['tags'];
    return CharacterCard(
      avatar: _str(json['avatar']) ?? '',
      name: _str(json['name']) ?? _str(data['name']) ?? '',
      chat: _nonEmpty(_str(json['chat']) ?? _str(data['chat'])),
      description: pick('description'),
      firstMes: pick('first_mes'),
      personality: pick('personality'),
      scenario: pick('scenario'),
      tags: rawTags is List ? rawTags.whereType<String>().toList() : const [],
      fav: _bool(json['fav']) || _bool(ext['fav']),
      dateLastChat: _int(json['date_last_chat']) ?? 0,
      chatSize: _int(json['chat_size']) ?? 0,
      creatorNotes: pick('creator_notes'),
      creator: pick('creator'),
      characterVersion: pick('character_version'),
    );
  }

  Map<String, Object?> toJson() => {
    'avatar': avatar,
    'name': name,
    'chat': chat,
    'description': description,
    'first_mes': firstMes,
    'personality': personality,
    'scenario': scenario,
    'tags': tags,
    'fav': fav,
    'date_last_chat': dateLastChat,
    'chat_size': chatSize,
    'creator_notes': creatorNotes,
    'creator': creator,
    'character_version': characterVersion,
  };

  String get chatDirName =>
      avatar.endsWith('.png') ? avatar.substring(0, avatar.length - 4) : avatar;
}

/// 聊天列表项（`POST /api/characters/chats` 数组元素）。
class ChatSummary {
  const ChatSummary({
    required this.fileId,
    required this.fileName,
    this.fileSize = '',
    this.chatItems = 0,
    this.mes = '',
    this.lastMes = 0,
  });

  /// 不含 `.jsonl` 的文件名。
  final String fileId;

  /// 含 `.jsonl` 的文件名。
  final String fileName;
  final String fileSize;
  final int chatItems;

  /// 最后一条消息的预览（SillyTavern 截取末尾 400 字符）。
  final String mes;

  /// 最后修改时间，毫秒。
  final int lastMes;

  factory ChatSummary.fromJson(Map<String, Object?> json) {
    final fileName = _str(json['file_name']) ?? '';
    return ChatSummary(
      fileId: _str(json['file_id']) ?? _stripJsonl(fileName),
      fileName: fileName,
      fileSize: _str(json['file_size']) ?? '',
      chatItems: _int(json['chat_items']) ?? 0,
      mes: _str(json['mes']) ?? '',
      lastMes: _int(json['last_mes']) ?? 0,
    );
  }

  Map<String, Object?> toJson() => {
    'file_id': fileId,
    'file_name': fileName,
    'file_size': fileSize,
    'chat_items': chatItems,
    'mes': mes,
    'last_mes': lastMes,
  };
}

/// 一条聊天记录（`/api/chats/get` 数组里跳过第 0 项表头后的行）。
class ChatMessage {
  const ChatMessage({
    required this.index,
    required this.name,
    required this.isUser,
    required this.sendDate,
    required this.mes,
    required this.swipeId,
    this.swipes = const [],
    this.isSystem = false,
    this.extraType = '',
    this.raw = const <String, Object?>{},
  });

  /// 在消息列表里的下标（不含表头）。
  final int index;
  final String name;
  final bool isUser;
  final String sendDate;
  final String mes;
  final int swipeId;
  final List<String> swipes;
  final bool isSystem;

  /// `extra.type`（普通/静默等），用于 contentVersion。
  final String extraType;

  /// 原始行，供缓存与后续插件对齐。
  final Map<String, Object?> raw;

  factory ChatMessage.fromJson(
    Map<String, Object?> json, {
    required int index,
  }) {
    final swipes = json['swipes'];
    final extra = json['extra'];
    return ChatMessage(
      index: index,
      name: _str(json['name']) ?? '',
      isUser: json['is_user'] == true,
      sendDate: _str(json['send_date']) ?? '',
      mes: _str(json['mes']) ?? '',
      swipeId: _int(json['swipe_id']) ?? 0,
      swipes: swipes is List ? swipes.whereType<String>().toList() : const [],
      isSystem: json['is_system'] == true,
      extraType: extra is Map ? (_str(extra['type']) ?? '') : '',
      raw: json,
    );
  }

  Map<String, Object?> toJson() => raw;
}

/// 快照不可用（插件同款）时的错误码。
const String snapshotUnavailableCode = 'SNAPSHOT_UNAVAILABLE';

/// 解析 `/api/chats/get` 返回的数组，语义对齐插件 `parseSnapshot`（model.js:2-5）：
/// - 空数组 / 非数组 / 第 0 项不是表头对象 → SNAPSHOT_UNAVAILABLE
/// - 第 0 项是带 `mes` 的消息（非表头）→ SNAPSHOT_UNAVAILABLE
/// - 跳过第 0 项，只保留 `mes` 是字符串的行
List<ChatMessage> parseSnapshot(Object? data) {
  if (data is! List || data.isEmpty) {
    throw const StException(StChannel.protocol, snapshotUnavailableCode);
  }
  final head = data.first;
  if (head is! Map || head['mes'] is String) {
    throw const StException(StChannel.protocol, snapshotUnavailableCode);
  }
  final out = <ChatMessage>[];
  for (var i = 1; i < data.length; i++) {
    final row = data[i];
    if (row is Map && row['mes'] is String) {
      out.add(
        ChatMessage.fromJson(row.cast<String, Object?>(), index: out.length),
      );
    }
  }
  return out;
}

/// 从 `/api/chats/get` 的原始响应文本解析；解析失败同样抛 SNAPSHOT_UNAVAILABLE。
List<ChatMessage> parseSnapshotJson(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const StException(StChannel.protocol, snapshotUnavailableCode);
  }
  return parseSnapshot(decoded);
}

String _stripJsonl(String name) =>
    name.endsWith('.jsonl') ? name.substring(0, name.length - 6) : name;

String? _str(Object? v) => v is String ? v : null;

String? _nonEmpty(String? v) => (v == null || v.isEmpty) ? null : v;

int? _int(Object? v) => v is int
    ? v
    : v is double
    ? v.toInt()
    : v is String
    ? int.tryParse(v)
    : null;

bool _bool(Object? v) => v == true || v == 'true';
