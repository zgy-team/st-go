import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/render_worker.dart';
import 'package:st_render_assets/st_render_assets.dart';

DisplayRequest _request(String raw) =>
    DisplayRequest(rawText: raw, name: 'Alice', characterName: 'Alice');

DisplayRegexConfig _slowRegex() => DisplayRegexConfig(
  scripts: const [
    DisplayRegexScript(
      id: 'fixture',
      name: 'fixture',
      findRegex: r'/a*a*a*a*b/',
      replaceString: 'fixture',
      markdownOnly: true,
    ),
  ],
);

void main() {
  test('测试环境默认同步适配器；显式 isolate 执行器为异步', () async {
    expect(defaultDisplayRenderer().isSynchronous, isTrue);
    final isolate = IsolateDisplayRenderer();
    expect(isolate.isSynchronous, isFalse);
    await isolate.dispose();
  });

  test('isolate 渲染成功且同 key 并发请求去重', () async {
    final renderer = IsolateDisplayRenderer(
      jobTimeout: const Duration(seconds: 3),
    );
    try {
      final request = _request('<content>**ISOLATE_UNIT_OK**</content>');
      final results = await Future.wait([
        renderer.render(requestKey: 'unit-ok', request: request),
        renderer.render(requestKey: 'unit-ok', request: request),
      ]);
      expect(results, hasLength(2));
      expect(results[0], same(results[1]));
      expect(results[0].text, contains('ISOLATE_UNIT_OK'));
      expect(renderer.debugStartedJobs, 1);
    } finally {
      await renderer.dispose();
    }
  });

  test('慢正则超时销毁 worker，后续请求重建后仍可渲染', () async {
    final renderer = IsolateDisplayRenderer(
      jobTimeout: const Duration(milliseconds: 120),
    );
    try {
      final slow = DisplayRequest(
        rawText: '<content>${'a' * 160}!</content>',
        name: 'fixture',
        characterName: 'fixture',
        regex: _slowRegex(),
      );
      await expectLater(
        renderer.render(requestKey: 'slow', request: slow),
        throwsA(isA<RenderJobTimeout>()),
      );
      expect(renderer.debugRestarts, 1);
      final result = await renderer.render(
        requestKey: 'after-timeout',
        request: _request('<content>**AFTER_TIMEOUT_OK**</content>'),
      );
      expect(result.text, contains('AFTER_TIMEOUT_OK'));
      expect(renderer.debugHasWorker, isTrue);
    } finally {
      await renderer.dispose();
    }
  });

  test('渲染队列有界并拒绝超载任务', () async {
    final renderer = IsolateDisplayRenderer(
      jobTimeout: const Duration(seconds: 3),
      queueCapacity: 1,
    );
    try {
      final warm = await renderer.render(
        requestKey: 'warm',
        request: _request('<content>**WARM_OK**</content>'),
      );
      expect(warm.text, contains('WARM_OK'));
      final slow = DisplayRequest(
        rawText: '<content>${'a' * 160}!</content>',
        name: 'fixture',
        characterName: 'fixture',
        regex: _slowRegex(),
      );
      final first = renderer.render(requestKey: 'slow', request: slow);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final queued = renderer.render(
        requestKey: 'queued',
        request: _request('queued'),
      );
      await expectLater(
        renderer.render(requestKey: 'overflow', request: _request('overflow')),
        throwsA(isA<RenderQueueFull>()),
      );
      renderer.cancelAll();
      await expectLater(first, throwsA(isA<RenderCancelled>()));
      await expectLater(queued, throwsA(isA<RenderCancelled>()));
    } finally {
      await renderer.dispose();
    }
  });

  test('cancelAll 取消当前代次并丢弃迟到结果', () async {
    final renderer = IsolateDisplayRenderer(
      jobTimeout: const Duration(seconds: 3),
    );
    try {
      final slow = DisplayRequest(
        rawText: '<content>${'a' * 160}!</content>',
        name: 'fixture',
        characterName: 'fixture',
        regex: _slowRegex(),
      );
      final pending = renderer.render(requestKey: 'cancel-me', request: slow);
      // 让任务进入 worker 或排队，再取消整代。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      renderer.cancelAll();
      await expectLater(pending, throwsA(isA<RenderCancelled>()));
      final result = await renderer.render(
        requestKey: 'next-generation',
        request: _request('<content>**NEXT_GEN_OK**</content>'),
      );
      expect(result.text, contains('NEXT_GEN_OK'));
    } finally {
      await renderer.dispose();
    }
  });
}
