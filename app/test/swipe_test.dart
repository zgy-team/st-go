import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/swipe.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage msg({
  List<String> swipes = const [],
  int swipeId = 0,
  String mes = '当前',
  Map<String, Object?> raw = const {},
}) => ChatMessage(
  index: 0,
  name: 'Alice',
  isUser: false,
  sendDate: 'd',
  mes: mes,
  swipeId: swipeId,
  swipes: swipes,
  raw: raw,
);

void main() {
  test('没有 swipes 时只有 mes 一条', () {
    final m = msg();
    expect(swipeTexts(m), ['当前']);
    expect(initialSwipeIndex(m), 0);
    expect(shiftSwipe(m, 0, 1), 0);
    expect(swipeText(m, 0), '当前');
  });

  test('初始下标按 swipe_id 并夹到范围内', () {
    final m = msg(swipes: ['a', 'b', 'c'], swipeId: 2);
    expect(swipeTexts(m), ['a', 'b', 'c']);
    expect(initialSwipeIndex(m), 2);
    expect(initialSwipeIndex(msg(swipes: ['a', 'b'], swipeId: 9)), 1);
    expect(initialSwipeIndex(msg(swipes: ['a', 'b'], swipeId: -3)), 0);
  });

  test('翻页夹在两端，越界下标退回 mes', () {
    final m = msg(swipes: ['a', 'b', 'c'], swipeId: 1);
    expect(shiftSwipe(m, 0, -1), 0);
    expect(shiftSwipe(m, 2, 1), 2);
    expect(shiftSwipe(m, 0, 1), 1);
    expect(swipeText(m, 0), 'a');
    expect(swipeText(m, 3), '当前');
    expect(swipeText(m, -1), '当前');
  });

  test('display_text 仅用于服务器活跃 swipe 的有效非空显示层文本', () {
    ChatMessage withDisplay(Object? display, {int swipeId = 1}) => msg(
      swipes: const ['原文一', '原文二'],
      swipeId: swipeId,
      mes: '原文一',
      raw: {
        'extra': {'display_text': display},
      },
    );

    final translated = withDisplay('译文二');
    expect(displayTextFor(translated, 1), '译文二');
    expect(displayTextFor(translated, 0), '原文一', reason: '只读浏览旧 swipe 不得串用翻译');
    expect(displayTextFor(translated, 3), '原文一', reason: '越界下标仍回退原始文本');
    expect(translated.mes, '原文一', reason: '显示覆盖不得改写原始正文');

    expect(displayTextFor(withDisplay(''), 1), '原文二');
    expect(displayTextFor(withDisplay(null), 1), '原文二');
    expect(displayTextFor(withDisplay(42), 1), '原文二');
    expect(
      displayTextFor(withDisplay('译文二', swipeId: 9), 1),
      '原文二',
      reason: '越界的服务器 swipe_id 关联不可靠，不能借用 display_text',
    );
    expect(
      displayTextFor(msg(mes: '原文', raw: const {'extra': 'not-a-map'}), 0),
      '原文',
    );
  });

  ChatMessage floor(
    String label,
    int index, {
    String? sendDate,
    List<String>? swipes,
  }) {
    final texts =
        swipes ??
        [
          '<content>$label-v1</content>',
          '<content>$label-v2</content>',
          '<content>$label-v3</content>',
        ];
    final date = sendDate ?? '2026-12-25 10:00:$label';
    return ChatMessage(
      index: index,
      name: 'Alice',
      isUser: false,
      sendDate: date,
      mes: texts.first,
      swipeId: 0,
      swipes: texts,
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': date,
        'mes': texts.first,
        'swipe_id': 0,
        'swipes': texts,
      },
    );
  }

  test('快照删除前楼后只读视图随同一楼迁移到新下标', () {
    final old = [floor('A', 0), floor('B', 1), floor('C', 2)];
    final next = [floor('B', 0), floor('C', 1)];
    expect(
      remapSwipeViews(oldMessages: old, newMessages: next, views: {1: 2}),
      {0: 2},
    );
  });

  test('删除中楼、插入新楼或编辑正文后，唯一发送时间仍保持同楼视图', () {
    final a = floor('A', 0);
    final b = floor('B', 1);
    final c = floor('C', 2);
    expect(
      remapSwipeViews(
        oldMessages: [a, b, c],
        newMessages: [floor('A', 0), floor('C', 1), floor('D', 2)],
        views: {2: 1},
      ),
      {1: 1},
    );
    expect(
      remapSwipeViews(
        oldMessages: [a, b, c],
        newMessages: [
          floor('N', 0),
          floor('A', 1),
          floor('B', 2),
          floor('C', 3),
        ],
        views: {0: 2, 1: 1},
      ),
      {1: 2, 2: 1},
    );
    final edited = ChatMessage(
      index: 1,
      name: 'Alice',
      isUser: false,
      sendDate: b.sendDate,
      mes: '<content>B-edited</content>',
      swipeId: 0,
      swipes: const [
        '<content>B-edited</content>',
        '<content>B-v2</content>',
        '<content>B-v3</content>',
      ],
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': b.sendDate,
        'mes': '<content>B-edited</content>',
        'swipe_id': 0,
        'swipes': [
          '<content>B-edited</content>',
          '<content>B-v2</content>',
          '<content>B-v3</content>',
        ],
      },
    );
    expect(
      remapSwipeViews(
        oldMessages: [a, b, c],
        newMessages: [a, edited, c],
        views: {1: 1},
      ),
      {1: 1},
    );
  });

  test('目标楼 swipe 数量减少导致视图越界时丢弃覆盖', () {
    final old = [floor('A', 0), floor('B', 1)];
    final next = [
      floor('A', 0),
      floor(
        'B',
        1,
        swipes: ['<content>B-v1</content>', '<content>B-v2</content>'],
      ),
    ];
    expect(
      remapSwipeViews(oldMessages: old, newMessages: next, views: {1: 2}),
      isEmpty,
    );
  });

  test('发送时间重复且内容改变时不猜测，视图不会套到另一楼', () {
    final old = [
      floor('A', 0, sendDate: 'dup'),
      floor('B', 1, sendDate: 'dup'),
    ];
    final changed = floor('B', 0, sendDate: 'dup');
    final edited = ChatMessage(
      index: 0,
      name: 'Alice',
      isUser: false,
      sendDate: 'dup',
      mes: '<content>B-edited</content>',
      swipeId: 0,
      swipes: const [
        '<content>B-edited</content>',
        '<content>B-v2</content>',
        '<content>B-v3</content>',
      ],
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': 'dup',
        'mes': '<content>B-edited</content>',
        'swipe_id': 0,
        'swipes': [
          '<content>B-edited</content>',
          '<content>B-v2</content>',
          '<content>B-v3</content>',
        ],
      },
    );
    expect(changed.index, 0);
    expect(
      remapSwipeViews(oldMessages: old, newMessages: [edited], views: {1: 1}),
      isEmpty,
    );
  });

  test('没有发送时间时按唯一完整指纹迁移，重复内容只在同下标保留', () {
    final old = [
      floor('A', 0, sendDate: ''),
      floor('B', 1, sendDate: ''),
      floor('C', 2, sendDate: ''),
    ];
    expect(
      remapSwipeViews(
        oldMessages: old,
        newMessages: [
          floor('B', 0, sendDate: ''),
          floor('C', 1, sendDate: ''),
        ],
        views: {2: 1},
      ),
      {1: 1},
    );
    final x = floor('X', 0);
    final duplicate = floor('X', 1);
    expect(
      remapSwipeViews(
        oldMessages: [x, duplicate],
        newMessages: [floor('X', 0)],
        views: {0: 1, 1: 2},
      ),
      {0: 1},
    );
  });
}
