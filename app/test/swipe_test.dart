import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/swipe.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage msg({
  List<String> swipes = const [],
  int swipeId = 0,
  String mes = '当前',
}) => ChatMessage(
  index: 0,
  name: 'Alice',
  isUser: false,
  sendDate: 'd',
  mes: mes,
  swipeId: swipeId,
  swipes: swipes,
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
}
