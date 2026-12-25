import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'remote_keepalive.dart' show kForegroundChannel;

/// 通知点击深链（设计稿 §3 P1）：原生侧带 avatar/chat（可选 floor）回到 App。
class NotificationTarget {
  const NotificationTarget({
    required this.avatar,
    required this.chat,
    this.floor,
  });

  final String avatar;
  final String chat;
  final int? floor;

  /// 交给 GoRouter 的 /chat 路径；参数做 URL 编码。
  String get path {
    final query = Uri(
      queryParameters: {
        'avatar': avatar,
        'chat': chat,
        if (floor != null) 'floor': '$floor',
      },
    ).query;
    return '/chat?$query';
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationTarget &&
      other.avatar == avatar &&
      other.chat == chat &&
      other.floor == floor;

  @override
  int get hashCode => Object.hash(avatar, chat, floor);

  @override
  String toString() => 'NotificationTarget($avatar, $chat, floor: $floor)';
}

/// 解析原生侧传来的 map：avatar/chat 必须是非空字符串，floor 只接受非负整数。
NotificationTarget? parseNotificationTarget(Object? raw) {
  if (raw is! Map) return null;
  final avatar = raw['avatar'];
  final chat = raw['chat'];
  if (avatar is! String || chat is! String || avatar.isEmpty || chat.isEmpty) {
    return null;
  }
  int? floor;
  final f = raw['floor'];
  if (f is int && f >= 0) {
    floor = f;
  } else if (f is String) {
    final n = int.tryParse(f);
    if (n != null && n >= 0) floor = n;
  }
  return NotificationTarget(avatar: avatar, chat: chat, floor: floor);
}

/// `stgo/foreground` 通道上的深链接收端：暖启动走 `open` 回调，
/// 冷启动时通过 `pendingOpen` 主动取一次。
class NotificationLinks {
  NotificationLinks({this.channel = const MethodChannel(kForegroundChannel)});

  final MethodChannel channel;

  void listen(void Function(NotificationTarget target) onOpen) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'open') {
        final target = parseNotificationTarget(call.arguments);
        if (target != null) onOpen(target);
      }
      return null;
    });
  }

  /// 取走原生缓存的待打开目标（取完即清）；没有原生宿主时静默返回 null。
  Future<NotificationTarget?> takePending() async {
    try {
      final raw = await channel.invokeMethod<Object?>('pendingOpen');
      return parseNotificationTarget(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  void dispose() => channel.setMethodCallHandler(null);
}

final notificationLinksProvider = Provider<NotificationLinks>((ref) {
  final links = NotificationLinks();
  ref.onDispose(links.dispose);
  return links;
});
