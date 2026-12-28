import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

ChatMessage _msg(
  String mes, {
  Map<String, Object?> extra = const {},
  int swipeId = 0,
}) => ChatMessage(
  index: 0,
  name: '角色',
  isUser: false,
  sendDate: 'today',
  mes: mes,
  swipeId: swipeId,
  raw: {'mes': mes, 'swipe_id': swipeId, 'extra': extra},
);

Map<String, Object?> _bucket(
  List<Map<String, Object?>> entries, {
  String key = 'current',
}) => {
  'bbiImage': {
    '0': {key: entries},
  },
};

void main() {
  const tag = '<bbi_image>cat</bbi_image>';

  test('对齐插件金样：同源、当前 swipe、当前 prompt、ready、合法扩展名', () {
    final message = _msg(
      'reply$tag',
      extra: _bucket([
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/cat.png',
          'createdAt': 1,
          'slotSeq': 0,
        },
        {
          'status': 'ready',
          'prompt': tag,
          'path': '//elsewhere.invalid/user/images/g.png',
        },
        {'status': 'ready', 'prompt': 'old', 'path': '/user/images/old.png'},
        {'status': 'ready', 'prompt': tag, 'path': '/user/images/evil.svg'},
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/files/ok.JPEG',
          'slotSeq': 1,
        },
      ]),
    );
    expect(chatImagePaths(message), [
      '/user/images/cat.png',
      '/user/files/ok.JPEG',
    ]);
    expect(
      chatImagePaths(
        _msg(
          'reply$tag',
          swipeId: 1,
          extra: _bucket([
            {'status': 'ready', 'prompt': tag, 'path': '/user/images/cat.png'},
          ]),
        ),
      ),
      isEmpty,
    );
    expect(
      chatImagePaths(
        _msg(
          'no tag',
          extra: _bucket([
            {'status': 'ready', 'prompt': tag, 'path': '/user/images/cat.png'},
          ]),
        ),
      ),
      isEmpty,
    );
  });

  test('无前导斜杠的 user/ 路径接受并规范化，非 ready/非字符串忽略', () {
    final message = _msg(
      tag,
      extra: _bucket([
        {
          'status': 'ready',
          'prompt': tag,
          'path': 'user/images/a.webp',
          'slotSeq': 0,
        },
        {
          'status': 'pending',
          'prompt': tag,
          'path': '/user/images/pending.png',
          'slotSeq': 1,
        },
        {
          'status': 'failed',
          'prompt': tag,
          'path': '/user/images/failed.png',
          'slotSeq': 2,
        },
        {'status': 'ready', 'prompt': tag, 'path': 42, 'slotSeq': 3},
      ]),
    );
    expect(chatImagePaths(message), ['/user/images/a.webp']);
    expect(chatImageSlotCount(message), 1);
  });

  test('Issue #8：代码围栏/行内代码/注释/转义示例不计为真实配图槽位', () {
    String prompt(String marker) => '<bbi_image>$marker</bbi_image>';
    final message = _msg(
      '真实${prompt('real')}\n'
      '```html\n${prompt('fenced')}\n```\n'
      '`${prompt('inline')}` '
      r'\<bbi_image>escaped\</bbi_image>'
      ' <!-- ${prompt('comment')} -->',
      extra: _bucket([
        for (final entry in [
          ('real', '/user/images/real.png', 0),
          ('fenced', '/user/images/fenced.png', 1),
          ('inline', '/user/images/inline.png', 2),
          ('escaped', '/user/images/escaped.png', 3),
          ('comment', '/user/images/comment.png', 4),
        ])
          {
            'status': 'ready',
            'prompt': prompt(entry.$1),
            'path': entry.$2,
            'slotSeq': entry.$3,
          },
      ]),
    );
    expect(chatImageSlotCount(message), 1);
    expect(chatImagePaths(message), ['/user/images/real.png']);
  });

  test('tag 大小写/属性按完整原文匹配，多标签按 slotSeq 最新 createdAt 去重', () {
    const upper = '<BBI_IMAGE src="x">Cat</BBI_IMAGE >';
    final message = _msg(
      'a$tag b$upper',
      extra: {
        'bbiImage': {
          '0': {
            'first': [
              {
                'status': 'ready',
                'prompt': tag,
                'path': '/user/images/old.png',
                'createdAt': 10,
                'slotSeq': 0,
              },
              {
                'status': 'ready',
                'prompt': tag,
                'path': '/user/images/new.png',
                'createdAt': 20,
                'slotSeq': 0,
              },
              {
                'status': 'ready',
                'prompt': tag.toUpperCase(),
                'path': '/user/images/upper-only.png',
                'createdAt': 99,
                'slotSeq': 2,
              },
            ],
            'second': [
              {
                'status': 'ready',
                'prompt': upper,
                'path': 'user/files/upper-1.avif',
                'createdAt': '5',
                'slotSeq': 1,
              },
              {
                'status': 'ready',
                'prompt': upper,
                'path': '/user/files/upper-2.gif',
                'createdAt': 5,
                'slotSeq': 1,
              },
            ],
          },
        },
      },
    );
    expect(chatImageSlotCount(message), 2);
    expect(chatImagePaths(message), [
      '/user/images/new.png',
      '/user/files/upper-2.gif',
    ]);
  });

  test('拒绝跨源、穿越、编码绕过、查询串、反斜杠与控制字符', () {
    for (final bad in [
      '',
      '//elsewhere.invalid/user/images/a.png',
      'https://elsewhere.invalid/user/images/a.png',
      'http://st.test/user/images/a.png',
      '/user/images/../secret.png',
      '/user/images/%2e%2e/secret.png',
      '/user/images/a%2Fb.png',
      r'\user\images\a.png',
      '/user/images/a.png?x=1',
      '/user/images/a.png#frag',
      '/user/backgrounds/a.png',
      '/user/images/a.svg',
      '/user/images/.png',
      '/user/images/a\n.png',
      'user\\images\\a.png',
    ]) {
      expect(normalizeChatImagePath(bad), isNull, reason: bad);
    }
    expect(
      normalizeChatImagePath('user/images/ok.jpeg'),
      '/user/images/ok.jpeg',
    );
    expect(
      normalizeChatImagePath('/user/files/图片_1.avif'),
      '/user/files/图片_1.avif',
    );
  });

  test('坏路径被忽略且不占据 slotSeq，避免顶掉合法图', () {
    final message = _msg(
      tag,
      extra: _bucket([
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/../secret.png',
          'createdAt': 99,
          'slotSeq': 0,
        },
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/good.png',
          'createdAt': 1,
          'slotSeq': 0,
        },
      ]),
    );
    expect(chatImagePaths(message), ['/user/images/good.png']);
  });

  test('只读查看其他 swipe 时按显式正文与对应桶取图', () {
    const alt = '<bbi_image prompt="alt">第二版提示</bbi_image>';
    final message = _msg(
      '第一版$tag',
      swipeId: 0,
      extra: {
        'bbiImage': {
          '0': {
            's': [
              {'status': 'ready', 'prompt': tag, 'path': '/user/images/v0.png'},
            ],
          },
          '1': {
            's': [
              {
                'status': 'ready',
                'prompt': alt,
                'path': '/user/images/v1.png',
                'slotSeq': 0,
              },
            ],
          },
        },
      },
    );
    expect(chatImagePaths(message), ['/user/images/v0.png']);
    final shownText = '第二版$alt';
    expect(chatImageSlotCount(message, messageText: shownText), 1);
    expect(chatImagePaths(message, swipeId: 1, messageText: shownText), [
      '/user/images/v1.png',
    ]);
    // 正文与 swipe 不匹配时不能把另一版的图配到当前正文。
    expect(
      chatImagePaths(message, swipeId: 0, messageText: shownText),
      isEmpty,
    );
    expect(chatImagePaths(message, swipeId: 1), isEmpty);
  });

  test('chatImageSlots 按 slotSeq 返回固定长度槽位，缺失和越界项不挤压后续图片', () {
    const second = '<bbi_image>dog</bbi_image>';
    final message = _msg(
      '前文$tag中间$second后文',
      extra: _bucket([
        {
          'status': 'ready',
          'prompt': second,
          'path': '/user/images/dog-old.png',
          'createdAt': 1,
          'slotSeq': '1',
        },
        {
          'status': 'failed',
          'prompt': tag,
          'path': '/user/images/failed.png',
          'slotSeq': 0,
        },
        {
          'status': 'ready',
          'prompt': second,
          'path': '/user/images/dog-new.png',
          'createdAt': 5,
          'slotSeq': 1,
        },
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/out-of-range.png',
          'slotSeq': 9,
        },
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/negative.png',
          'slotSeq': -1,
        },
      ]),
    );
    expect(chatImageSlots(message), [null, '/user/images/dog-new.png']);
    expect(chatImageSlotCount(message), 2);
    // 旧列表只表现有调用提供兼容；槽位排序/去重由 chatImageSlots 负责。
    expect(chatImagePaths(message), contains('/user/images/dog-new.png'));
  });

  test('chatImageSlots 无完整 BBI 块返回空列表，全部未就绪保留占位', () {
    expect(chatImageSlots(_msg('没有配图')), isEmpty);
    final pending = _msg(
      tag,
      extra: _bucket([
        {'status': 'pending', 'prompt': tag, 'slotSeq': 0},
      ]),
    );
    expect(chatImageSlots(pending), [null]);
  });

  test('chatImageSlots 对显式正文与 swipe 区分，不借用另一版本图片', () {
    const alt = '<bbi_image>alt</bbi_image>';
    final message = _msg(
      tag,
      extra: {
        'bbiImage': {
          '0': {
            's': [
              {'status': 'ready', 'prompt': tag, 'path': '/user/images/v0.png'},
            ],
          },
          '1': {
            's': [
              {
                'status': 'ready',
                'prompt': alt,
                'path': '/user/images/v1.png',
                'slotSeq': 0,
              },
            ],
          },
        },
      },
    );
    expect(chatImageSlots(message, swipeId: 1, messageText: alt), [
      '/user/images/v1.png',
    ]);
    expect(chatImageSlots(message, swipeId: 0, messageText: alt), [null]);
  });

  test('chatImageSlots 相同 prompt 重复出现仍占两个槽位', () {
    final message = _msg(
      '$tag\n\n$tag',
      extra: _bucket([
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/one.png',
          'slotSeq': 0,
        },
        {
          'status': 'ready',
          'prompt': tag,
          'path': '/user/images/two.png',
          'slotSeq': 1,
        },
      ]),
    );
    expect(chatImageSlotCount(message), 2);
    expect(chatImageSlots(message), [
      '/user/images/one.png',
      '/user/images/two.png',
    ]);
  });
}
