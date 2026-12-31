import 'dart:async';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

import 'search.dart';
import 'swipe.dart';

/// 搜索请求的不可变输入：只包含当前快照、当前 swipe 视图、标签、隐藏标签、
/// 显示正则和深度。生产环境整包发给后台 isolate，UI 线程不执行投影/匹配。
class ReaderSearchRequest {
  const ReaderSearchRequest({
    required this.messages,
    required this.query,
    required this.swipeView,
    required this.tags,
    required this.hiddenTags,
    required this.regex,
    required this.characterName,
    required this.depthByIndex,
    required this.chatKey,
  });

  final List<ChatMessage> messages;
  final String query;
  final Map<int, int> swipeView;
  final List<String> tags;
  final List<String> hiddenTags;
  final DisplayRegexConfig regex;
  final String characterName;
  final Map<int, int> depthByIndex;
  final String chatKey;
}

final _searchHtmlTag = RegExp(r'<[^>]*>');

/// 与阅读器正文使用同一显示请求与清洗结果，避免搜索结果和可见正文不一致。
String searchDisplayTextFor(DisplayRequest request) {
  final result = renderDisplay(request);
  if (result.missingBody) return '';
  var text = result.text.replaceAll('<div data-bbi-slot=""></div>', ' ');
  if (result.mode == DisplayRenderMode.html) {
    text = text.replaceAll(_searchHtmlTag, ' ');
  }
  return text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}

/// 纯 Dart 搜索执行体，可在 UI isolate 的同步测试适配器或后台 isolate 内运行。
List<MessageMatch> searchReaderMessages(
  ReaderSearchRequest request, {
  int? batchSize,
  void Function(List<MessageMatch> batch)? onBatch,
}) {
  return searchMessages(
    request.messages,
    request.query,
    displayText: (m) {
      final shown = request.swipeView[m.index] ?? initialSwipeIndex(m);
      final display = DisplayRequest(
        rawText: displayTextFor(m, shown),
        name: m.name,
        characterName: m.isUser ? '你' : request.characterName,
        isUser: m.isUser,
        isSystem: m.isSystem,
        extraType: m.extraType,
        depth: m.isSystem ? null : request.depthByIndex[m.index],
        readerTags: request.tags,
        excludedTags: request.hiddenTags,
        regex: request.regex,
        swipeIndex: shown,
        chatKey: request.chatKey,
      );
      return searchDisplayTextFor(display);
    },
    batchSize: batchSize,
    onBatch: onBatch,
  );
}

/// 主机 widget 与单元测试维持确定性同步别名；生产默认使用可取消的后台 isolate。
ReaderSearchExecutor defaultReaderSearchExecutor() {
  if (Platform.environment['FLUTTER_TEST'] == 'true') {
    return const SynchronousReaderSearchExecutor();
  }
  return IsolateReaderSearchExecutor();
}

abstract class ReaderSearchExecutor {
  bool get isSynchronous;

  /// 仅同步测试适配器返回确定结果；生产 isolate 返回 null。
  List<MessageMatch>? searchSync(ReaderSearchRequest request);

  Future<List<MessageMatch>> search(
    ReaderSearchRequest request, {
    void Function(List<MessageMatch> batch)? onBatch,
  });

  void cancel();

  Future<void> dispose();
}

/// 仅主机测试使用的同步适配器；生产路径不得使用。
class SynchronousReaderSearchExecutor implements ReaderSearchExecutor {
  const SynchronousReaderSearchExecutor();

  @override
  bool get isSynchronous => true;

  @override
  List<MessageMatch>? searchSync(ReaderSearchRequest request) =>
      searchReaderMessages(request);

  @override
  Future<List<MessageMatch>> search(
    ReaderSearchRequest request, {
    void Function(List<MessageMatch> batch)? onBatch,
  }) async => searchReaderMessages(request, onBatch: onBatch);

  @override
  void cancel() {}

  @override
  Future<void> dispose() async {}
}

sealed class ReaderSearchException implements Exception {
  const ReaderSearchException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

class ReaderSearchCancelled extends ReaderSearchException {
  const ReaderSearchCancelled() : super('search cancelled');
}

class ReaderSearchFailed extends ReaderSearchException {
  const ReaderSearchFailed() : super('isolate search failed');
}

class ReaderSearchTimeout extends ReaderSearchException {
  const ReaderSearchTimeout() : super('search budget exceeded');
}

/// 单任务搜索 isolate：一次查询只拉一个 isolate，取消/超时/异常立即 kill；
/// 迟到结果按 generation 丢弃，绝不让旧账号或旧查询的摘要覆盖当前视图。
class IsolateReaderSearchExecutor implements ReaderSearchExecutor {
  IsolateReaderSearchExecutor({this.jobTimeout = const Duration(seconds: 10)});

