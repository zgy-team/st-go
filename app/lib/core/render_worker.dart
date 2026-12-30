import 'dart:async';
import 'dart:collection';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:st_render_assets/st_render_assets.dart';

/// 生产默认使用持久 isolate；主机 widget 测试保持历史同步别名与确定性断言。
DisplayRenderer defaultDisplayRenderer() {
  if (Platform.environment['FLUTTER_TEST'] == 'true') {
    return const SynchronousDisplayRenderer();
  }
  return IsolateDisplayRenderer();
}

/// 阅读器正文渲染执行器（Issue #5）。
///
/// UI 只提交不可变请求并等待安全结果；生产默认使用可销毁的持久 isolate，
/// 单个显示正则超过预算时 kill 并重建 worker，不把未清洗原文回退到界面。
abstract class DisplayRenderer {
  /// 同步实现只用于既有主机测试的确定性别名；生产 isolate 返回 false。
  bool get isSynchronous;

  DisplayResult? renderSync(DisplayRequest request);

  Future<DisplayResult> render({
    required String requestKey,
    required DisplayRequest request,
  });

  void cancelAll();

  Future<void> dispose();
}

/// 仅主机测试使用的同步适配器；生产路径不得使用。
class SynchronousDisplayRenderer implements DisplayRenderer {
  const SynchronousDisplayRenderer();

  @override
  bool get isSynchronous => true;

  @override
  DisplayResult renderSync(DisplayRequest request) => renderDisplay(request);

  @override
  Future<DisplayResult> render({
    required String requestKey,
    required DisplayRequest request,
  }) async => renderDisplay(request);

  @override
  void cancelAll() {}

  @override
  Future<void> dispose() async {}
}

sealed class RenderJobException implements Exception {
  const RenderJobException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

class RenderJobTimeout extends RenderJobException {
  const RenderJobTimeout(this.requestKey) : super('render budget exceeded');

  final String requestKey;
}

class RenderExecutionFailed extends RenderJobException {
  const RenderExecutionFailed() : super('isolate render failed');
}

class RenderCancelled extends RenderJobException {
  const RenderCancelled() : super('render cancelled');
}

class RenderQueueFull extends RenderJobException {
  const RenderQueueFull() : super('render queue full');
}

class _PendingRenderJob {
  _PendingRenderJob({
    required this.id,
    required this.key,
    required this.request,
  });

  final int id;
  final String key;
  final DisplayRequest request;
  final Completer<DisplayResult> completer = Completer<DisplayResult>();
}

/// 单个持久 isolate 渲染服务：串行执行、按键去重、有界队列、逐任务预算、
/// 超时/异常即销毁重建，并可一次性取消当前全部代次。
class IsolateDisplayRenderer implements DisplayRenderer {
  IsolateDisplayRenderer({
    this.jobTimeout = const Duration(milliseconds: 1500),
    this.queueCapacity = 32,
  }) : assert(queueCapacity > 0, 'queueCapacity must be positive');

  final Duration jobTimeout;
  final int queueCapacity;

  final Queue<_PendingRenderJob> _queue = Queue<_PendingRenderJob>();
  final Map<String, _PendingRenderJob> _pendingByKey =
      <String, _PendingRenderJob>{};

  ReceivePort? _receivePort;
  Isolate? _isolate;
  Future<SendPort>? _spawnFuture;
  Completer<SendPort>? _spawnReady;
  _PendingRenderJob? _inFlight;
  Timer? _jobTimer;
  int _nextJobId = 1;
  int _generation = 0;
  bool _disposed = false;

  /// 以下计数只在 debug/测试断言使用，不参与业务逻辑。
  int debugStartedJobs = 0;
  int debugRestarts = 0;
  int get debugQueuedJobs => _queue.length;
  bool get debugHasWorker => _isolate != null;

  @override
  bool get isSynchronous => false;

  @override
  DisplayResult? renderSync(DisplayRequest request) => null;

  @override
  Future<DisplayResult> render({
    required String requestKey,
    required DisplayRequest request,
  }) {
    if (_disposed) {
      return Future<DisplayResult>.error(
        const RenderCancelled(),
        StackTrace.current,
      );
    }
    final existing = _pendingByKey[requestKey];
    if (existing != null) return existing.completer.future;
    if (_queue.length >= queueCapacity) {
      return Future<DisplayResult>.error(
        const RenderQueueFull(),
        StackTrace.current,
      );
    }
    final job = _PendingRenderJob(
      id: _nextJobId++,
      key: requestKey,
      request: request,
    );
    _pendingByKey[requestKey] = job;
    _queue.addLast(job);
    unawaited(_drain());
    return job.completer.future;
  }

  Future<void> _drain() async {
    if (_disposed || _inFlight != null || _queue.isEmpty) return;
    final generation = _generation;
    SendPort port;
    try {
      port = await _ensureWorker();
    } on Object {
      if (_disposed || generation != _generation) return;
      _spawnFuture = null;
      _failQueued(const RenderExecutionFailed());
      return;
    }
    if (_disposed || generation != _generation || _inFlight != null) return;
    if (_queue.isEmpty) return;
    final job = _queue.removeFirst();
    _inFlight = job;
    debugStartedJobs++;
    _jobTimer?.cancel();
    _jobTimer = Timer(jobTimeout, () => _onJobTimeout(job, generation));
    try {
      port.send(<Object>[job.id, job.request]);
    } on Object {
      _onIsolateLost(generation);
    }
  }

