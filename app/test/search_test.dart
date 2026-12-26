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

  test('查询内部空白按任意空白匹配正文，并高亮实际命中的整段文本', () {
    final hits = searchMessages([
      msg(0, '前文 Alpha\n \tBeta 后文'),
    ], '  ALPHA \n beta  ');
    final h = hits.single;
    expect(h.snippet, '前文 Alpha   Beta 后文');
    expect(h.matchStart, 3);
    expect(h.matchLength, 'Alpha   Beta'.length);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      'Alpha   Beta',
    );
  });

  test('displayText 的多行与连续空白也按查询分词命中', () {
    final hits = searchMessages(
      [msg(0, '<content>原始显示来源</content>')],
      '公开词   尾巴',
      displayText: (_) => '前文 公开词\n\n  尾巴 后文',
    );
    final h = hits.single;
    expect(h.snippet, '前文 公开词    尾巴 后文');
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      '公开词    尾巴',
    );
  });

  test('多词查询中间的标点不是空白时跳过该处，继续寻找后面的合法命中', () {
    final hits = searchMessages([
      msg(0, 'alpha, beta alpha beta'),
    ], 'alpha   beta');
    final h = hits.single;
    expect(h.snippet, 'alpha, beta alpha beta');
    expect(h.matchStart, 12);
    expect(h.matchLength, 'alpha beta'.length);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      'alpha beta',
    );
    expect(searchMessages([msg(0, 'alpha, beta')], 'alpha beta'), isEmpty);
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

  test('displayText 只用显示正文判断命中并生成摘要', () {
    final messages = [
      msg(0, '<think>秘密</think><content>可见正文</content>'),
      msg(1, '<content>隐藏脚本 秘密</content>'),
    ];
    expect(
      searchMessages(
        messages,
        '秘密',
        displayText: (m) => m.index == 0 ? '可见正文' : '[已隐藏]',
      ),
      isEmpty,
    );

    final hits = searchMessages(
      [msg(0, '<content>RAW 哈希值 后缀</content>')],
      '哈希值',
      displayText: (_) => '显示后的\n前缀 哈希值 后缀',
    );
    final h = hits.single;
    expect(h.snippet, '显示后的 前缀 哈希值 后缀');
    expect(h.snippet.contains('\n'), isFalse);
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      '哈希值',
    );
  });

  test('displayText 返回 null 的缺失正文楼层不参与搜索', () {
    final messages = [
      msg(0, '示例 `<content>KEY</content>`'),
      msg(1, '<content>正常 KEY</content>'),
      msg(2, '<content>空显示 KEY</content>'),
    ];
    final hits = searchMessages(
      messages,
      'KEY',
      displayText: (m) => switch (m.index) {
        0 => null,
        1 => '正常 KEY',
        _ => '',
      },
    );
    expect(hits.map((h) => h.index), [1]);
    expect(hits.single.snippet, '正常 KEY');
    expect(hits.single.matchStart, 3);
    expect(hits.single.matchLength, 3);
  });

  test('displayText 新增原文没有的词时仍按显示正文命中并高亮', () {
    final messages = [
      msg(0, '<content>原始代号 尾巴</content>'),
      msg(1, '<content>另一段原文</content>'),
    ];
    final hits = searchMessages(
      messages,
      '公开词',
      displayText: (m) => m.index == 0 ? '前缀 公开词 后缀' : '另一段显示正文',
    );
    expect(hits.map((h) => h.index), [0]);
    final h = hits.single;
    expect(h.snippet, '前缀 公开词 后缀');
    expect(
      h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
      '公开词',
    );
  });
}
