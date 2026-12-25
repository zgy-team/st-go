import 'package:st_protocol/st_protocol.dart';

/// 阅读器里对某一楼可用的操作（设计稿 §6.3）。
enum FloorActionKind { edit, delete, roll }

/// 一个可点的楼层操作：中文名 + 协议动作名。
class FloorActionOption {
  const FloorActionOption(this.kind, this.label);

  final FloorActionKind kind;
  final String label;

  String get action => switch (kind) {
    FloorActionKind.edit => RemoteActions.edit,
    FloorActionKind.delete => RemoteActions.delete,
    FloorActionKind.roll => RemoteActions.roll,
  };
}

/// 快照行：复用 [ChatMessage.raw]，与插件 `parseSnapshot` 的过滤结果一一对应。
List<Map<String, Object?>> snapshotRows(List<ChatMessage> messages) => [
  for (final m in messages) m.raw,
];

/// 长按楼层时给哪些操作：
/// - 先要能建 `floorRef`（缺时间戳 / 重复 send_date / 系统楼都没有操作）
/// - `roll` 只给最后一楼，且用户楼不给
/// - `delete` 不给用户楼
List<FloorActionOption> availableFloorActions(
  List<ChatMessage> messages,
  int index,
) {
  if (index < 0 || index >= messages.length) return const [];
  final rows = snapshotRows(messages);
  final ref = floorRef(rows, index);
  if (ref == null) return const [];
  final isLast = index == messages.length - 1;
  return [
    const FloorActionOption(FloorActionKind.edit, '编辑'),
    if (!ref.isUser) const FloorActionOption(FloorActionKind.delete, '删除'),
    if (isLast && !ref.isUser)
      const FloorActionOption(FloorActionKind.roll, '重 roll'),
  ];
}

/// 操作前用当前快照复核选择时保存的 ref（设计稿 §6.3）：不一致就拒绝。
bool confirmFloorRef(List<ChatMessage> messages, FloorRef ref, String action) =>
    matchesFloor(snapshotRows(messages), ref, action);
