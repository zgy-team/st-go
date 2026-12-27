import 'package:st_protocol/st_protocol.dart';

import '../remote/remote_status.dart';
import 'swipe.dart';

/// 阅读器里对某一楼可用的操作（设计稿 §6.3）。
enum FloorActionKind { copy, edit, delete, roll, tag, bookmark }

/// 一个可点的楼层操作：中文名 + 协议动作名（copy 是纯本地操作，不发协议）。
class FloorActionOption {
  const FloorActionOption(this.kind, this.label, {this.hint = ''});

  final FloorActionKind kind;
  final String label;

  /// 非空表示入口禁用，并说明原因（例如柏宝绘能力未就绪）。
  final String hint;

  bool get enabled => hint.isEmpty;

  String get action => switch (kind) {
    FloorActionKind.copy => 'copy',
    FloorActionKind.edit => RemoteActions.edit,
    FloorActionKind.delete => RemoteActions.delete,
    FloorActionKind.roll => RemoteActions.roll,
    FloorActionKind.tag => RemoteActions.tag,
    // 书签是纯本地操作，不会映射到服务器协议动作。
    FloorActionKind.bookmark => 'bookmark',
  };
}

final RegExp _bbiTag = RegExp(r'</?bbi_image(?=\s|>|$)', caseSensitive: false);

/// 与插件 `manual-tag.js:canTagFloor` 对齐：只有尚无 tag 的助手正文楼可手动生成。
bool canTagFloor(List<ChatMessage> messages, int index) {
  if (index < 0 || index >= messages.length) return false;
  final m = messages[index];
  if (m.isUser || m.isSystem) return false;
  if (m.mes.trim().isEmpty) return false;
  return !_bbiTag.hasMatch(m.mes);
}

/// 快照行：复用 [ChatMessage.raw]，与插件 `parseSnapshot` 的过滤结果一一对应。
List<Map<String, Object?>> snapshotRows(List<ChatMessage> messages) => [
  for (final m in messages) m.raw,
];

/// 长按楼层时给哪些操作：
/// - 先要能建 `floorRef`（缺时间戳 / 重复 send_date / 系统楼都没有操作）
/// - `copy` 只复制当前 swipe 的原始正文，不发任何协议请求，也不校验电脑状态
/// - `roll` 只给最后一楼，且用户楼不给
/// - `delete` 不给用户楼
/// - `tag` 只给尚无 tag 的助手楼；带给 [observe] 时按协议门禁用并附原因
/// - [includeBookmark] 为 true 时额外插入纯本地书签项（默认不改变既有动作列表）；
///   书签只是本地引用，不映射到任何服务器写动作
/// - 正在查看非当前 swipe 的只读版本时，仅 [FloorActionKind.copy] 可用，
///   其他动作禁用并说明需切回原文版本
List<FloorActionOption> availableFloorActions(
  List<ChatMessage> messages,
  int index, {
  RemoteObserve? observe,
  int? viewedSwipe,
  bool isBookmarked = false,
  bool includeBookmark = false,
}) {
  if (index < 0 || index >= messages.length) return const [];
  final rows = snapshotRows(messages);
  final ref = floorRef(rows, index);
  if (ref == null) return const [];
  final readOnly = isReadOnlySwipeView(messages[index], viewedSwipe);
  final isLast = index == messages.length - 1;
  final tagHint = observe == null
      ? '正在确认电脑端柏宝绘状态'
      : (tagBlockReason(observe) ?? '');
  return [
    const FloorActionOption(FloorActionKind.copy, '复制正文'),
    if (includeBookmark)
      FloorActionOption(
        FloorActionKind.bookmark,
        isBookmarked ? '移除书签' : '加入书签',
      ),
    FloorActionOption(
      FloorActionKind.edit,
      '编辑',
      hint: readOnly ? readOnlySwipeHint : '',
    ),
    if (!ref.isUser)
      FloorActionOption(
        FloorActionKind.delete,
        '删除',
        hint: readOnly ? readOnlySwipeHint : '',
      ),
    if (isLast && !ref.isUser)
      FloorActionOption(
        FloorActionKind.roll,
        '重 roll',
        hint: readOnly ? readOnlySwipeHint : '',
      ),
    if (!ref.isUser && canTagFloor(messages, index))
      FloorActionOption(
        FloorActionKind.tag,
        '柏宝绘 tag',
        hint: readOnly ? readOnlySwipeHint : tagHint,
      ),
  ];
}

/// 操作前用当前快照复核选择时保存的 ref（设计稿 §6.3）：不一致就拒绝。
bool confirmFloorRef(List<ChatMessage> messages, FloorRef ref, String action) =>
    matchesFloor(snapshotRows(messages), ref, action);
