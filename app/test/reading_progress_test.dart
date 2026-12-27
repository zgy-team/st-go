import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_protocol/st_protocol.dart';

import 'package:st_go/features/reader/swipe.dart';

ChatMessage _m(
  int index, {
  String? date,
  String mes = '',
  bool user = false,
  int swipeId = 0,
  List<String> swipes = const [],
  bool system = false,
}) => ChatMessage(
  index: index,
  name: user ? 'You' : 'Alice',
  isUser: user,
  sendDate: date ?? 'floor-$index',
  mes: mes,
  swipeId: swipeId,
  swipes: swipes,
  isSystem: system,
  raw: {
    'mes': mes,
    'name': user ? 'You' : 'Alice',
    'send_date': date ?? 'floor-$index',
  },
);

ReadingProgress _p(
  int floorIndex, {
  String date = '',
  bool user = false,
  int swipeId = 0,
  String version = '',
  int viewedSwipe = 0,
  String viewedVersion = '',
  bool stable = true,
  double fraction = 0.25,
  String chat = 'chat1',
  String account = 'alice',
}) => ReadingProgress(
  baseUrl: 'https://chat.example',
  account: account,
  avatar: 'alice.png',
  chat: chat,
  floorIndex: floorIndex,
  sendDate: date,
  isUser: user,
  swipeId: swipeId,
  contentVersion: version,
  viewedSwipe: viewedSwipe,
  viewedContentVersion: viewedVersion,
  stableIdentity: stable,
  anchorFraction: fraction,
  totalFloors: 10,
  fetchedAt: 5,
  savedAt: 10,
);

ReadingProgress _capture(List<ChatMessage> messages, int index, {int? viewed}) {
  final m = messages[index];
  final shown = viewed ?? initialSwipeIndex(m);
  return _p(
    m.index,
    date: m.sendDate,
    user: m.isUser,
    swipeId: m.swipeId,
    version: contentVersion(mes: m.mes, name: m.name, type: m.extraType),
    viewedSwipe: shown,
    viewedVersion: contentVersion(
      mes: swipeText(m, shown),
      name: m.name,
      type: m.extraType,
    ),
    stable: isStableReadingIdentity(messages, index),
  );
}

