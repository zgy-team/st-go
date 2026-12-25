import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/app/app.dart';
import 'package:st_go/app/router.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/state/providers.dart';

final Uint8List _bytes = Uint8List.fromList([1, 2, 3, 4, 5]);

void main() {
  test('内存压力清理配图缓存，之后仍可按需重新加载', () async {
    var fetches = 0;
    final cache = ChatImageCache(
      fetch: (_) async {
        fetches++;
        return _bytes;
      },
    );
    addTearDown(cache.dispose);
    final container = ProviderContainer(
      overrides: [chatImageCacheProvider.overrideWithValue(cache)],
    );
    addTearDown(container.dispose);

    const path = '/user/images/2026/cat.png';
    await cache.load(path);
    expect(cache.length, 1);
    expect(cache.currentBytes, _bytes.length);
    expect(container.read(memoryPressureProvider), 0);

    container.read(memoryPressureProvider.notifier).onMemoryPressure();
    expect(container.read(memoryPressureProvider), 1);
    expect(cache.length, 0);
    expect(cache.currentBytes, 0);
    expect(cache.peek(path), isNull);

    // 压力释放后仍能从原会话重新取图，不破坏缓存实例。
    final reloaded = await cache.load(path);
    expect(reloaded, _bytes);
    expect(fetches, 2);
    expect(cache.length, 1);
  });

  testWidgets('系统内存压力回调经 StGoApp 清空配图缓存并通知阅读器', (tester) async {
    final cache = ChatImageCache(fetch: (_) async => _bytes);
    addTearDown(cache.dispose);
    await cache.load('/user/images/2026/cat.png');
    expect(cache.length, 1);

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('home')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatImageCacheProvider.overrideWithValue(cache),
          routerProvider.overrideWithValue(router),
        ],
        child: const StGoApp(),
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(StGoApp)),
    );
    expect(container.read(memoryPressureProvider), 0);

    final message = const JSONMessageCodec().encodeMessage(<String, dynamic>{
      'type': 'memoryPressure',
    })!;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.system.name,
      message,
      (_) {},
    );
    await tester.pump();

    expect(container.read(memoryPressureProvider), 1);
    expect(cache.length, 0);
    expect(cache.currentBytes, 0);
  });
}
