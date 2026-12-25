// M0.5 性能基准原型入口（不带上线的独立入口，不进 app 路由）。
//
// 用法（Linux desktop profile 构建下运行）：
//   STGO_BENCH_ROUTE=md|html|mixed STGO_BENCH_FIXTURE=<chat_2000.json> STGO_BENCH_OUT=out.json \
//     build/linux/x64/profile/bundle/st_go_bench
//
// Android 模拟器/真机可没有进程环境变量，改用 --dart-define 传入路径与输出：
//   flutter build apk --profile -t lib/bench/bench_main.dart \
//     --dart-define=STGO_BENCH_ROUTE=md \
//     --dart-define=STGO_BENCH_FIXTURE=/storage/emulated/0/Android/data/com.zgyteam.st_go/files/chat_2000.json \
//     --dart-define=STGO_BENCH_OUT=/storage/emulated/0/Android/data/com.zgyteam.st_go/files/bench_md.json
//
// 观测：首屏首帧耗时（数据解析后到列表完成布局）、滚动期间 FrameTiming、进程内存。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:markdown/markdown.dart' show markdownToHtml;

const _style = TextStyle(fontSize: 15, height: 1.4);

class Floor {
  Floor(
    this.name,
    this.isUser,
    this.mes,
    this.extraType,
    this.hasImage, [
    this.html,
  ]);
  final String name;
  final bool isUser;
  final String mes;
  final String extraType;
  final bool hasImage;
  final String? html;
}

// html 路线：在 isolate 里把 markdown 转成 HTML（模拟 worker 的预处理）。
Future<({List<Floor> floors, int convertUs})> _loadFixture(
  String path,
  String route,
) {
  return Isolate.run(() {
    final raw = File(path).readAsStringSync();
    final doc = jsonDecode(raw) as Map<String, dynamic>;
    final list = (doc['messages'] as List).cast<Map<String, dynamic>>();
    final floors = <Floor>[];
    final sw = Stopwatch()..start();
    for (final m in list) {
      final extra = (m['extra'] as Map?)?.cast<String, dynamic>() ?? const {};
      final mes = (m['mes'] ?? '') as String;
      floors.add(
        Floor(
          (m['name'] ?? '') as String,
          (m['is_user'] ?? false) as bool,
          mes,
          (extra['type'] ?? '') as String,
          extra['bbiImage'] != null,
          route == 'html' ? markdownToHtml(mes) : null,
        ),
      );
    }
    return (
      floors: floors,
      convertUs: route == 'html' ? sw.elapsedMicroseconds : 0,
    );
  });
}

void main() {
  final route = _benchSetting(
    'STGO_BENCH_ROUTE',
    const String.fromEnvironment('STGO_BENCH_ROUTE'),
    'md',
  );
  final fixture = _benchSetting(
    'STGO_BENCH_FIXTURE',
    const String.fromEnvironment('STGO_BENCH_FIXTURE'),
    'tooling/bench/fixtures/chat_2000.json',
  );
  final out = _benchSetting(
    'STGO_BENCH_OUT',
    const String.fromEnvironment('STGO_BENCH_OUT'),
    'bench_$route.json',
  );
  runApp(BenchApp(route: route, fixture: fixture, out: out));
}

/// Desktop 继续读取进程环境变量；Android 用 `--dart-define` 作为回退。
String _benchSetting(String envKey, String defineValue, String fallback) {
  final fromEnv = Platform.environment[envKey];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  if (defineValue.isNotEmpty) return defineValue;
  return fallback;
}

class BenchApp extends StatelessWidget {
  const BenchApp({
    super.key,
    required this.route,
    required this.fixture,
    required this.out,
  });
  final String route;
  final String fixture;
  final String out;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: BenchPage(route: route, fixture: fixture, out: out),
    );
  }
}

class BenchPage extends StatefulWidget {
  const BenchPage({
    super.key,
    required this.route,
    required this.fixture,
    required this.out,
  });
  final String route;
  final String fixture;
  final String out;

  @override
  State<BenchPage> createState() => _BenchPageState();
}

class _BenchPageState extends State<BenchPage> {
  final _controller = ScrollController();
  final _frames = <FrameTiming>[];
  final _watch = Stopwatch();

