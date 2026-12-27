import 'package:st_protocol/st_protocol.dart';

import '../features/reader/swipe.dart';
import 'reading_progress.dart';

/// 一条只保存在本机的楼层书签。
///
/// 书签记录的是原楼的稳定身份（send_date + 发送方）和可选的只读候选版本，
/// 不保存正文，也绝不写回服务器聊天。`floorIndex` 只用于兜底展示/兼容旧记录，
/// 恢复时不能单凭下标跳到另一楼。
class FloorBookmark {
  const FloorBookmark({
    this.id,
    required this.baseUrl,
    required this.account,
    required this.avatar,
    required this.chat,
    required this.floorIndex,
    required this.sendDate,
    required this.isUser,
    required this.swipeId,
    required this.contentVersion,
    required this.viewedSwipe,
    required this.viewedContentVersion,
    this.label = '',
    required this.createdAt,
    required this.updatedAt,
  });

  final int? id;
  final String baseUrl;
  final String account;
  final String avatar;
  final String chat;
  final int floorIndex;
  final String sendDate;
  final bool isUser;
  final int swipeId;
  final String contentVersion;
  final int viewedSwipe;
  final String viewedContentVersion;
  final String label;
  final int createdAt;
  final int updatedAt;

  String get displayTitle =>
      label.trim().isNotEmpty ? label.trim() : '第 ${floorIndex + 1} 楼';

  FloorBookmark copyWith({
    int? id,
    String? baseUrl,
    String? label,
    int? updatedAt,
  }) => FloorBookmark(
    id: id ?? this.id,
    baseUrl: baseUrl ?? this.baseUrl,
    account: account,
    avatar: avatar,
    chat: chat,
    floorIndex: floorIndex,
    sendDate: sendDate,
    isUser: isUser,
    swipeId: swipeId,
    contentVersion: contentVersion,
    viewedSwipe: viewedSwipe,
    viewedContentVersion: viewedContentVersion,
    label: label ?? this.label,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toDbRow() => {
    if (id != null) 'id': id,
    'base_url': baseUrl,
    'account': account,
    'avatar': avatar,
    'chat': chat,
    'floor_index': floorIndex,
    'send_date': sendDate,
    'is_user': isUser ? 1 : 0,
    'swipe_id': swipeId,
    'content_version': contentVersion,
    'viewed_swipe': viewedSwipe,
    'viewed_content_version': viewedContentVersion,
    'label': label,
    'created_at': createdAt,
    'updated_at': updatedAt,
  };

  factory FloorBookmark.fromDbRow(Map<String, Object?> row) {
    int asInt(Object? value, [int fallback = 0]) => value is int
        ? value
        : value is num
        ? value.toInt()
        : fallback;
    String asString(Object? value) => value is String ? value : '';
    return FloorBookmark(
      id: row['id'] is int ? row['id']! as int : null,
      baseUrl: asString(row['base_url']),
      account: asString(row['account']),
      avatar: asString(row['avatar']),
      chat: normalizeChatName(asString(row['chat'])),
      floorIndex: asInt(row['floor_index']),
      sendDate: asString(row['send_date']),
      isUser: asInt(row['is_user']) != 0,
      swipeId: asInt(row['swipe_id']),
      contentVersion: asString(row['content_version']),
      viewedSwipe: asInt(row['viewed_swipe']),
      viewedContentVersion: asString(row['viewed_content_version']),
      label: asString(row['label']),
      createdAt: asInt(row['created_at']),
      updatedAt: asInt(row['updated_at']),
    );
  }
}

/// 书签在新快照中的定位结果。
///
/// [floor] 为 null 表示原楼已丢失或身份不再唯一：调用方必须显示明确提示，
/// 不得换到其他楼层冒充原书签。[viewedSwipe] 仅在保存的只读候选内容仍与
/// 原版本一致时返回，否则沿用服务器当前 swipe。
class BookmarkResolution {
  const BookmarkResolution({
    required this.floor,
    required this.viewedSwipe,
    required this.exact,
    required this.contentChanged,
    required this.viewedSwipeChanged,
    required this.missing,
    this.notice,
  });

  final int? floor;
  final int? viewedSwipe;
  final bool exact;
  final bool contentChanged;
  final bool viewedSwipeChanged;
  final bool missing;
  final String? notice;
}

String _versionOf(ChatMessage m, String text) =>
    contentVersion(mes: text, name: m.name, type: m.extraType);

/// 依据稳定原楼身份恢复书签；重复身份、删除或改属用户楼都不猜测。
BookmarkResolution resolveFloorBookmark(
  FloorBookmark bookmark,
  List<ChatMessage> messages,
) {
  if (messages.isEmpty) {
    return const BookmarkResolution(
      floor: null,
      viewedSwipe: null,
      exact: false,
      contentChanged: false,
      viewedSwipeChanged: false,
      missing: true,
      notice: '原楼已不在当前聊天中，书签未跳转',
    );
  }
  final found = findStableFloorIndex(
    messages,
    sendDate: bookmark.sendDate,
    isUser: bookmark.isUser,
  );
  if (found == null) {
    final hadCandidate =
        bookmark.sendDate.trim().isNotEmpty &&
        messages.any((m) => m.sendDate == bookmark.sendDate);
    return BookmarkResolution(
      floor: null,
      viewedSwipe: null,
      exact: false,
      contentChanged: false,
      viewedSwipeChanged: false,
      missing: true,
      notice: hadCandidate ? '原楼已变化或无法确认，书签未跳转' : '原楼已不在当前聊天中，书签未跳转',
    );
  }
  final target = messages[found];
  final currentVersion = _versionOf(target, target.mes);
  final contentChanged =
      target.swipeId != bookmark.swipeId ||
      currentVersion != bookmark.contentVersion;
  int? viewed;
  var viewedSwipeChanged = false;
  final swipes = swipeTexts(target);
  final shown = bookmark.viewedSwipe;
  if (shown < 0 || shown >= swipes.length) {
    viewedSwipeChanged = true;
  } else if (_versionOf(target, swipeText(target, shown)) !=
      bookmark.viewedContentVersion) {
    viewedSwipeChanged = true;
  } else if (shown != initialSwipeIndex(target)) {
    // 只在候选内容版本仍一致时恢复只读查看；服务器当前 swipe 仍走默认显示。
    viewed = shown;
  }
  final exact = !contentChanged && !viewedSwipeChanged;
  String? notice;
  if (!exact) {
    notice = contentChanged
        ? '原楼内容或 swipe 已更新，已定位到同一楼'
        : '书签原查看的候选版本已变化，已显示当前版本';
  }
  return BookmarkResolution(
    floor: found,
    viewedSwipe: viewed,
    exact: exact,
    contentChanged: contentChanged,
    viewedSwipeChanged: viewedSwipeChanged,
    missing: false,
    notice: notice,
  );
}