  final Duration jobTimeout;

  int _generation = 0;
  bool _disposed = false;
  Isolate? _isolate;
  ReceivePort? _receivePort;
  Timer? _timer;
  Completer<List<MessageMatch>>? _active;

  int debugStartedSearches = 0;
  int debugCancelledSearches = 0;

  @override
  bool get isSynchronous => false;

  @override
  List<MessageMatch>? searchSync(ReaderSearchRequest request) => null;

  @override
  Future<List<MessageMatch>> search(
    ReaderSearchRequest request, {
    void Function(List<MessageMatch> batch)? onBatch,
  }) {
    if (_disposed) {
      return Future<List<MessageMatch>>.error(
        const ReaderSearchCancelled(),
        StackTrace.current,
      );
    }
    _cancelActive();
    final generation = ++_generation;
    final completer = Completer<List<MessageMatch>>();
    _active = completer;
    final receive = ReceivePort();
    _receivePort = receive;
    final received = <MessageMatch>[];
    debugStartedSearches++;
    receive.listen((Object? message) {
      if (_disposed || generation != _generation) return;
      if (message is List && message.isNotEmpty) {
        if (message[0] == _searchBatchMessage &&
            message.length == 2 &&
            message[1] is List<MessageMatch>) {
          final batch = message[1] as List<MessageMatch>;
          if (batch.isEmpty) return;
          received.addAll(batch);
          if (onBatch != null) {
            try {
              onBatch(List<MessageMatch>.unmodifiable(batch));
            } on Object {
              _finishError(generation, completer, const ReaderSearchFailed());
            }
          }
          return;
        }
        if (message[0] == _searchDoneMessage && message.length == 1) {
          _finish(
            generation,
            completer,
            List<MessageMatch>.unmodifiable(received),
          );
          return;
        }
      }
      _finishError(generation, completer, const ReaderSearchFailed());
    });
    _timer = Timer(jobTimeout, () {
      if (_disposed || generation != _generation) return;
      _finishError(generation, completer, const ReaderSearchTimeout());
    });
    Isolate.spawn<List<Object?>>(_searchWorkerMain, <Object?>[
      receive.sendPort,
      request,
    ]).then(
      (isolate) {
        if (_disposed || generation != _generation || _active != completer) {
          isolate.kill(priority: Isolate.immediate);
          return;
        }
        _isolate = isolate;
      },
      onError: (Object error, StackTrace stack) {
        if (_disposed || generation != _generation || _active != completer) {
          return;
        }
        _finishError(generation, completer, const ReaderSearchFailed());
      },
    );
    return completer.future;
  }

  void _finish(
    int generation,
    Completer<List<MessageMatch>> completer,
    List<MessageMatch> result,
  ) {
    if (generation != _generation) return;
    _cleanupActive();
    if (!completer.isCompleted) completer.complete(result);
  }

  void _finishError(
    int generation,
    Completer<List<MessageMatch>> completer,
    ReaderSearchException error,
  ) {
    if (generation != _generation) return;
    _cleanupActive();
    if (!completer.isCompleted) completer.completeError(error);
  }

  void _cleanupActive() {
    _timer?.cancel();
    _timer = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _receivePort?.close();
    _receivePort = null;
    _active = null;
  }

  void _cancelActive() {
    final active = _active;
    if (active == null && _isolate == null && _receivePort == null) return;
    _generation++;
    debugCancelledSearches++;
    _cleanupActive();
    if (active != null && !active.isCompleted) {
      active.completeError(const ReaderSearchCancelled());
    }
  }

  @override
  void cancel() => _cancelActive();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _cancelActive();
    _disposed = true;
  }
}

const int _searchBatchMessage = 0;
const int _searchDoneMessage = 1;
const int _searchErrorMessage = 2;
const int _searchWorkerBatchSize = 128;

void _searchWorkerMain(List<Object?> args) {
  final port = args[0] as SendPort;
  final request = args[1] as ReaderSearchRequest;
  try {
    searchReaderMessages(
      request,
      batchSize: _searchWorkerBatchSize,
      onBatch: (batch) {
        if (batch.isNotEmpty) {
          port.send(<Object>[_searchBatchMessage, batch]);
        }
      },
    );
    port.send(const <Object>[_searchDoneMessage]);
  } on Object {
    try {
      port.send(const <Object>[_searchErrorMessage]);
    } on Object {
      // 接收端已关闭时忽略错误回传失败。
    }
  }
}
