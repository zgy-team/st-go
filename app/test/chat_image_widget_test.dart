import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/device_profile.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _ScopedClient extends SillyTavernClient {
  _ScopedClient(this.label) : super(baseUrl: 'https://st.test');

  final String label;
  final List<String> requested = [];

  @override
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async {
    requested.add(path);
    return Uint8List.fromList([..._pngBytes, ...label.codeUnits]);
  }
}

class _TestSessionNotifier extends SessionNotifier {
  _TestSessionNotifier(this._initial);

  final SessionState _initial;

  @override
  SessionState build() => _initial;

  void switchTo(SessionState next) {
    state = next;
  }
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(child: SizedBox(width: 390, child: child)),
  ),
);

void main() {
  group('ChatImageTile', () {
    testWidgets('加载成功渲染位图，点击全屏查看并可关闭', (tester) async {
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) async {
          fetches++;
          return _pngBytes;
        },
      );
      addTearDown(cache.dispose);

      await tester.pumpWidget(
        _host(
          ChatImageTile(
            cache: cache,
            path: '/user/images/2026/cat.png',
            debugId: 'cat',
          ),
        ),
      );
      expect(find.text('配图加载中…'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat-image-bytes-cat')),
        findsOneWidget,
      );
      expect(find.text('配图加载中…'), findsNothing);
      expect(fetches, 1);

      await tester.tap(find.byKey(const ValueKey('chat-image-cat')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭'), findsOneWidget);
      expect(find.byTooltip('保存图片'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      final viewerImage = tester.widget<Image>(
        find.descendant(
          of: find.byType(InteractiveViewer),
          matching: find.byType(Image),
        ),
      );
      expect(
        viewerImage.image,
        isA<ResizeImage>(),
        reason: '全屏查看也必须按屏幕宽度降采样，避免大图解码撑爆内存',
      );
      expect((viewerImage.image as ResizeImage).width, lessThanOrEqualTo(2048));

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭'), findsNothing);
      expect(
        find.byKey(const ValueKey('chat-image-bytes-cat')),
        findsOneWidget,
      );
    });

    testWidgets('404/空结果展示缺失提示，不提供无意义重试', (tester) async {
      final cache = ChatImageCache(fetch: (_) async => null);
      addTearDown(cache.dispose);

      await tester.pumpWidget(
        _host(ChatImageTile(cache: cache, path: '/user/images/gone.png')),
      );
      await tester.pumpAndSettle();
      expect(find.text('配图不存在（可能已被删除）'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-image-retry')), findsNothing);
      expect(find.byKey(const ValueKey('chat-image-bytes-gone')), findsNothing);
    });

    testWidgets('加载失败显示错误与重试，重试成功展示位图', (tester) async {
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) async {
          fetches++;
          if (fetches == 1) {
            throw const StException(StChannel.network, 'TIMEOUT');
          }
          return _pngBytes;
        },
      );
      addTearDown(cache.dispose);

      await tester.pumpWidget(
        _host(
          ChatImageTile(cache: cache, path: '/user/images/a.png', debugId: 'a'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('连接超时，检查网络后再试'), findsOneWidget);
      final retry = find.byKey(const ValueKey('chat-image-retry'));
      expect(retry, findsOneWidget);
      expect(fetches, 1);

      await tester.tap(retry);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-image-bytes-a')), findsOneWidget);
      expect(find.text('连接超时，检查网络后再试'), findsNothing);
      expect(fetches, 2);
    });

    testWidgets('重试时若同路径图片已被其它楼层缓存，替换后不虚增缓存占用', (tester) async {
      var fetches = 0;
      const path = '/user/images/retry.png';
      final cache = ChatImageCache(
        fetch: (_) async {
          fetches++;
          if (fetches == 1) {
            throw const StException(StChannel.network, 'TIMEOUT');
          }
          return _pngBytes;
        },
      );
      addTearDown(cache.dispose);

      await tester.pumpWidget(
        _host(ChatImageTile(cache: cache, path: path, debugId: 'retry')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-image-retry')), findsOneWidget);
      expect(cache.currentBytes, 0);

      // 另一楼先加载同一路径并成功写入缓存；错误楼层的重试会走 refresh。
      expect(await cache.load(path), same(_pngBytes));
      expect(cache.currentBytes, _pngBytes.length);

      await tester.tap(find.byKey(const ValueKey('chat-image-retry')));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat-image-bytes-retry')),
        findsOneWidget,
      );
      expect(fetches, 3);
      expect(cache.length, 1);
      expect(
        cache.currentBytes,
        _pngBytes.length,
        reason: 'refresh 替换同路径缓存后只能计一次字节',
      );
    });

    testWidgets('同路径旧请求挂起时重试会取消旧请求，两个可见楼层都显示新图', (tester) async {
      const path = '/user/images/shared.png';
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (p, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          if (requests.length == 1) {
            c.completeError(const StException(StChannel.network, 'TIMEOUT'));
          } else {
            request.whenCancelled.then((_) {
              if (!c.isCompleted) {
                c.completeError(
                  const StException(StChannel.network, 'CANCELED'),
                );
              }
            });
          }
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      Widget tiles({required bool second}) => _host(
        Column(
          key: const ValueKey('shared-tiles'),
          children: [
            ChatImageTile(
              key: const ValueKey('retry-floor'),
              cache: cache,
              path: path,
              debugId: 'retry-floor',
            ),
            if (second)
              ChatImageTile(
                key: const ValueKey('peer-floor'),
                cache: cache,
                path: path,
                debugId: 'peer-floor',
              ),
          ],
        ),
      );

      await tester.pumpWidget(tiles(second: false));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-image-retry')), findsOneWidget);
      expect(requests, hasLength(1));

      await tester.pumpWidget(tiles(second: true));
      await tester.pump();
      expect(requests, hasLength(2));
      expect(requests[1].isCancelled, isFalse);
      expect(
        find.byKey(const ValueKey('chat-image-bytes-peer-floor')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('chat-image-retry')));
      await tester.pump();
      expect(requests, hasLength(3), reason: '重试应开启新请求');
      expect(requests[1].isCancelled, isTrue, reason: '旧的在途请求必须被取消');
      expect(requests[2].isCancelled, isFalse);

      completers[2].complete(_pngBytes);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat-image-bytes-retry-floor')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-image-bytes-peer-floor')),
        findsOneWidget,
      );
      expect(cache.peek(path), same(_pngBytes));
      expect(cache.currentBytes, _pngBytes.length);
    });

    testWidgets('路径或缓存切换时重新加载，不沿用旧图', (tester) async {
      final cacheA = ChatImageCache(fetch: (p) async => _pngBytes);
      final cacheB = ChatImageCache(fetch: (p) async => _pngBytes);
      addTearDown(cacheA.dispose);
      addTearDown(cacheB.dispose);

      await tester.pumpWidget(
        _host(
          ChatImageTile(
            cache: cacheA,
            path: '/user/images/a.png',
            debugId: 'a',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(cacheA.length, 1);
      expect(cacheB.length, 0);

      await tester.pumpWidget(
        _host(
          ChatImageTile(
            cache: cacheB,
            path: '/user/images/a.png',
            debugId: 'b',
          ),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(cacheB.length, 1, reason: '新缓存必须重新取图，不能展示旧缓存内容');
      expect(find.byKey(const ValueKey('chat-image-bytes-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-image-bytes-a')), findsNothing);
    });

    testWidgets('配图滚出被销毁时取消在途下载，不把离屏结果写入缓存', (tester) async {
      final requests = <ChatImageRequest>[];
      final completer = Completer<Uint8List?>();
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          return completer.future;
        },
      );
      addTearDown(cache.dispose);

      await tester.pumpWidget(
        _host(
          ChatImageTile(
            cache: cache,
            path: '/user/images/offscreen.png',
            debugId: 'offscreen',
          ),
        ),
      );
      expect(find.text('配图加载中…'), findsOneWidget);
      expect(requests, hasLength(1));
      expect(requests.single.isCancelled, isFalse, reason: '可见时不应取消');

      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests.single.isCancelled, isTrue, reason: 'Widget 销毁即取消离屏请求');
      completer.completeError(const StException(StChannel.network, 'CANCELED'));
      await tester.pump();
      expect(cache.peek('/user/images/offscreen.png'), isNull);
      expect(cache.length, 0);
    });
  });

  test('chatImageCacheProvider 按服务器+账号重建并销毁旧缓存', () async {
    final alice = _ScopedClient('alice');
    final bob = _ScopedClient('bob');
    addTearDown(alice.close);
    addTearDown(bob.close);
    final notifier = _TestSessionNotifier(
      SessionState(client: alice, baseUrl: 'https://st.test', handle: 'alice'),
    );
    final container = ProviderContainer(
      overrides: [sessionProvider.overrideWith(() => notifier)],
    );
    addTearDown(container.dispose);

    const path = '/user/images/2026/shared.png';
    final cacheA = container.read(chatImageCacheProvider);
    expect(cacheA, isNotNull);
    expect(cacheA!.scope, 'https://st.test|alice');
    final bytesA = await cacheA.load(path);
    expect(bytesA, isNotNull);
    expect(alice.requested, [path]);

    // 同一服务器切换账号：句柄不同，必须得到新的空缓存，旧缓存被销毁。
    notifier.switchTo(
      SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
    );
    final cacheB = container.read(chatImageCacheProvider);
    expect(cacheB, isNotNull);
    expect(identical(cacheA, cacheB), isFalse);
    expect(cacheB!.scope, 'https://st.test|bob');
    expect(cacheA.peek(path), isNull, reason: '切账号后旧账号图片从内存清除');
    expect(cacheB.peek(path), isNull);
    final bytesB = await cacheB.load(path);
    expect(bytesB, isNotNull);
    expect(bytesB, isNot(equals(bytesA)));
    expect(bob.requested, [path], reason: '新账号用自己的会话重新下载');

    // 注销后不提供缓存，已加载图片也不可再读。
    notifier.switchTo(const SessionState());
    expect(container.read(chatImageCacheProvider), isNull);
    expect(cacheB.peek(path), isNull);
  });

  test('chatImageCacheProvider 使用设备档位预算（低档图像缓存减半且不超硬门）', () {
    final client = _ScopedClient('low');
    addTearDown(client.close);
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(
          () => _TestSessionNotifier(
            SessionState(
              client: client,
              baseUrl: 'https://st.test',
              handle: 'low',
            ),
          ),
        ),
        readerCacheBudgetProvider.overrideWithValue(ReaderCacheBudget.lowTier),
      ],
    );
    addTearDown(container.dispose);

    final cache = container.read(chatImageCacheProvider)!;
    expect(cache.maxBytes, 32 * 1024 * 1024);
    expect(cache.maxEntries, 128);
    expect(cache.maxBytes, lessThanOrEqualTo(64 * 1024 * 1024));
  });
}
