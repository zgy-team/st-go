import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/filters.dart';
import 'package:st_protocol/st_protocol.dart';

CharacterCard card(
  String name, {
  List<String> tags = const [],
  String creator = '',
  String? chat,
}) => CharacterCard(
  avatar: '$name.png',
  name: name,
  tags: tags,
  creator: creator,
  chat: chat,
);

void main() {
  final list = [
    card('Alice', tags: ['奇幻', 'Adventure'], creator: ' carol ', chat: '酒馆之夜'),
    card('Bob', tags: ['科幻'], chat: 'Main'),
    card('张三', tags: ['日常']),
  ];

  test('空查询原样返回，查询前后空白忽略', () {
    expect(filterCharacters(list, ''), same(list));
    expect(filterCharacters(list, '   '), same(list));
    expect(filterChats(list, ''), same(list));
  });

  test('角色按名字、标签、作者筛选，大小写不敏感', () {
    expect(filterCharacters(list, 'alice').map((c) => c.name), ['Alice']);
    expect(filterCharacters(list, '奇幻').single.name, 'Alice');
    expect(filterCharacters(list, 'CAROL').single.name, 'Alice');
    expect(filterCharacters(list, 'ADVENTURE').single.name, 'Alice');
    expect(filterCharacters(list, 'B0B'), isEmpty);
    expect(filterCharacters(list, '张').single.name, '张三');
  });

  test('对话按角色名或聊天文件名筛选', () {
    expect(filterChats(list, '酒馆').single.name, 'Alice');
    expect(filterChats(list, 'main').single.name, 'Bob');
    expect(filterChats(list, '张三').single.name, '张三');
    expect(filterChats(list, '不存在'), isEmpty);
  });
}
