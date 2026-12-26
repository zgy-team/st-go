import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/reader/search.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage msg(int i, String text, {bool user = false, String name = ''}) =>
    ChatMessage(
      index: i,
      name: name,
      isUser: user,
      sendDate: '',
      mes: text,
      swipeId: 0,
    );

void main() {
  test('空查询和空白查询返回空表', () {
    final messages = [msg(0, '你好')];
    expect(searchMessages(messages, ''), isEmpty);
    expect(searchMessages(messages, '   '), isEmpty);
    expect(searchMessages(const [], '你好'), isEmpty);
  });

  test('不区分大小写，按楼层顺序返回第一次命中的位置', () {
    final messages = [
      msg(0, 'hello World'),
      msg(1, 'HELLO again hello'),
      msg(2, '不用找了'),
      msg(3, '你好呀', user: true),
    ];
    final hits = searchMessages(messages, 'Hello');
    expect(hits.map((h) => h.index), [0, 1]);
    expect(hits[1].matchLength, 5);
    expect(hits[1].name, '角色');
    final zh = searchMessages(messages, '你好');
    expect(zh.single.index, 3);
    expect(zh.single.name, '用户');
  });

  test('摘要只留命中前后一小段，带省略号且命中下标对得上', () {
    final long = '${'甲' * 40}关键词${'乙' * 40}';
    final hits = searchMessages([msg(0, long)], '关键词');
    final h = hits.single;
    expect(h.snippet.startsWith('…'), isTrue);
    expect(h.snippet.endsWith('…'), isTrue);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      '关键词',
    );
    expect(h.snippet.length <= 24 * 2 + 3 + 2, isTrue);
  });

  test('换行压成空格，摘要里不出现换行', () {
    final hits = searchMessages([msg(0, '第一行\n第二行 关键词 尾巴')], '关键词');
    final h = hits.single;
    expect(h.snippet.contains('\n'), isFalse);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      '关键词',
    );
  });

  test('把查询当字面量，不当正则', () {
    final messages = [msg(0, 'a.b'), msg(1, 'axb')];
    final hits = searchMessages(messages, 'a.b');
    expect(hits.map((h) => h.index), [0]);
  });

  test('摘要字素簇边界不切碎 ZWJ 表情（命中在表情后）', () {
    final family = '👨‍👩‍👧';
    final body = '$family${'b' * 17}KEY';
    final h = searchMessages([msg(0, body)], 'KEY').single;
    expect(h.snippet, '…${'b' * 17}KEY');
    expect(h.snippet.contains('\u200d'), isFalse);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      'KEY',
    );
  });

  test('摘要字素簇边界不切碎 ZWJ 表情（命中在表情前）', () {
    final family = '👨‍👩‍👧';
    final body = 'KEY${'b' * 22}$family${'z' * 30}';
    final h = searchMessages([msg(0, body)], 'KEY').single;
    expect(h.snippet, 'KEY${'b' * 22}…');
    expect(h.snippet.contains('\u200d'), isFalse);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      'KEY',
    );
  });
}
