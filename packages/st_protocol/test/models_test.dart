import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('parseSnapshot 与插件同语义', () {
    final msgs = parseSnapshot([
      {'chat_metadata': {}, 'user_name': 'u', 'character_name': 'A'},
      {'mes': 'a', 'name': 'A', 'is_user': false, 'send_date': 's1'},
      {'mes': 123},
      null,
      {'mes': 'b', 'is_user': true, 'send_date': 's2'},
    ]);
    expect(msgs.map((m) => m.mes), ['a', 'b']);
    expect(msgs.map((m) => m.index), [0, 1]);
    expect(msgs[1].isUser, isTrue);
  });

  test('parseSnapshot 不可用输入', () {
    for (final bad in <Object?>[
      null,
      'x',
      <Object?>[],
      {'error': true},
      [
        {'mes': 'not-a-header'},
      ],
    ]) {
      expect(
        () => parseSnapshot(bad),
        throwsA(
          isA<StException>().having(
            (e) => e.code,
            'code',
            'SNAPSHOT_UNAVAILABLE',
          ),
        ),
        reason: 'input=$bad',
      );
    }
  });

  test('parseSnapshotJson 非 JSON → SNAPSHOT_UNAVAILABLE', () {
    expect(() => parseSnapshotJson('<html>'), throwsA(isA<StException>()));
  });

  test('CharacterCard 解析浅/深两种形状', () {
    final shallow = CharacterCard.fromJson({
      'shallow': true,
      'avatar': 'A.png',
      'name': 'A',
      'chat': 'c1',
      'date_last_chat': 5.0,
      'data': {
        'name': 'A',
        'creator': 'me',
        'extensions': {'fav': true, 'world': 'w'},
      },
    });
    expect(shallow.chat, 'c1');
    expect(shallow.dateLastChat, 5);
    expect(shallow.fav, isTrue);
    expect(shallow.chatDirName, 'A');

    final full = CharacterCard.fromJson({
      'avatar': 'B.png',
      'name': 'B',
      'description': 'd',
      'first_mes': 'f',
      'tags': ['a', 1],
    });
    expect(full.description, 'd');
    expect(full.firstMes, 'f');
    expect(full.tags, ['a']);
    expect(full.chat, isNull);
  });

  test('ChatSummary 处理缺 file_id', () {
    final c = ChatSummary.fromJson({
      'file_name': 'x.jsonl',
      'chat_items': 7,
      'last_mes': 1700000000000,
    });
    expect(c.fileId, 'x');
    expect(c.chatItems, 7);
  });
}
