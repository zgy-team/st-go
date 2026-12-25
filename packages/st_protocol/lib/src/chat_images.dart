import 'models.dart';

/// 柏宝绘配图在聊天快照里的只读契约（对齐 st-remote-poc 0.1.22
/// `extension/model.js:imagePaths`）：
///
/// - 只取 `extra.bbiImage[当前 swipe]`；
/// - 只接受与当前正文 `<bbi_image>…</bbi_image>` 完全匹配的 `prompt`；
/// - 只接受同源相对路径 `/user/images/…` 或 `/user/files/…`，扩展名限
///   png / jpg / jpeg / webp / gif / avif；
/// - 只接受 `status == "ready"`，同一 `slotSeq` 取 `createdAt` 最新的一条。
///
/// 这里只做白名单元数据选择；真正下载由客户端附加会话凭据并再次校验同源。
final RegExp _bbiImageTag = RegExp(
  r'<bbi_image\b[^>]*>[\s\S]*?<\/bbi_image\s*>',
  caseSensitive: false,
);

final RegExp _allowedChatImagePath = RegExp(
  r'^/user/(images|files)/.+\.(png|jpe?g|webp|gif|avif)$',
  caseSensitive: false,
);

final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f]');

/// 校验插件给出的聊天图片路径是否是合法的同源受限路径，并返回带前导 `/`
/// 的规范形式；不合法返回 null。
///
/// 拒绝协议相对地址（`//elsewhere`）、带 scheme/host 的地址、查询/片段、
/// 反斜杠、控制字符、路径穿越段（`.` / `..`，含百分号编码解码后）与非白名单
/// 目录/扩展名。合法路径仍必须由客户端解析到配置服务器同源。
String? normalizeChatImagePath(String? path) {
  if (path == null || path.isEmpty) return null;
  if (path.startsWith('//')) return null;
  if (path.contains('\\') || path.contains('?') || path.contains('#')) {
    return null;
  }
  if (_controlChars.hasMatch(path)) return null;
  final normalized = path.startsWith('/') ? path : '/$path';
  if (!_allowedChatImagePath.hasMatch(normalized)) return null;

  // 先按原始段解码校验，防止 `..` / `%2e%2e` 被 Uri 规范化后绕过白名单目录。
  final rawSegments = normalized.substring(1).split('/');
  for (final raw in rawSegments) {
    if (raw.isEmpty) return null;
    String decoded;
    try {
      decoded = Uri.decodeComponent(raw);
    } catch (_) {
      // 未编码的非 ASCII 字符 decodeComponent 会报非法百分号编码；含 `%`
      // 却无法解码的输入仍按坏路径拒绝。
      if (raw.contains('%')) return null;
      decoded = raw;
    }
    if (decoded.isEmpty ||
        decoded == '.' ||
        decoded == '..' ||
        decoded.contains('/') ||
        decoded.contains('\\') ||
        _controlChars.hasMatch(decoded)) {
      return null;
    }
  }

  final uri = Uri.tryParse(normalized);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
  if (!_allowedChatImagePath.hasMatch(uri.path)) return null;
  final segments = uri.pathSegments;
  if (segments.length < 3 ||
      segments[0] != 'user' ||
      (segments[1] != 'images' && segments[1] != 'files')) {
    return null;
  }
  for (final segment in segments) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\\') ||
        _controlChars.hasMatch(segment)) {
      return null;
    }
  }
  return normalized;
}

/// 正文里的 `<bbi_image>` 标签数量；[messageText] 用于只读查看其他 swipe 时
/// 传入该 swipe 的原始正文，缺省取当前 [ChatMessage.mes]。
int chatImageSlotCount(ChatMessage message, {String? messageText}) =>
    _bbiImageTag.allMatches(messageText ?? message.mes).length;

/// 当前 swipe 应显示的配图路径（顺序与插件 `imagePaths` 一致）。
///
/// [swipeId] / [messageText] 缺省取消息当前 swipe；只读查看其他 swipe 时必须
/// 同时传入该 swipe 的正文与该 swipe 下标对应的 `extra.bbiImage` 桶。
List<String> chatImagePaths(
  ChatMessage message, {
  int? swipeId,
  String? messageText,
}) {
  final text = messageText ?? message.mes;
  final shownSwipe = swipeId ?? message.swipeId;
  final tags = _bbiImageTag.allMatches(text).map((m) => m[0]).toSet();
  if (tags.isEmpty) return const [];
  final extra = message.raw['extra'];
  if (extra is! Map) return const [];
  final bbi = extra['bbiImage'];
  if (bbi is! Map) return const [];
  final bucket = bbi['$shownSwipe'];
  if (bucket is! Map) return const [];

  final found = <Object, ({String path, num time})>{};
  for (final entries in bucket.values) {
    if (entries is! List) continue;
    for (final raw in entries) {
      if (raw is! Map) continue;
      final entry = raw.cast<String, Object?>();
      if (entry['status'] != 'ready') continue;
      final path = entry['path'];
      if (path is! String) continue;
      final prompt = entry['prompt'];
      if (prompt is! String || !tags.contains(prompt)) continue;
      if (!path.startsWith('user/') && !path.startsWith('/user/')) continue;
      final normalized = normalizeChatImagePath(path);
      if (normalized == null) continue;
      final key = entry['slotSeq'] ?? 0;
      final time = _number(entry['createdAt']) ?? 0;
      final previous = found[key];
      if (previous == null || previous.time <= time) {
        found[key] = (path: normalized, time: time);
      }
    }
  }
  return [for (final item in found.values) item.path];
}

num? _number(Object? v) {
  if (v is num) return v;
  if (v is String) return num.tryParse(v);
  return null;
}
