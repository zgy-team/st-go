import 'package:st_protocol/st_protocol.dart';

import '../features/reader/swipe.dart';

/// 本地续读记录使用的聊天名：去掉文件扩展名，保留实际聊天名。
String normalizeChatName(String chat) =>
    chat.endsWith('.jsonl') ? chat.substring(0, chat.length - 6) : chat;

/// 某楼层是否具备可恢复的原楼身份。
///
/// 与协议 `floorRef` 同一约束：系统楼、空/过长/重复的 send_date、非法 swipe
/// 都不作为稳定身份；这类楼层只能按附近位置恢复，不能声称找回了原楼。
bool isStableReadingIdentity(List<ChatMessage> messages, int index) {
  if (index < 0 || index >= messages.length) return false;
  final m = messages[index];
  if (m.isSystem ||
      m.sendDate.trim().isEmpty ||
      m.sendDate.length > 200 ||
      m.swipeId < 0 ||
      m.swipeId > 10000) {
    return false;
  }
  return messages.where((x) => x.sendDate == m.sendDate).length == 1;
}

/// 按稳定身份在新列表中查找同一原楼；重复/空身份返回 null，绝不猜测。
int? findStableFloorIndex(
  List<ChatMessage> messages, {
  required String sendDate,
  required bool isUser,
}) {
  if (sendDate.trim().isEmpty || sendDate.length > 200) return null;
  final matches = messages.where((m) => m.sendDate == sendDate).toList();
  if (matches.length != 1) return null;
  final found = matches.single;
  if (found.isSystem ||
      found.isUser != isUser ||
      found.swipeId < 0 ||
      found.swipeId > 10000) {
    return null;
  }
  // 稳定身份是楼本身，不是创建消息时记录的旧下标：顶部插入/删除楼层后
  // `index` 字段可能尚未重排，必须返回该对象在本次快照中的实际位置。
  return messages.indexOf(found);
}

/// 一条可持久化的本地阅读进度。
///
/// 只存派生续读信息，不写回服务器聊天；所有字段都属于同一规范化服务器 +
/// 已认证账号 + 角色 + 聊天。
class ReadingProgress {
  const ReadingProgress({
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
    required this.stableIdentity,
    required this.anchorFraction,
    required this.totalFloors,
    required this.fetchedAt,
    required this.savedAt,
  });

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
  final bool stableIdentity;

  /// 锚点楼前缘在视口中的相对位置（0 顶部，1 底部）。
  final double anchorFraction;
  final int totalFloors;
  final int fetchedAt;
  final int savedAt;

  Map<String, Object?> toDbRow() => {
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
    'stable_identity': stableIdentity ? 1 : 0,
    'anchor_fraction': anchorFraction,
    'total_floors': totalFloors,
    'fetched_at': fetchedAt,
    'saved_at': savedAt,
  };

  factory ReadingProgress.fromDbRow(Map<String, Object?> row) {
    int asInt(Object? value, [int fallback = 0]) => value is int
        ? value
        : value is num
        ? value.toInt()
        : fallback;
    double asDouble(Object? value, [double fallback = 0]) =>
        value is num ? value.toDouble() : fallback;
    String asString(Object? value) => value is String ? value : '';
    return ReadingProgress(
      baseUrl: asString(row['base_url']),
      account: asString(row['account']),
      avatar: asString(row['avatar']),
      chat: asString(row['chat']),
      floorIndex: asInt(row['floor_index']),
      sendDate: asString(row['send_date']),
      isUser: asInt(row['is_user']) != 0,
      swipeId: asInt(row['swipe_id']),
      contentVersion: asString(row['content_version']),
      viewedSwipe: asInt(row['viewed_swipe']),
      viewedContentVersion: asString(row['viewed_content_version']),
      stableIdentity: asInt(row['stable_identity']) != 0,
      anchorFraction: asDouble(row['anchor_fraction']),
      totalFloors: asInt(row['total_floors']),
      fetchedAt: asInt(row['fetched_at']),
      savedAt: asInt(row['saved_at']),
    );
  }
}

/// 恢复续读记录的结果：包括安全定位到的楼层和需要告知用户的偏差。
class ReadingAnchorResolution {
  const ReadingAnchorResolution({
    required this.floor,
    required this.viewedSwipe,
    required this.alignment,
    required this.exact,
    required this.contentChanged,
    required this.viewedSwipeChanged,
    this.notice,
  });

  final int floor;

  /// 仅当保存的候选 swipe 内容仍能一一对应时返回只读覆盖下标。
  final int? viewedSwipe;
  final double alignment;

  /// 原楼身份、服务器 swipe 与查看的候选内容均与保存时一致。
  final bool exact;
  final bool contentChanged;
  final bool viewedSwipeChanged;
  final String? notice;
}

/// 在新快照中恢复阅读进度。
///
/// - 原楼有稳定身份且仍唯一存在：定位到同一楼；若内容/swipe 已更新，保留
///   同楼但丢弃失效的只读候选覆盖，并给出提示。
/// - 原楼身份不稳定、重复、已删除或改属另一发送方：按保存位置就近钳制
///   到安全范围，保留锚点比例（位置未偏移时），绝不强行跳到另一楼。
ReadingAnchorResolution resolveReadingProgress(
  ReadingProgress progress,
  List<ChatMessage> messages,
) {
  if (messages.isEmpty) {
    return const ReadingAnchorResolution(
      floor: 0,
      viewedSwipe: null,
      alignment: 0,
      exact: false,
      contentChanged: false,
      viewedSwipeChanged: false,
      notice: '这个聊天还没有消息',
    );
  }
  final savedAlignment = progress.anchorFraction.clamp(0.0, 1.0);
  final savedFloor = progress.floorIndex.clamp(0, messages.length - 1);
  if (progress.stableIdentity) {
    final found = findStableFloorIndex(
      messages,
      sendDate: progress.sendDate,
      isUser: progress.isUser,
    );
    if (found != null) {
      final target = messages[found];
      final currentVersion = contentVersion(
        mes: target.mes,
        name: target.name,
        type: target.extraType,
      );
      final contentChanged =
          target.swipeId != progress.swipeId ||
          currentVersion != progress.contentVersion;
      int? viewed;
      var viewedSwipeChanged = false;
      final shown = progress.viewedSwipe;
      if (shown < 0 || shown >= swipeTexts(target).length) {
        viewedSwipeChanged = true;
      } else {
        final shownVersion = contentVersion(
          mes: swipeText(target, shown),
          name: target.name,
          type: target.extraType,
        );
        if (shownVersion == progress.viewedContentVersion) {
          viewed = shown == initialSwipeIndex(target) ? null : shown;
        } else {
          viewedSwipeChanged = true;
        }
      }
      final exact = !contentChanged && !viewedSwipeChanged;
      String? notice;
      if (!exact) {
        notice = contentChanged
            ? '原楼内容或 swipe 已更新，已定位到同一楼'
            : '原查看的候选版本已变化，已显示当前版本';
      }
      return ReadingAnchorResolution(
        floor: found,
        viewedSwipe: viewed,
        alignment: savedAlignment,
        exact: exact,
        contentChanged: contentChanged,
        viewedSwipeChanged: viewedSwipeChanged,
        notice: notice,
      );
    }
  }
  return ReadingAnchorResolution(
    floor: savedFloor,
    viewedSwipe: null,
    alignment: savedFloor == progress.floorIndex ? savedAlignment : 0,
    exact: false,
    contentChanged: false,
    viewedSwipeChanged: false,
    notice: '原楼层已变化，已定位到附近位置，请确认',
  );
}
