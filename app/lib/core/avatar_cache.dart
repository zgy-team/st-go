import 'dart:async';
import 'dart:typed_data';

/// 头像缩略图内存缓存（设计稿 §3 P0 角色列表/详情）：
/// 同一张图只拉一次、最多留 [limit] 张；失败不缓存，下次再试。
class AvatarCache {
  AvatarCache(this._load, {this.limit = 128});

  final Future<Uint8List?> Function(String avatar) _load;
  final int limit;
  final Map<String, Future<Uint8List?>> _inflight = {};
  final Map<String, Uint8List> _done = {};
  int _generation = 0;

  Future<Uint8List?> load(String avatar) {
    if (avatar.isEmpty) return Future.value(null);
    final done = _done[avatar];
    if (done != null) return Future.value(done);
    final running = _inflight[avatar];
    if (running != null) return running;
    final generation = _generation;
    final future = _load(avatar).then(
      (bytes) {
        if (generation != _generation) return bytes;
        _inflight.remove(avatar);
        if (bytes != null && bytes.isNotEmpty) {
          _done[avatar] = bytes;
          _trim();
        }
        return bytes;
      },
      onError: (Object _) {
        if (generation == _generation) _inflight.remove(avatar);
        return null;
      },
    );
    _inflight[avatar] = future;
    return future;
  }

  void _trim() {
    while (_done.length > limit) {
      _done.remove(_done.keys.first);
    }
  }

  /// 退出登录或系统低内存时清内存；递增代次让在途旧请求的结果失效，
  /// 既不能把旧字节写回缓存，也不能移除清空后新请求的 in-flight。
  void clear() {
    _generation++;
    _done.clear();
    _inflight.clear();
  }
}
