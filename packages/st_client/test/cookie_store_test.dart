import 'package:st_client/st_client.dart';
import 'package:test/test.dart';

void main() {
  test('Max-Age 与 Expires 都能算出过期时间', () {
    final store = CookieStore()
      ..absorb([
        's=1; Path=/; Max-Age=3600; HttpOnly',
        'e=1; Path=/; Expires=Fri, 31 Dec 2100 23:59:59 GMT; HttpOnly',
      ]);
    final json = store.toJson();
    expect(json.keys, containsAll(['s', 'e']));
    expect((json['s'] as Map)['exp'], isA<int>());
    final exp = (json['e'] as Map)['exp'] as int;
    expect(
      DateTime.fromMillisecondsSinceEpoch(exp, isUtc: true).year,
      2100,
      reason: 'Expires 必须真被解析出来（过去用 DateTime.parse 会失败被吞）',
    );
    expect(store.header, contains('e=1'));
  });

  test('过去时间的 Expires 不留下 cookie', () {
    final store = CookieStore()
      ..absorb(['old=1; Path=/; Expires=Wed, 21 Oct 2015 07:28:00 GMT']);
    expect(store.toJson(), isEmpty);
    expect(store.header, isNull);
  });

  test('还原后的 session 再导出过期时间不变', () {
    final store = CookieStore()
      ..absorb(['e=1; Path=/; Expires=Fri, 31 Dec 2100 23:59:59 GMT']);
    final again = CookieStore.fromJson(store.toJson());
    expect(again.header, contains('e=1'));
    expect(
      (again.toJson()['e'] as Map)['exp'],
      (store.toJson()['e'] as Map)['exp'],
    );
  });
}
