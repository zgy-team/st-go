import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';

/// 拉取单张聊天配图：成功返回位图字节；404/空响应返回 null；其余失败抛
/// [StException]。由当前会话的 [SillyTavernClient.fetchChatImage] 提供。
typedef ChatImageFetcher = Future<Uint8List?> Function(String path);

/// 可取消的单张配图拉取；由客户端 [ChatImageRequest] 中断在途 HTTP。
typedef CancellableChatImageFetcher = Future<Uint8List?> Function(
  String path,
  ChatImageRequest request,
);

/// 一代在途请求被 refresh 取代后，记录其后继 future 供 CANCELED 的原调用方跟随。
class _ImageLoadSlot {
  Future<Uint8List?>? replacement;
}

/// 进程内聊天配图 LRU 缓存，按服务器 + 已认证账号作用域实例化。
///
/// - 上限同时受字节数（默认 64 MiB）与条目数（默认 256）约束；
/// - 同路径并发请求合并为一次下载；
/// - 404/空结果不缓存（迟到图在下次快照变化后自动重新请求）；
/// - [refresh] 强制跳过旧缓存与旧请求，用于失败重试；
/// - [dispose] 后清空所有条目并拒绝写入迟到结果，切账号/注销时由 provider
///   自动调用，避免上一账号的图片留在内存里被下一账号展示。
class ChatImageCache {
  ChatImageCache({
    this.fetch,
    this.cancellableFetch,
    this.scope = '',
    this.maxBytes = 64 * 1024 * 1024,
    this.maxEntries = 256,
  }) : assert(fetch != null || cancellableFetch != null, 'fetch required'),
       assert(maxBytes > 0, 'maxBytes must be positive'),
       assert(maxEntries > 0, 'maxEntries must be positive');

  final ChatImageFetcher? fetch;
  final CancellableChatImageFetcher? cancellableFetch;
  final String scope;
  final int maxBytes;
  final int maxEntries;

  final Map<String, Uint8List> _entries = {};
  final Map<String, Future<Uint8List?>> _inflight = {};
  final Map<String, ChatImageRequest> _requests = {};
  final Map<String, _ImageLoadSlot> _slots = {};
  final Map<String, int> _watchers = {};
  final Map<String, int> _epochs = {};
  int _bytes = 0;
  int _generation = 0;
  bool _disposed = false;

  int get currentBytes => _bytes;
  int get length => _entries.length;

  /// 记录一个可见引用（如配图 Widget 挂载）；引用数为零时取消在途下载。
  void retain(String path) {
    if (_disposed) return;
    _watchers[path] = (_watchers[path] ?? 0) + 1;
  }

  /// 释放一个可见引用；最后一个引用离开且该路径仍在下载时取消 HTTP，
  /// 并让旧请求作废（之后重新进入可视区域会发起新请求）。
  void release(String path) {
    if (_disposed) return;
    final left = (_watchers[path] ?? 0) - 1;
    if (left > 0) {
      _watchers[path] = left;
      return;
    }
    _watchers.remove(path);
    if (!_inflight.containsKey(path)) return;
    _requests.remove(path)?.cancel();
    _inflight.remove(path);
    _slots.remove(path);
    _epochs[path] = (_epochs[path] ?? 0) + 1;
  }

  /// 同步读取已缓存字节并刷新 LRU 顺序；未命中返回 null。
  Uint8List? peek(String path) {
    if (_disposed) return null;
    final value = _entries.remove(path);
    if (value != null) _entries[path] = value;
    return value;
  }