void main() {
  group('reading progress identity', () {
    test('normalize strips only a trailing chat extension', () {
      expect(normalizeChatName('chat1.jsonl'), 'chat1');
      expect(normalizeChatName('chat.jsonl.jsonl'), 'chat.jsonl');
      expect(normalizeChatName('群聊.json'), '群聊.json');
    });

    test(
      'stable identity rejects system, empty, overlong and duplicate dates',
      () {
        final ok = _m(0, date: 'unique', mes: 'a');
        expect(isStableReadingIdentity([ok], 0), isTrue);
        expect(
          isStableReadingIdentity([ok, _m(1, date: 'unique')], 0),
          isFalse,
        );
        expect(isStableReadingIdentity([_m(0, date: '')], 0), isFalse);
        expect(isStableReadingIdentity([_m(0, date: 'x' * 201)], 0), isFalse);
        expect(
          isStableReadingIdentity([_m(0, date: 's', system: true)], 0),
          isFalse,
        );
        expect(isStableReadingIdentity([ok], 1), isFalse);
        expect(isStableReadingIdentity([_m(0, swipeId: -1)], 0), isFalse);
        expect(isStableReadingIdentity([_m(0, swipeId: 10001)], 0), isFalse);
      },
    );

    test(
      'findStableFloorIndex never guesses on duplicate or sender mismatch',
      () {
        final list = [
          _m(0, date: 'dup'),
          _m(1, date: 'dup'),
          _m(2, date: 'ok'),
        ];
        expect(
          findStableFloorIndex(list, sendDate: 'dup', isUser: false),
          isNull,
        );
        expect(findStableFloorIndex(list, sendDate: 'ok', isUser: false), 2);
        // 顶部插入新楼时，旧消息对象上的 index 字段可能仍保留创建时下标；
        // 结果必须是它在新快照中的真实位置，而不是过期字段。
        final shiftedOnce = list[2];
        final listWithStaleField = [_m(0, date: 'before'), shiftedOnce];
        expect(
          findStableFloorIndex(
            listWithStaleField,
            sendDate: 'ok',
            isUser: false,
          ),
          1,
        );
        expect(
          findStableFloorIndex(
            [_m(0, date: 'ok', swipeId: -1)],
            sendDate: 'ok',
            isUser: false,
          ),
          isNull,
        );
        expect(
          findStableFloorIndex(
            [_m(0, date: 'ok', swipeId: 10001)],
            sendDate: 'ok',
            isUser: false,
          ),
          isNull,
        );
        expect(
          findStableFloorIndex(list, sendDate: 'ok', isUser: true),
          isNull,
        );
        expect(
          findStableFloorIndex(list, sendDate: 'missing', isUser: false),
          isNull,
        );
      },
    );
  });

  group('resolveReadingProgress', () {
    test('keeps original floor when new floors are inserted above or removed below', () {
      final old = List.generate(6, (i) => _m(i, mes: 'text $i'));
      final saved = _capture(old, 3);
      final insertedAbove = [
        _m(0, date: 'new-a', mes: 'new'),
        _m(1, date: 'new-b', mes: 'new'),
        for (var i = 0; i < old.length; i++)
          _m(i + 2, date: old[i].sendDate, mes: old[i].mes),
      ];
      final afterInsert = resolveReadingProgress(saved, insertedAbove);
      expect(afterInsert.floor, 5);
      expect(afterInsert.exact, isTrue);
      expect(afterInsert.contentChanged, isFalse);
      expect(afterInsert.notice, isNull);
      expect(afterInsert.alignment, 0.25);

      final deletedBelow = old
          .sublist(0, 4)
          .map((m) => _m(m.index, date: m.sendDate, mes: m.mes))
          .toList();
      final afterDelete = resolveReadingProgress(saved, deletedBelow);
      expect(afterDelete.floor, 3);
      expect(afterDelete.exact, isTrue);
    });

    test('deleted, duplicate or unstable original floor falls back nearby with notice', () {
      final old = List.generate(5, (i) => _m(i, mes: 'text $i'));
      final saved = _capture(old, 3);
      final removed = old
          .where((m) => m.index != 3)
          .map((m) => _m(m.index, date: m.sendDate, mes: m.mes))
          .toList();
      final afterRemove = resolveReadingProgress(saved, removed);
      expect(afterRemove.floor, 3);
      expect(afterRemove.exact, isFalse);
      expect(afterRemove.notice, '原楼层已变化，已定位到附近位置，请确认');
      expect(afterRemove.alignment, 0.25);

      final duplicates = [
        for (final m in old)
          _m(m.index, date: m.index == 3 ? 'floor-2' : m.sendDate, mes: m.mes),
      ];
      final dupResolved = resolveReadingProgress(saved, duplicates);
      expect(dupResolved.exact, isFalse);
      expect(dupResolved.floor, 3);

      final short = old.sublist(0, 2);
      final clamp = resolveReadingProgress(saved, short);
      expect(clamp.floor, 1);
      expect(clamp.exact, isFalse);
      expect(clamp.alignment, 0);

      final empty = resolveReadingProgress(saved, const []);
      expect(empty.floor, 0);
      expect(empty.notice, '这个聊天还没有消息');
    });

    test('content edit keeps same floor and reports changed content', () {
      final old = List.generate(4, (i) => _m(i, mes: 'text $i'));
      final saved = _capture(old, 2);
      final edited = [
        for (final m in old)
          _m(m.index, date: m.sendDate, mes: m.index == 2 ? 'edited' : m.mes),
      ];
      final r = resolveReadingProgress(saved, edited);
      expect(r.floor, 2);
      expect(r.exact, isFalse);
      expect(r.contentChanged, isTrue);
      expect(r.viewedSwipe, isNull);
      expect(r.notice, '原楼内容或 swipe 已更新，已定位到同一楼');
    });

    test(
      'readonly swipe view survives unchanged and drops when candidate changed',
      () {
        final old = [
          _m(0, date: 'd0', mes: 'v0', swipeId: 0, swipes: ['v0', 'v1']),
          _m(1, date: 'd1', mes: 'a'),
        ];
        final saved = _capture(old, 0, viewed: 1);
        expect(saved.viewedSwipe, 1);
        final same = resolveReadingProgress(saved, old);
        expect(same.floor, 0);
        expect(same.viewedSwipe, 1);
        expect(same.exact, isTrue);

        final candidateEdited = [
          _m(0, date: 'd0', mes: 'v0', swipeId: 0, swipes: ['v0', 'changed']),
          _m(1, date: 'd1', mes: 'a'),
        ];
        final edited = resolveReadingProgress(saved, candidateEdited);
        expect(edited.floor, 0);
        expect(edited.exact, isFalse);
        expect(edited.viewedSwipe, isNull);
        expect(edited.viewedSwipeChanged, isTrue);
        expect(edited.contentChanged, isFalse);
        expect(edited.notice, '原查看的候选版本已变化，已显示当前版本');

        final fewer = [
          _m(0, date: 'd0', mes: 'v0', swipeId: 0, swipes: ['v0']),
          _m(1, date: 'd1', mes: 'a'),
        ];
        expect(resolveReadingProgress(saved, fewer).viewedSwipeChanged, isTrue);
      },
    );

    test('server current swipe change reported even if viewed candidate text remains', () {
      final old = [
        _m(0, date: 'd0', mes: 'v0', swipeId: 0, swipes: ['v0', 'v1']),
        _m(1, date: 'd1', mes: 'a'),
      ];
      final saved = _capture(old, 0, viewed: 1);
      final switched = [
        _m(0, date: 'd0', mes: 'v1', swipeId: 1, swipes: ['v0', 'v1']),
        _m(1, date: 'd1', mes: 'a'),
      ];
      final r = resolveReadingProgress(saved, switched);
      expect(r.floor, 0);
      // 新服务器当前版本正好等于保存的候选内容：不再需要只读覆盖。
      expect(r.viewedSwipe, isNull);
      expect(r.contentChanged, isTrue);
      expect(r.exact, isFalse);
    });

    test(
      'unstable saved identity clamps instead of matching another duplicate',
      () {
        final saved = _p(2, date: 'dup', stable: false);
        final list = List.generate(
          5,
          (i) => _m(i, date: i == 2 ? 'dup' : 'd$i'),
        );
        final r = resolveReadingProgress(saved, list);
        expect(r.floor, 2);
        expect(r.exact, isFalse);
        expect(r.notice, '原楼层已变化，已定位到附近位置，请确认');
      },
    );

    test(
      'corrupted current swipe id is not accepted as a stable original floor',
      () {
        final old = List.generate(4, (i) => _m(i, mes: 'text $i'));
        final saved = _capture(old, 2);
        final corrupted = [
          for (final m in old)
            _m(
              m.index,
              date: m.sendDate,
              mes: m.mes,
              swipeId: m.index == 2 ? -1 : 0,
            ),
        ];
        final r = resolveReadingProgress(saved, corrupted);
        expect(r.floor, 2);
        expect(r.exact, isFalse);
        expect(r.contentChanged, isFalse);
        expect(r.notice, '原楼层已变化，已定位到附近位置，请确认');
      },
    );
  });
}
