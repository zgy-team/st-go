import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/floor_actions.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage _msg(
  int index, {
  bool isUser = false,
  String sendDate = '',
  String mes = 'hello',
  String swipeId = '0',
  bool system = false,
}) => ChatMessage.fromJson({
  'name': isUser ? 'user' : 'Alice',
  'is_user': isUser,
  'send_date': sendDate.isEmpty ? '2025-12-24T12:00:0$index' : sendDate,
  'mes': mes,
  'swipe_id': int.tryParse(swipeId),
  'is_system': system,
  'extra': <String, Object?>{},
}, index: index);

List<FloorActionKind> _kinds(List<ChatMessage> m, int i) => [
  for (final o in availableFloorActions(m, i)) o.kind,
];

void main() {
  group('availableFloorActions 对应设计稿 §6.3', () {
    test('最后一楼是角色楼：编辑、删除、重 roll', () {
      final msgs = [_msg(0, isUser: true), _msg(1)];
      expect(_kinds(msgs, 1), [
        FloorActionKind.edit,
        FloorActionKind.delete,
        FloorActionKind.roll,
      ]);
    });

    test('非最后一楼：不给重 roll；用户楼：只给编辑', () {
      final msgs = [_msg(0), _msg(1), _msg(2, isUser: true)];
      expect(_kinds(msgs, 0), [FloorActionKind.edit, FloorActionKind.delete]);
      expect(_kinds(msgs, 2), [FloorActionKind.edit]);
    });

    test('系统楼 / 缺时间戳 / 同一 send_date 重复：没有操作', () {
      final sys = [_msg(0), _msg(1, system: true)];
      expect(availableFloorActions(sys, 1), isEmpty);

      final noDate = [
        ChatMessage.fromJson({
          'name': 'Alice',
          'is_user': false,
          'send_date': '',
          'mes': 'x',
          'extra': <String, Object?>{},
        }, index: 0),
      ];
      expect(availableFloorActions(noDate, 0), isEmpty);

      final dup = [_msg(0, sendDate: 'same'), _msg(1, sendDate: 'same')];
      expect(availableFloorActions(dup, 0), isEmpty);
    });

    test('越界下标：没有操作', () {
      expect(availableFloorActions([_msg(0)], -1), isEmpty);
      expect(availableFloorActions([_msg(0)], 3), isEmpty);
    });
  });

  group('confirmFloorRef：操作前复核', () {
    test('快照没变 → 通过；内容改了或删了一楼 → 拒绝', () {
      final msgs = [_msg(0, isUser: true), _msg(1)];
      final ref = floorRef(snapshotRows(msgs), 1)!;
      expect(confirmFloorRef(msgs, ref, RemoteActions.edit), isTrue);
      expect(confirmFloorRef(msgs, ref, RemoteActions.delete), isTrue);
      expect(confirmFloorRef(msgs, ref, RemoteActions.roll), isTrue);

      final changed = [_msg(0, isUser: true), _msg(1, mes: 'changed')];
      expect(confirmFloorRef(changed, ref, RemoteActions.edit), isFalse);

      final truncated = [_msg(0, isUser: true)];
      expect(confirmFloorRef(truncated, ref, RemoteActions.roll), isFalse);

      final nonLast = [_msg(0, isUser: true), _msg(1), _msg(2)];
      expect(confirmFloorRef(nonLast, ref, RemoteActions.roll), isFalse);
    });
  });
}
