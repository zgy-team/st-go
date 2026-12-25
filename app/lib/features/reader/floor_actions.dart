import 'package:st_protocol/st_protocol.dart';

import '../remote/remote_status.dart';

/// 阅读器里对某一楼可用的操作（设计稿 §6.3）。
enum FloorActionKind { edit, delete, roll, tag }

/// 一个可点的楼层操作：中文名 + 协议动作名。
class FloorActionOption {
  const FloorActionOption(this.kind, this.label, {this.hint = ''});

  final FloorActionKind kind;
  final String label;

  /// 非空表示入口禁用，并说明原因（例如柏宝绘能力未就绪）。
  final String hint;

  bool get enabled => hint.isEmpty;

  String get action => switch (kind) {
    FloorActionKind.edit => RemoteActions.edit,
    FloorActionKind.delete => RemoteActions.delete,
    FloorActionKind.roll => RemoteActions.roll,
    FloorActionKind.tag => RemoteActions.tag,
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
/// - `roll` 只给最后一楼，且用户楼不给
/// - `delete` 不给用户楼
/// - `tag` 只给尚无 tag 的助手楼；带给 [observe] 时按协议门禁用并附原因
List<FloorActionOption> availableFloorActions(
  List<ChatMessage> messages,
  int index, {
  RemoteObserve? observe,
}) {
  if (index < 0 || index >= messages.length) return const [];
  final rows = snapshotRows(messages);
  final ref = floorRef(rows, index);
  if (ref == null) return const [];
  final isLast = index == messages.length - 1;
  final tagHint = observe == null
      ? '正在确认电脑端柏宝绘状态'
      : (tagBlockReason(observe) ?? '');
  return [
    const FloorActionOption(FloorActionKind.edit, '编辑'),
    if (!ref.isUser) const FloorActionOption(FloorActionKind.delete, '删除'),
    if (isLast && !ref.isUser)
      const FloorActionOption(FloorActionKind.roll, '重 roll'),
    if (!ref.isUser && canTagFloor(messages, index))
      FloorActionOption(FloorActionKind.tag, '柏宝绘 tag', hint: tagHint),
  ];
}

/// 操作前用当前快照复核选择时保存的 ref（设计稿 §6.3）：不一致就拒绝。
bool confirmFloorRef(List<ChatMessage> messages, FloorRef ref, String action) =>
    matchesFloor(snapshotRows(messages), ref, action);
