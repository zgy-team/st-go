import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/notification_links.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseNotificationTarget', () {
    test('avatar 与 chat 都非空才成立', () {
      expect(parseNotificationTarget(null), isNull);
      expect(parseNotificationTarget('x'), isNull);
      expect(parseNotificationTarget({'avatar': 'a.png'}), isNull);
      expect(parseNotificationTarget({'avatar': '', 'chat': 'c'}), isNull);
      expect(parseNotificationTarget({'avatar': 1, 'chat': 'c'}), isNull);
      expect(
        parseNotificationTarget({'avatar': 'a.png', 'chat': 'c'}),
        const NotificationTarget(avatar: 'a.png', chat: 'c'),
      );
    });

    test('floor 只接受非负整数（数字或字符串），其余丢弃', () {
      expect(
        parseNotificationTarget({'avatar': 'a.png', 'chat': 'c', 'floor': 3}),
        const NotificationTarget(avatar: 'a.png', chat: 'c', floor: 3),
      );
      expect(
        parseNotificationTarget({'avatar': 'a.png', 'chat': 'c', 'floor': '5'})
            ?.floor,
        5,
      );
      expect(
        parseNotificationTarget({'avatar': 'a.png', 'chat': 'c', 'floor': -1})
            ?.floor,
        isNull,
      );
      expect(
        parseNotificationTarget({'avatar': 'a.png', 'chat': 'c', 'floor': 'x'})
            ?.floor,
        isNull,
      );
    });
  });

  group('NotificationTarget.path', () {
    test('编码成 /chat 查询参数，floor 可选', () {
      const t = NotificationTarget(avatar: 'a b.png', chat: 'c&d', floor: 7);
      final uri = Uri.parse(t.path);
      expect(uri.path, '/chat');
      expect(uri.queryParameters['avatar'], 'a b.png');
      expect(uri.queryParameters['chat'], 'c&d');
      expect(uri.queryParameters['floor'], '7');
      final noFloor = Uri.parse(
        const NotificationTarget(avatar: 'a', chat: 'c').path,
      );
      expect(noFloor.queryParameters.containsKey('floor'), isFalse);
    });
  });

  test('没有原生宿主时 takePending 静默返回 null', () async {
    final links = NotificationLinks();
    expect(await links.takePending(), isNull);
  });
}