  /// 读取或下载配图。[refresh] 为 true 时忽略旧缓存并开启新一轮请求。
  Future<Uint8List?> load(String path, {bool refresh = false}) {
    if (_disposed) return Future.value(null);
    _ImageLoadSlot? previousSlot;
    if (refresh) {
      _dropEntry(path);
      _epochs[path] = (_epochs[path] ?? 0) + 1;
      final previous = _requests.remove(path);
      previousSlot = _slots[path];
      previous?.cancel();
      _inflight.remove(path);
    } else {
      final cached = peek(path);
      if (cached != null) return Future.value(cached);
      final pending = _inflight[path];
      if (pending != null) return pending;
    }
    final epoch = _epochs[path] ?? 0;
    final generation = _generation;
    final request = cancellableFetch == null ? null : ChatImageRequest();
    final slot = _ImageLoadSlot();
    late final Future<Uint8List?> future;
    future = () async {
      try {
        Uint8List? bytes;
        try {
          final cancellable = cancellableFetch;
          if (cancellable != null) {
            bytes = await cancellable(path, request!);
          } else {
            bytes = await fetch!(path);
          }
        } on StException catch (e) {
          if (e.code == 'CANCELED') {
            final replacement = slot.replacement;
            if (!_disposed && replacement != null) {
              // refresh 取消了旧请求：原调用方跟随替代请求，避免把取消误判成缺失。
              return await replacement;
            }
            return null;
          }
          rethrow;
        }
        if (_disposed || generation != _generation) return bytes;
        if (epoch != (_epochs[path] ?? 0)) return bytes;
        if (bytes == null || bytes.isEmpty) return null;
        _put(path, bytes);
        return bytes;
      } finally {
        if (identical(_inflight[path], future) &&
            epoch == (_epochs[path] ?? 0)) {
          _inflight.remove(path);
          if (identical(_requests[path], request)) _requests.remove(path);
          if (identical(_slots[path], slot)) _slots.remove(path);
        }
      }
    }();
    _inflight[path] = future;
    _slots[path] = slot;
    if (request != null) _requests[path] = request;
    previousSlot?.replacement = future;
    return future;
  }

  /// 移除单个缓存条目并同步扣除字节账本，避免 refresh/替换时虚增占用。
  void _dropEntry(String path) {
    final old = _entries.remove(path);
    if (old != null) _bytes -= old.length;
  }

  void _put(String path, Uint8List bytes) {
    _dropEntry(path);
    if (bytes.length > maxBytes) return;
    while (_entries.isNotEmpty &&
        (_bytes + bytes.length > maxBytes || _entries.length >= maxEntries)) {
      final oldestKey = _entries.keys.first;
      final oldest = _entries.remove(oldestKey)!;
      _bytes -= oldest.length;
      _epochs[oldestKey] = (_epochs[oldestKey] ?? 0) + 1;
    }
    _entries[path] = bytes;
    _bytes += bytes.length;
  }

  /// 清空条目并使所有在途请求作废（仍可把结果返回给已发起的调用方，但不落缓存）。
  void clear() {
    _generation++;
    _entries.clear();
    _bytes = 0;
    _inflight.clear();
    _requests.clear();
    _slots.clear();
    _epochs.clear();
  }

  /// 释放缓存：清空并拒绝后续加载，用于会话销毁/切账号。
  void dispose() {
    for (final request in _requests.values) {
      request.cancel();
    }
    clear();
    _watchers.clear();
    _disposed = true;
  }
}

/// 保存配图时发现所属账号或会话已失效，取消写入且不提示为失败。
class ChatImageSaveCancelled implements Exception {
  const ChatImageSaveCancelled();
}

/// 保存配图到应用文档目录 `chat_images/` 下；返回实际文件路径。
///
/// [isAllowed] 在读取目录、创建目录、写入前后及改名落盘后复核；账号切换或注销后返回
/// false，此时抛出 [ChatImageSaveCancelled]，不留下旧账号的配图文件，也不
/// 覆盖之前已经保存成功的同名图片。不同来源的同名图片使用编号后的文件名，
/// 内容完全相同的重复保存复用已有文件。进程内并发保存按发起顺序串行选择
/// 编号并落盘，后一个保存能看到前一个已落盘的文件，不会选中同一目标。
Future<String> saveChatImageBytes(
  Uint8List bytes,
  String path, {
  Directory? directory,
  bool Function()? isAllowed,
}) async {
  void checkAllowed() {
    if (isAllowed != null && !isAllowed()) {
      throw const ChatImageSaveCancelled();
    }
  }

  checkAllowed();
  // 用显式等待队列，而不是等待上一个调用留下的已完成 Future：空闲时
  // 直接拿锁，避免旧调用所在 Zone 结束后新调用一直等不到调度；并发调用
  // 仍按 FIFO 串行化，前一个成功、失败或取消都必须释放锁给下一个。
  if (_imageSaveInFlight) {
    final turn = Completer<void>();
    _imageSaveWaiters.add(turn);
    await turn.future;
  }
  _imageSaveInFlight = true;
  try {
    checkAllowed();
    return await _saveChatImageBytesLocked(
      bytes,
      path,
      directory: directory,
      checkAllowed: checkAllowed,
    );
  } finally {
    if (_imageSaveWaiters.isNotEmpty) {
      _imageSaveWaiters.removeAt(0).complete();
    } else {
      _imageSaveInFlight = false;
    }
  }
}