  Future<SendPort> _ensureWorker() {
    final existing = _spawnFuture;
    if (existing != null) return existing;
    final generation = _generation;
    final future = _spawnWorker(generation);
    _spawnFuture = future;
    return future;
  }

  Future<SendPort> _spawnWorker(int generation) async {
    final receive = ReceivePort();
    final ready = Completer<SendPort>();
    _spawnReady = ready;
    receive.listen((Object? message) {
      if (generation != _generation || _disposed) {
        if (!ready.isCompleted) ready.completeError(const RenderCancelled());
        receive.close();
        return;
      }
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (!ready.isCompleted) {
        ready.completeError(const RenderExecutionFailed());
        receive.close();
        return;
      }
      _onWorkerMessage(message, generation);
    });
    Isolate isolate;
    try {
      isolate = await Isolate.spawn<SendPort>(
        _renderWorkerMain,
        receive.sendPort,
        onError: receive.sendPort,
        onExit: receive.sendPort,
        errorsAreFatal: true,
      );
    } on Object {
      receive.close();
      if (identical(_spawnReady, ready)) _spawnReady = null;
      rethrow;
    }
    if (_disposed || generation != _generation) {
      isolate.kill(priority: Isolate.immediate);
      receive.close();
      if (identical(_spawnReady, ready)) _spawnReady = null;
      throw const RenderCancelled();
    }
    _receivePort = receive;
    _isolate = isolate;
    try {
      final port = await ready.future;
      if (identical(_spawnReady, ready)) _spawnReady = null;
      return port;
    } on Object {
      if (identical(_spawnReady, ready)) _spawnReady = null;
      if (identical(_receivePort, receive)) _receivePort = null;
      if (identical(_isolate, isolate)) _isolate = null;
      isolate.kill(priority: Isolate.immediate);
      receive.close();
      rethrow;
    }
  }

  void _onWorkerMessage(Object? message, int generation) {
    if (_disposed || generation != _generation) return;
    if (message == null) {
      _onIsolateLost(generation);
      return;
    }
    if (message is! List || message.length != 3 || message[0] is! int) {
      _onIsolateLost(generation);
      return;
    }
    final job = _inFlight;
    if (job == null || job.id != message[0]) return;
    _jobTimer?.cancel();
    _jobTimer = null;
    _inFlight = null;
    _pendingByKey.remove(job.key);
    if (message[1] == true && message[2] is DisplayResult) {
      job.completer.complete(message[2] as DisplayResult);
    } else {
      job.completer.completeError(const RenderExecutionFailed());
    }
    unawaited(_drain());
  }

  void _onJobTimeout(_PendingRenderJob job, int generation) {
    if (_disposed || generation != _generation || !identical(_inFlight, job)) {
      return;
    }
    _jobTimer = null;
    _inFlight = null;
    _pendingByKey.remove(job.key);
    if (!job.completer.isCompleted) {
      job.completer.completeError(RenderJobTimeout(job.key));
    }
    _killWorker();
    unawaited(_drain());
  }

  void _onIsolateLost(int generation) {
    if (_disposed || generation != _generation) return;
    _jobTimer?.cancel();
    _jobTimer = null;
    final job = _inFlight;
    _inFlight = null;
    if (job != null) {
      _pendingByKey.remove(job.key);
      if (!job.completer.isCompleted) {
        job.completer.completeError(const RenderExecutionFailed());
      }
    }
    _killWorker();
    unawaited(_drain());
  }

  void _killWorker() {
    debugRestarts++;
    _spawnFuture = null;
    final ready = _spawnReady;
    _spawnReady = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(const RenderCancelled());
    }
    final isolate = _isolate;
    _isolate = null;
    isolate?.kill(priority: Isolate.immediate);
    final receive = _receivePort;
    _receivePort = null;
    receive?.close();
  }

  void _failQueued(RenderJobException error) {
    final pending = <_PendingRenderJob>[?_inFlight, ..._queue];
    _inFlight = null;
    _jobTimer?.cancel();
    _jobTimer = null;
    _queue.clear();
    _pendingByKey.clear();
    for (final job in pending) {
      if (!job.completer.isCompleted) job.completer.completeError(error);
    }
  }

  @override
  void cancelAll() {
    final pending = <_PendingRenderJob>[?_inFlight, ..._queue];
    _inFlight = null;
    _jobTimer?.cancel();
    _jobTimer = null;
    _queue.clear();
    _pendingByKey.clear();
    _generation++;
    _killWorker();
    for (final job in pending) {
      if (!job.completer.isCompleted) {
        job.completer.completeError(const RenderCancelled());
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    cancelAll();
    _disposed = true;
  }
}

void _renderWorkerMain(SendPort mainPort) {
  final receive = ReceivePort();
  mainPort.send(receive.sendPort);
  receive.listen((Object? message) {
    if (message is! List || message.length != 2 || message[0] is! int) {
      return;
    }
    final id = message[0] as int;
    final request = message[1] as DisplayRequest;
    try {
      final result = renderDisplay(request);
      mainPort.send(<Object>[id, true, result]);
    } on Object {
      mainPort.send(<Object>[id, false, '']);
    }
  });
}
