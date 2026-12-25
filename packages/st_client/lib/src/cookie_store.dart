import 'dart:io';

/// 自管 Cookie 存储：SillyTavern 是单主机多 cookie（session / csrf 等），
/// 只按 name 存，带过期时间；由 [SillyTavernClient] 挂到请求头并从响应里吸收。
class CookieStore {
  CookieStore();

  final Map<String, _Cookie> _cookies = {};

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// 逐条吸收 `Set-Cookie` 响应头。
  void absorb(Iterable<String> setCookieHeaders) {
    final now = _utcNow();
    for (final header in setCookieHeaders) {
      final parts = header.split(';');
      if (parts.isEmpty) continue;
      final first = parts.first;
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      if (name.isEmpty) continue;

      DateTime? expires;
      var remove = value.isEmpty;
      for (final rawAttr in parts.skip(1)) {
        final attr = rawAttr.trim();
        final low = attr.toLowerCase();
        if (low.startsWith('max-age=')) {
          final seconds = int.tryParse(attr.substring(8).trim());
          if (seconds != null) {
            if (seconds <= 0) {
              remove = true;
            } else {
              expires = now.add(Duration(seconds: seconds));
            }
          }
        } else if (low.startsWith('expires=')) {
          try {
            // HttpDate: "Wed, 21 Oct 2015 07:28:00 GMT"
            final parsed = HttpDate.parse(attr.substring(8).trim()).toUtc();
            expires = parsed;
            if (!parsed.isAfter(now)) remove = true;
          } on Object {
            // 忽略解析不了的日期属性
          }
        }
      }

      if (remove) {
        _cookies.remove(name);
      } else {
        _cookies[name] = _Cookie(value, expires);
      }
    }
  }

  /// 生成请求头 `Cookie` 的值；过期 cookie 会被剔除。没有 cookie 时为 null。
  String? get header {
    final now = _utcNow();
    final alive = <String>[];
    _cookies.removeWhere((name, cookie) {
      if (cookie.expires != null && !cookie.expires!.isAfter(now)) {
        return true;
      }
      return false;
    });
    for (final entry in _cookies.entries) {
      alive.add('${entry.key}=${entry.value.value}');
    }
    return alive.isEmpty ? null : alive.join('; ');
  }

  bool get isEmpty => _cookies.isEmpty;

  /// 会话持久化用：只导出 name/value/expiresMs。
  Map<String, Object?> toJson() => {
    for (final e in _cookies.entries)
      e.key: {
        'v': e.value.value,
        if (e.value.expires != null)
          'exp': e.value.expires!.millisecondsSinceEpoch,
      },
  };

  static CookieStore fromJson(Object? json) {
    final store = CookieStore();
    if (json is! Map) return store;
    for (final e in json.entries) {
      final v = e.value;
      if (v is Map) {
        final value = v['v'];
        if (value is! String) continue;
        final exp = v['exp'];
        store._cookies['${e.key}'] = _Cookie(
          value,
          exp is int
              ? DateTime.fromMillisecondsSinceEpoch(exp, isUtc: true)
              : null,
        );
      } else if (v is String) {
        store._cookies['${e.key}'] = _Cookie(v, null);
      }
    }
    return store;
  }

  void clear() => _cookies.clear();
}

class _Cookie {
  const _Cookie(this.value, this.expires);
  final String value;
  final DateTime? expires;
}