  List<Floor>? _floors;
  Duration? _parseDuration;
  int _convertUs = 0;
  Duration? _dataAt;
  Duration? _firstFrameAfterData;
  final _stepTimesUs = <int>[];

  @override
  void initState() {
    super.initState();
    _watch.start();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _load();
  }

  Future<void> _load() async {
    final sw = Stopwatch()..start();
    final res = await _loadFixture(widget.fixture, widget.route);
    _parseDuration = sw.elapsed;
    _convertUs = res.convertUs;
    if (!mounted) return;
    setState(() => _floors = res.floors);
    _dataAt = _watch.elapsed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _firstFrameAfterData = _watch.elapsed - (_dataAt ?? _watch.elapsed);
      _runScroll();
    });
  }

  void _onTimings(List<FrameTiming> timings) => _frames.addAll(timings);

  Future<void> _runScroll() async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final pos = _controller.position;
    final step = pos.viewportDimension * 0.8;
    final startFrames = _frames.length;
    double offset = pos.pixels;
    for (int i = 0; i < 400; i++) {
      final sw = Stopwatch()..start();
      offset = (offset + step).clamp(0.0, pos.maxScrollExtent);
      _controller.jumpTo(offset);
      await WidgetsBinding.instance.endOfFrame;
      _stepTimesUs.add(sw.elapsedMicroseconds);
      if (offset >= pos.maxScrollExtent) break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final scrollFrames = _frames.sublist(startFrames);

    final result = <String, dynamic>{
      'route': widget.route,
      'floors': _floors?.length ?? 0,
      'parse_ms': (_parseDuration?.inMicroseconds ?? 0) / 1000,
      'convert_ms': _convertUs / 1000,
      'first_frame_after_data_ms':
          (_firstFrameAfterData?.inMicroseconds ?? 0) / 1000,
      'scroll_frames': scrollFrames.length,
      'scroll_steps': _stepTimesUs.length,
      'step_wall_us': _stepTimesUs,
      'scroll_build_us': scrollFrames
          .map((f) => f.buildDuration.inMicroseconds)
          .toList(),
      'scroll_raster_us': scrollFrames
          .map((f) => f.rasterDuration.inMicroseconds)
          .toList(),
      'scroll_total_us': scrollFrames
          .map((f) => f.totalSpan.inMicroseconds)
          .toList(),
      'scroll_vsync_us': scrollFrames
          .map((f) => f.vsyncOverhead.inMicroseconds)
          .toList(),
      'rss_kb': _memKb('VmRSS'),
      'pss_kb': _pssKb(),
      'floors_with': {
        'html': _floors?.where((f) => f.mes.contains('<div')).length ?? 0,
        'code': _floors?.where((f) => f.mes.contains('```')).length ?? 0,
      },
    };
    await File(widget.out)
        .writeAsString(const JsonEncoder.withIndent('  ').convert(result));
    stdout.writeln('wrote ${widget.out}');
    exit(0);
  }

  int? _memKb(String key) {
    try {
      final text = File('/proc/self/status').readAsStringSync();
      final m = RegExp('$key:\\s+(\\d+)').firstMatch(text);
      return m == null ? null : int.parse(m.group(1)!);
    } catch (_) {
      return null;
    }
  }

  int? _pssKb() {
    try {
      final text = File('/proc/self/smaps_rollup').readAsStringSync();
      final m = RegExp(r'^Pss:\s+(\d+)', multiLine: true).firstMatch(text);
      return m == null ? null : int.parse(m.group(1)!);
    } catch (_) {
      return null;
    }
  }

  Widget _item(Floor f) {
    final Widget child;
    if (widget.route == 'html') {
      child = HtmlWidget(f.html ?? f.mes, textStyle: _style);
    } else if (widget.route == 'mixed' &&
        (f.mes.contains('<div') || f.extraType == 'html')) {
      child = HtmlWidget(f.mes, textStyle: _style);
    } else {
      child = GptMarkdown(f.mes, style: _style);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final floors = _floors;
    if (floors == null) {
      return const Scaffold(body: Center(child: Text('loading fixture...')));
    }
    return Scaffold(
      body: ListView.builder(
        controller: _controller,
        itemCount: floors.length,
        itemBuilder: (_, i) => _item(floors[i]),
      ),
    );
  }
}