bool _imageSaveInFlight = false;
final List<Completer<void>> _imageSaveWaiters = <Completer<void>>[];

Future<String> _saveChatImageBytesLocked(
  Uint8List bytes,
  String path, {
  Directory? directory,
  required void Function() checkAllowed,
}) async {
  final root = directory ?? await getApplicationDocumentsDirectory();
  checkAllowed();
  final dir = Directory('${root.path}${Platform.pathSeparator}chat_images');
  await dir.create(recursive: true);
  checkAllowed();
  final sep = Platform.pathSeparator;
  final baseName = chatImageFileName(path);
  late File target;
  var index = 1;
  while (true) {
    final candidate = File(
      '${dir.path}$sep${_numberedImageFileName(baseName, index)}',
    );
    if (!await candidate.exists()) {
      target = candidate;
      break;
    }
    if (_sameImageBytes(await candidate.readAsBytes(), bytes)) {
      checkAllowed();
      return candidate.path;
    }
    index++;
  }

  // 先写临时文件再改名：旧图片在保存真正完成前纹丝不动，取消或失败只清理
  // 本次临时文件，不能删除之前已经保存成功的图片。
  final temp = File(
    '${dir.path}$sep.stgo-save-$pid-${DateTime.now().microsecondsSinceEpoch}-$_tempImageSaveSequence.tmp',
  );
  _tempImageSaveSequence++;
  var renamed = false;
  try {
    await temp.writeAsBytes(bytes, flush: true);
    checkAllowed();
    await temp.rename(target.path);
    renamed = true;
    // 改名本身也是异步落盘：期间可能已经注销或切换账号。此时新文件
    // 已经出现，必须撤销本次新文件，不能把旧账号的图片当保存成功留下。
    try {
      checkAllowed();
    } on ChatImageSaveCancelled {
      try {
        await target.delete();
      } on Object {
        // 即使清理失败也不能把已撤销的保存报告为成功。
      }
      throw const ChatImageSaveCancelled();
    }
    return target.path;
  } finally {
    if (!renamed) {
      try {
        if (await temp.exists()) await temp.delete();
      } on Object {
        // 临时文件清理失败也不能把未完成的保存当作成功。
      }
    }
  }
}

int _tempImageSaveSequence = 0;

String _numberedImageFileName(String base, int index) {
  if (index <= 1) return base;
  final dot = base.lastIndexOf('.');
  if (dot <= 0) return '$base ($index)';
  return '${base.substring(0, dot)} ($index)${base.substring(dot)}';
}

bool _sameImageBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 取受限配图路径中的文件名并替换跨平台非法字符，防止落盘越界。
String chatImageFileName(String path) {
  // 末尾斜杠时取到空字符串并回退，不能把上一级目录名当作文件名。
  final raw = path.split('/').last;
  var safe = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (safe.isEmpty || safe == '.' || safe == '..') safe = 'chat_image.png';
  return safe;
}

/// 单张聊天配图：加载中 / 失败重试 / 缺失 / 位图展示 + 点击全屏缩放查看。
class ChatImageTile extends StatefulWidget {
  const ChatImageTile({
    super.key,
    required this.cache,
    required this.path,
    this.debugId,
    this.canSave,
    this.invalidation,
  });

