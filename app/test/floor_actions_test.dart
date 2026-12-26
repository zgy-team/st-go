import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/floor_actions.dart';
import 'package:st_go/features/reader/swipe.dart';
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

ChatMessage _swipeMsg(int index, {bool isUser = false, int swipeId = 0}) =>
    ChatMessage.fromJson({
      'name': isUser ? 'user' : 'Alice',
      'is_user': isUser,
      'send_date': '2025-12-24T12:00:0$index',
      'mes': '当前原文',
      'swipe_id': swipeId,
      'swipes': ['当前原文', '只读候选正文'],
      'is_system': false,
      'extra': <String, Object?>{},
    }, index: index);

List<FloorActionKind> _kinds(List<ChatMessage> m, int i) => [
  for (final o in availableFloorActions(m, i)) o.kind,
];

RemoteObserve _tagObserve({int tagProtocol = 2, String? tagStatus = 'ready'}) =>
    RemoteObserve(
      epoch: 'e-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      tagProtocol: tagProtocol,
      tagStatus: tagStatus,
    );

void main() {
  group('availableFloorActions 对应设计稿 §6.3', () {
    test('最后一楼是角色楼：复制、编辑、删除、重 roll、手动 tag', () {
      final msgs = [_msg(0, isUser: true), _msg(1)];
      expect(_kinds(msgs, 1), const [
        FloorActionKind.copy,
        FloorActionKind.edit,
        FloorActionKind.delete,
        FloorActionKind.roll,
        FloorActionKind.tag,
      ]);
    });

    test('非最后一楼：不给重 roll；用户楼：只给编辑', () {
      final msgs = [_msg(0), _msg(1), _msg(2, isUser: true)];
      expect(_kinds(msgs, 0), const [
        FloorActionKind.copy,
        FloorActionKind.edit,
        FloorActionKind.delete,
        FloorActionKind.tag,
      ]);
      expect(_kinds(msgs, 2), const [
        FloorActionKind.copy,
        FloorActionKind.edit,
      ]);
    });

    test('已有 bbi_image 标签（含大小写/闭合/带属性）的助手楼不给手动 tag', () {
      for (final mes in [
        '正文\n<bbi_image prompt="x" />',
        '正文 <BBI_IMAGE prompt="x">',
        '正文</bbi_image>',
      ]) {
        final msgs = [_msg(0, isUser: true), _msg(1, mes: mes)];
        expect(
          _kinds(msgs, 1),
          isNot(contains(FloorActionKind.tag)),
          reason: mes,
        );
      }
      // 只是普通文本/未闭合标签名不同，不应误伤。
      final plain = [_msg(0, isUser: true), _msg(1, mes: '文中提到 bbi_imagex')];
      expect(_kinds(plain, 1), contains(FloorActionKind.tag));
    });

    test('手动 tag 的可用性跟随 observe（能力门只禁用 tag，不影响其他操作）', () {
      final msgs = [_msg(0, isUser: true), _msg(1)];

      FloorActionOption tagOf(RemoteObserve? observe) => availableFloorActions(
        msgs,
        1,
        observe: observe,
      ).singleWhere((o) => o.kind == FloorActionKind.tag);

      final noObserve = tagOf(null);
      expect(noObserve.enabled, isFalse);
      expect(noObserve.hint, isNotEmpty);

      expect(tagOf(_tagObserve()).enabled, isTrue);
      expect(tagOf(_tagObserve()).hint, isEmpty);

      final oldProto = tagOf(_tagObserve(tagProtocol: 1));
      expect(oldProto.enabled, isFalse);
      expect(oldProto.hint, contains('协议版本'));

      for (final status in [
        null,
        'TAG_PLUGIN_MISSING',
        'TAG_PLUGIN_VERSION',
        'TAG_PLUGIN_DISABLED',
        'TAG_AUTO_SETTINGS',
      ]) {
        final o = tagOf(_tagObserve(tagStatus: status));
        expect(o.enabled, isFalse, reason: '$status');
        expect(o.hint, isNotEmpty, reason: '$status');
      }

      // tag 被禁用时其他动作仍可用。
      final disabled = availableFloorActions(
        msgs,
        1,
        observe: _tagObserve(tagStatus: 'TAG_PLUGIN_MISSING'),
      );
      expect(
        disabled
            .where((o) => o.kind != FloorActionKind.tag)
            .every((o) => o.enabled),
        isTrue,
      );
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

    test('复制正文是纯本地操作：不依赖柏宝绘状态且不属于远端 action', () {
      final msgs = [_msg(0)];
      final options = availableFloorActions(
        msgs,
        0,
        observe: _tagObserve(tagStatus: 'TAG_PLUGIN_MISSING'),
      );
      final copy = options.singleWhere((o) => o.kind == FloorActionKind.copy);
      expect(copy.label, '复制正文');
      expect(copy.enabled, isTrue);
      expect(copy.action, 'copy');
      expect(RemoteActions.all, isNot(contains(copy.action)));
    });

    test('只读候选 swipe：只开放复制，编辑/删除/重 roll/tag 均禁用并说明原因', () {
      final msgs = [_swipeMsg(0)];
      final options = availableFloorActions(
        msgs,
        0,
        observe: _tagObserve(),
        viewedSwipe: 1,
      );
      final copy = options.singleWhere((o) => o.kind == FloorActionKind.copy);
      expect(copy.enabled, isTrue);
      for (final kind in [
        FloorActionKind.edit,
        FloorActionKind.delete,
        FloorActionKind.roll,
        FloorActionKind.tag,
      ]) {
        final option = options.singleWhere((o) => o.kind == kind);
        expect(option.enabled, isFalse, reason: '$kind');
        expect(option.hint, readOnlySwipeHint, reason: '$kind');
      }
      expect(isReadOnlySwipeView(msgs[0], 1), isTrue);
      expect(isReadOnlySwipeView(msgs[0], 0), isFalse);
      expect(isReadOnlySwipeView(msgs[0], null), isFalse);
    });

    test('只读候选 swipe：用户楼的编辑也禁用，复制仍可用', () {
      final msgs = [_swipeMsg(0, isUser: true)];
      final options = availableFloorActions(msgs, 0, viewedSwipe: 1);
      expect(options.map((o) => o.kind), const [
        FloorActionKind.copy,
        FloorActionKind.edit,
      ]);
      expect(options.first.enabled, isTrue);
      expect(options.last.enabled, isFalse);
      expect(options.last.hint, readOnlySwipeHint);
    });

    test('未指定或等于服务器当前 swipe：写动作保持原有可用状态', () {
      final msgs = [_swipeMsg(0, swipeId: 1)];
      for (final viewedSwipe in [null, 1]) {
        final options = availableFloorActions(
          msgs,
          0,
          observe: _tagObserve(),
          viewedSwipe: viewedSwipe,
        );
        for (final kind in [
          FloorActionKind.edit,
          FloorActionKind.delete,
          FloorActionKind.roll,
          FloorActionKind.tag,
        ]) {
          final option = options.singleWhere((o) => o.kind == kind);
          expect(option.enabled, isTrue, reason: '$viewedSwipe $kind');
          expect(option.hint, isEmpty, reason: '$viewedSwipe $kind');
        }
      }
    });
  });

  group('confirmFloorRef：操作前复核', () {
    test('快照没变 → 通过；内容改了或删了一楼 → 拒绝', () {
      final msgs = [_msg(0, isUser: true), _msg(1)];
      final ref = floorRef(snapshotRows(msgs), 1)!;
      expect(confirmFloorRef(msgs, ref, RemoteActions.edit), isTrue);
      expect(confirmFloorRef(msgs, ref, RemoteActions.delete), isTrue);
      expect(confirmFloorRef(msgs, ref, RemoteActions.roll), isTrue);
      expect(confirmFloorRef(msgs, ref, RemoteActions.tag), isTrue);

      final changed = [_msg(0, isUser: true), _msg(1, mes: 'changed')];
      expect(confirmFloorRef(changed, ref, RemoteActions.edit), isFalse);
      expect(confirmFloorRef(changed, ref, RemoteActions.tag), isFalse);

      final truncated = [_msg(0, isUser: true)];
      expect(confirmFloorRef(truncated, ref, RemoteActions.roll), isFalse);

      final nonLast = [_msg(0, isUser: true), _msg(1), _msg(2)];
      expect(confirmFloorRef(nonLast, ref, RemoteActions.roll), isFalse);
    });
  });

  group('canTagFloor 与插件 manual-tag.js 对齐', () {
    test('仅非空、非用户、非系统的无 tag 助手楼可生成', () {
      expect(canTagFloor([_msg(0)], 0), isTrue);
      expect(canTagFloor([_msg(0, isUser: true)], 0), isFalse);
      expect(canTagFloor([_msg(0, system: true)], 0), isFalse);
      expect(canTagFloor([_msg(0, mes: '   \n ')], 0), isFalse);
      expect(
        canTagFloor([_msg(0, mes: '<bbi_image prompt="x"/>')], 0),
        isFalse,
      );
      expect(canTagFloor([_msg(0)], -1), isFalse);
      expect(canTagFloor([_msg(0)], 1), isFalse);
    });
  });
}