  final ChatImageCache? cache;
  final String path;

  /// 同一楼内可能存在相同路径的多个槽位；用稳定且唯一的调试标识生成 key。
  final String? debugId;

  /// 是否仍属于当前账号/会话；全屏查看与保存前后都会复核。
  final bool Function()? canSave;

  /// 账号切换或注销时触发，通知已打开的全屏查看器撤销并关闭。
  final Listenable? invalidation;

  @override
  State<ChatImageTile> createState() => _ChatImageTileState();
}

class _ChatImageTileState extends State<ChatImageTile> {
  Uint8List? _bytes;
  bool _loading = true;
  bool _missing = false;
  String? _errorText;
  int _request = 0;
  ChatImageCache? _watchedCache;
  String? _watchedPath;

  void _watch() {
    final cache = widget.cache;
    _watchedCache = cache;
    _watchedPath = widget.path;
    cache?.retain(widget.path);
  }

  void _unwatch() {
    _watchedCache?.release(_watchedPath ?? '');
    _watchedCache = null;
    _watchedPath = null;
  }

  @override
  void initState() {
    super.initState();
    _watch();
    unawaited(_load(notify: false));
  }

  @override
  void didUpdateWidget(covariant ChatImageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cache, widget.cache) ||
        oldWidget.path != widget.path) {
      _unwatch();
      _watch();
      _bytes = null;
      _loading = true;
      _missing = false;
      _errorText = null;
      unawaited(_load(notify: false));
    }
  }

  @override
  void dispose() {
    _unwatch();
    _request++;
    super.dispose();
  }

  Future<void> _load({bool refresh = false, bool notify = true}) async {
    final token = ++_request;
    final cache = widget.cache;
    if (notify && mounted) {
      setState(() {
        _loading = true;
        _missing = false;
        _errorText = null;
      });
    } else {
      _loading = true;
      _missing = false;
      _errorText = null;
    }
    if (cache == null) {
      if (!mounted || token != _request) return;
      setState(() {
        _loading = false;
        _errorText = '未登录，无法加载配图';
      });
      return;
    }
    try {
      final bytes = await cache.load(widget.path, refresh: refresh);
      if (!mounted || token != _request) return;
      setState(() {
        _loading = false;
        _bytes = bytes;
        _missing = bytes == null;
        _errorText = null;
      });
    } on StException catch (e) {
      if (!mounted || token != _request) return;
      setState(() {
        _loading = false;
        _bytes = null;
        _errorText = e.userMessage;
      });
    } on Object {
      if (!mounted || token != _request) return;
      setState(() {
        _loading = false;
        _bytes = null;
        _errorText = '配图加载失败';
      });
    }
  }

  void _openViewer() {
    final bytes = _bytes;
    if (bytes == null) return;
    unawaited(
      showChatImageViewer(
        context,
        bytes: bytes,
        path: widget.path,
        canSave: widget.canSave,
        invalidation: widget.invalidation,
      ),
    );
  }

  Widget _statusBox(
    BuildContext context, {
    required IconData icon,
    required Widget child,
    bool retry = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: DefaultTextStyle.merge(
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
              child: child,
            ),
          ),
          if (retry)
            TextButton(
              key: const ValueKey('chat-image-retry'),
              onPressed: () => unawaited(_load(refresh: true)),
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return _statusBox(
        context,
        icon: Icons.image_outlined,
        child: Row(
          children: const [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('配图加载中…'),
          ],
        ),
      );
    }
    final errorText = _errorText;
    if (errorText != null) {
      return _statusBox(
        context,
        icon: Icons.broken_image_outlined,
        retry: true,
        child: Text(errorText),
      );
    }
    if (_missing) {
      return _statusBox(
        context,
        icon: Icons.image_not_supported_outlined,
        child: const Text('配图不存在（可能已被删除）'),
      );
    }
    final bytes = _bytes;
    if (bytes == null) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final logicalWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 320.0;
        final cacheWidth = (logicalWidth * dpr).clamp(64, 1400).round();
        return GestureDetector(
          key: ValueKey('chat-image-${widget.debugId ?? widget.path}'),
          onTap: _openViewer,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            // 图片解码前也要保持可见、可点击的预览区域，避免布局塌陷到 0 高。
            child: SizedBox(
              height: 240,
              width: double.infinity,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.04),
                child: Image.memory(
                  bytes,
                  key: ValueKey(
                    'chat-image-bytes-${widget.debugId ?? widget.path}',
                  ),
                  cacheWidth: cacheWidth,
                  fit: BoxFit.contain,
                  width: double.infinity,
                  height: double.infinity,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _statusBox(
                    context,
                    icon: Icons.broken_image_outlined,
                    retry: true,
                    child: const Text('图片解码失败'),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 全屏查看配图：双指缩放/拖动，顶部可关闭或保存到应用文档目录。
Future<void> showChatImageViewer(
  BuildContext context, {
  required Uint8List bytes,
  required String path,
  bool Function()? canSave,
  Listenable? invalidation,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black,
    builder: (_) => _ChatImageViewer(
      bytes: bytes,
      path: path,
      canSave: canSave,
      invalidation: invalidation,
    ),
  );
}

class _ChatImageViewer extends StatefulWidget {
  const _ChatImageViewer({
    required this.bytes,
    required this.path,
    this.canSave,
    this.invalidation,
  });
  final Uint8List bytes;
  final String path;
  final bool Function()? canSave;
  final Listenable? invalidation;

  @override
  State<_ChatImageViewer> createState() => _ChatImageViewerState();
}

class _ChatImageViewerState extends State<_ChatImageViewer> {
  bool _saving = false;
  bool _revoked = false;

  @override
  void initState() {
    super.initState();
    widget.invalidation?.addListener(_onInvalidated);
    // 监听器建立前会话可能已经失效（通知早于查看器首帧）；立即按当前
    // canSave 判定，避免旧账号配图仍停留在屏幕上。
    if (!(widget.canSave?.call() ?? true)) _onInvalidated();
  }

  @override
  void didUpdateWidget(covariant _ChatImageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.invalidation, widget.invalidation)) {
      oldWidget.invalidation?.removeListener(_onInvalidated);
      widget.invalidation?.addListener(_onInvalidated);
    }
  }

  @override
  void dispose() {
    widget.invalidation?.removeListener(_onInvalidated);
    super.dispose();
  }

  bool _allowed() => !_revoked && (widget.canSave?.call() ?? true);

  void _onInvalidated() {
    if (!mounted || _revoked) return;
    // 回调可能发生在阅读器重建期间，不能同步 setState/Navigator.pop。
    _revoked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {});
      if (!_saving) _dismissRevoked();
    });
  }

  void _dismissRevoked() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_revoked || _saving) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else {
        // 其他弹窗盖在上面时只移除本查看器，不误关用户的当前页面。
        navigator.removeRoute(route);
      }
    });
  }

  Future<void> _save() async {
    if (_saving || !_allowed()) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final saved = await saveChatImageBytes(
        widget.bytes,
        widget.path,
        isAllowed: _allowed,
      );
      if (!mounted || !_allowed()) return;
      messenger?.showSnackBar(SnackBar(content: Text('已保存图片：$saved')));
    } on ChatImageSaveCancelled {
      // 会话已失效：不落盘、不提示失败，由 finally 收尾关闭查看器。
    } on Object {
      if (!mounted || !_allowed()) return;
      messenger?.showSnackBar(const SnackBar(content: Text('保存图片失败')));
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        if (_revoked) _dismissRevoked();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 全屏查看也按屏幕物理宽度降采样，避免 12 MiB 压缩图解码成超大位图。
    final viewWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final viewerCacheWidth = (viewWidth * dpr).clamp(64, 2048).round();
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 6,
                child: Center(
                  child: Image.memory(
                    widget.bytes,
                    cacheWidth: viewerCacheWidth,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Row(
                children: [
                  IconButton(
                    tooltip: '关闭',
                    color: Colors.white,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '保存图片',
                    color: Colors.white,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_outlined),
                    onPressed: (_saving || !_allowed()) ? null : _save,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
