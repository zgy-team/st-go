import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_protocol/st_protocol.dart';

Uint8List _bytes(int length, [int value = 1]) =>
    Uint8List.fromList(List.filled(length, value));

void main() {
  group('ChatImageCache', () {
    test('按字节上限淘汰最久未使用条目，命中会刷新 LRU', () async {
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (path) async {
          fetches++;
          return _bytes(
            path == 'a'
                ? 3
                : path == 'b'
                ? 4
                : 3,
          );
        },
        maxBytes: 7,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      await cache.load('b');
      expect(fetches, 2);
      expect(cache.currentBytes, 7);

      // 命中 a 后顺序变为 b、a；再放 c 时应淘汰 b。
      expect(cache.peek('a'), isNotNull);
      await cache.load('c');
      expect(cache.currentBytes, 6);
      expect(cache.peek('b'), isNull);
      expect(cache.peek('a'), isNotNull);
      expect(cache.peek('c'), isNotNull);

      await cache.load('a');
      expect(fetches, 3, reason: 'a 仍在缓存，不重复下载');
      await cache.load('b');
      expect(fetches, 4, reason: 'b 已被淘汰，需要重新下载');
    });

    test('按条目上限淘汰最久未使用条目', () async {
      final cache = ChatImageCache(
        fetch: (_) async => _bytes(2),
        maxBytes: 100,
        maxEntries: 2,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      await cache.load('b');
      cache.peek('a');
      await cache.load('c');
      expect(cache.length, 2);
      expect(cache.peek('b'), isNull);
      expect(cache.peek('a'), isNotNull);
      expect(cache.peek('c'), isNotNull);
    });

    test('单张超限图片不缓存，也不挤掉已有缓存', () async {
      final cache = ChatImageCache(
        fetch: (path) async => _bytes(path == 'big' ? 9 : 3),
        maxBytes: 8,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      expect(cache.peek('a'), isNotNull);
      final big = await cache.load('big');
      expect(big, hasLength(9), reason: '调用方仍可拿到本次结果');
      expect(cache.peek('big'), isNull);
      expect(cache.peek('a'), isNotNull);
    });

    test('同路径并发加载合并为一次下载', () async {
      final completer = Completer<Uint8List?>();
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) {
          fetches++;
          return completer.future;
        },
      );
      addTearDown(cache.dispose);

      final first = cache.load('a');
      final second = cache.load('a');
      expect(identical(first, second), isTrue);
      expect(fetches, 1);

      final payload = _bytes(4);
      completer.complete(payload);
      expect(await first, same(payload));
      expect(await second, same(payload));
      await cache.load('a');
      expect(fetches, 1, reason: '完成后命中缓存');
    });

    test('refresh 跳过旧缓存与旧在途请求，迟到旧结果不写入缓存', () async {
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        fetch: (_) {
          final c = Completer<Uint8List?>();
          completers.add(c);
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      final oldFuture = cache.load('a');
      final newFuture = cache.load('a', refresh: true);
      expect(completers, hasLength(2));

      final oldBytes = _bytes(2, 1);
      final newBytes = _bytes(3, 2);
      completers[0].complete(oldBytes);
      expect(await oldFuture, same(oldBytes));
      expect(cache.peek('a'), isNull, reason: '被 refresh 作废的旧结果不能落缓存');

      completers[1].complete(newBytes);
      expect(await newFuture, same(newBytes));
      expect(cache.peek('a'), same(newBytes));
    });

    test('refresh 立即取消旧请求，原调用方复用替代请求结果', () async {
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          request.whenCancelled.then((_) {
            if (!c.isCompleted) {
              c.completeError(const StException(StChannel.network, 'CANCELED'));
            }
          });
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      final oldFuture = cache.load('a');
      final newFuture = cache.load('a', refresh: true);
      expect(requests, hasLength(2));
      expect(requests[0].isCancelled, isTrue, reason: 'refresh 必须中断旧 HTTP');
      expect(requests[1].isCancelled, isFalse);

      final fresh = _bytes(4, 9);
      completers[1].complete(fresh);
      expect(await newFuture, same(fresh));
      expect(
        await oldFuture,
        same(fresh),
        reason: '旧调用方应跟随替代请求，不能把取消误当成 404 缺失',
      );
      expect(cache.peek('a'), same(fresh));
      expect(cache.currentBytes, 4);
    });

    test('refresh 后替代请求失败时旧调用方收到同一错误且不写缓存', () async {
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          request.whenCancelled.then((_) {
            if (!c.isCompleted) {
              c.completeError(const StException(StChannel.network, 'CANCELED'));
            }
          });
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      final oldFuture = cache.load('a');
      final newFuture = cache.load('a', refresh: true);
      expect(requests[0].isCancelled, isTrue);
      expect(requests, hasLength(2));

      const failure = StException(StChannel.network, 'TIMEOUT');
      completers[1].completeError(failure);
      await expectLater(newFuture, throwsA(same(failure)));
      await expectLater(oldFuture, throwsA(same(failure)));
      expect(cache.peek('a'), isNull);
      expect(cache.currentBytes, 0);
    });

    test('连续 refresh 时旧调用方跟随最新请求', () async {
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          request.whenCancelled.then((_) {
            if (!c.isCompleted) {
              c.completeError(const StException(StChannel.network, 'CANCELED'));
            }
          });
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      final first = cache.load('a');
      final second = cache.load('a', refresh: true);
      final third = cache.load('a', refresh: true);
      expect(requests, hasLength(3));
      expect(requests[0].isCancelled, isTrue);
      expect(requests[1].isCancelled, isTrue);
      expect(requests[2].isCancelled, isFalse);

      final fresh = _bytes(5, 7);
      completers[2].complete(fresh);
      expect(await third, same(fresh));
      expect(await second, same(fresh));
      expect(await first, same(fresh));
      expect(cache.peek('a'), same(fresh));
      expect(cache.currentBytes, 5);
    });

    test('refresh 后离屏取消替代请求，所有旧调用方返回 null 且不写缓存', () async {
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          request.whenCancelled.then((_) {
            if (!c.isCompleted) {
              c.completeError(const StException(StChannel.network, 'CANCELED'));
            }
          });
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      cache.retain('a');
      final oldFuture = cache.load('a');
      final newFuture = cache.load('a', refresh: true);
      expect(requests[0].isCancelled, isTrue);
      expect(requests, hasLength(2));

      cache.release('a');
      expect(requests[1].isCancelled, isTrue, reason: '最后引用离开应取消当前请求');
      expect(await oldFuture, isNull);
      expect(await newFuture, isNull);
      expect(cache.peek('a'), isNull);
      expect(cache.currentBytes, 0);
    });

    test('refresh 已缓存条目不会重复计账或挤掉仍在预算内的其它图片', () async {
      var version = 0;
      final cache = ChatImageCache(
        fetch: (_) async => _bytes(4, ++version),
        maxBytes: 10,
      );
      addTearDown(cache.dispose);

      final first = await cache.load('a');
      expect(cache.currentBytes, 4);
      final refreshed = await cache.load('a', refresh: true);
      expect(refreshed, isNot(same(first)));
      expect(refreshed, hasLength(4));
      expect(cache.length, 1);
      expect(cache.currentBytes, 4, reason: '替换缓存条目时旧字节数必须扣除');

      await cache.load('b');
      expect(
        cache.peek('a'),
        isNotNull,
        reason: '两张图合计 8 字节仍在 10 字节预算内，不应误淘汰 a',
      );
      expect(cache.peek('b'), isNotNull);
      expect(cache.currentBytes, 8);
    });

    test('refresh 结果超限时不残留被替换旧条目的字节', () async {
      var calls = 0;
      final cache = ChatImageCache(
        fetch: (_) async => _bytes(++calls == 1 ? 4 : 9),
        maxBytes: 6,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      expect(cache.currentBytes, 4);
      final oversized = await cache.load('a', refresh: true);
      expect(oversized, hasLength(9), reason: '调用方仍可拿到本次结果');
      expect(cache.peek('a'), isNull);
      expect(cache.length, 0);
      expect(cache.currentBytes, 0, reason: '旧条目已被替换移除，不能继续占预算');
    });

    test('refresh 结果为空或失败时释放旧条目与字节', () async {
      var calls = 0;
      final cache = ChatImageCache(
        fetch: (_) async {
          calls++;
          if (calls.isOdd) return _bytes(4);
          if (calls == 2) return null;
          throw const StException(StChannel.network, 'TIMEOUT');
        },
        maxBytes: 8,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      expect(cache.currentBytes, 4);
      expect(await cache.load('a', refresh: true), isNull);
      expect(cache.peek('a'), isNull);
      expect(cache.length, 0);
      expect(cache.currentBytes, 0, reason: '空结果也不能残留旧字节账本');

      await cache.load('a');
      expect(cache.currentBytes, 4);
      await expectLater(
        cache.load('a', refresh: true),
        throwsA(isA<StException>()),
      );
      expect(cache.peek('a'), isNull);
      expect(cache.length, 0);
      expect(cache.currentBytes, 0, reason: '刷新失败也不能残留旧字节账本');
    });

    test('404/空结果不缓存，下次仍会尝试（等待迟到图）', () async {
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) async {
          fetches++;
          return null;
        },
      );
      addTearDown(cache.dispose);

      expect(await cache.load('a'), isNull);
      expect(await cache.load('a'), isNull);
      expect(fetches, 2);
      expect(cache.peek('a'), isNull);
      expect(cache.length, 0);
    });

    test('加载失败会清理在途请求，可重新加载成功', () async {
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) async {
          fetches++;
          if (fetches == 1) {
            throw const StException(StChannel.network, 'TIMEOUT');
          }
          return _bytes(2);
        },
      );
      addTearDown(cache.dispose);

      await expectLater(
        cache.load('a'),
        throwsA(
          isA<StException>().having(
            (e) => e.userMessage,
            'userMessage',
            '连接超时，检查网络后再试',
          ),
        ),
      );
      expect(cache.peek('a'), isNull);
      final ok = await cache.load('a');
      expect(ok, hasLength(2));
      expect(cache.peek('a'), same(ok));
      expect(fetches, 2);
    });

    test('dispose 清空内存并拒绝迟到写入与后续加载', () async {
      final completer = Completer<Uint8List?>();
      var fetches = 0;
      final cache = ChatImageCache(
        fetch: (_) {
          fetches++;
          return completer.future;
        },
      );

      final pending = cache.load('a');
      cache.dispose();
      final late = _bytes(5);
      completer.complete(late);
      expect(await pending, same(late), reason: '已发起调用仍能拿到本次结果');
      expect(cache.peek('a'), isNull);
      expect(cache.length, 0);
      expect(cache.currentBytes, 0);
      expect(await cache.load('a'), isNull);
      expect(fetches, 1, reason: 'dispose 后不再发起下载');
    });

    test('clear 让旧在途结果失效，但缓存实例可继续使用', () async {
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        fetch: (_) {
          final c = Completer<Uint8List?>();
          completers.add(c);
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      final oldFuture = cache.load('a');
      cache.clear();
      final newFuture = cache.load('a');
      expect(completers, hasLength(2));

      final oldBytes = _bytes(2);
      final newBytes = _bytes(3);
      completers[0].complete(oldBytes);
      await oldFuture;
      expect(cache.peek('a'), isNull);
      completers[1].complete(newBytes);
      await newFuture;
      expect(cache.peek('a'), same(newBytes));
    });

    test('可见引用归零才取消在途请求，重新进入可视区会重新下载', () async {
      final requests = <ChatImageRequest>[];
      final completers = <Completer<Uint8List?>>[];
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          final c = Completer<Uint8List?>();
          completers.add(c);
          return c.future;
        },
      );
      addTearDown(cache.dispose);

      cache.retain('a');
      cache.retain('a');
      final shared = cache.load('a');
      expect(identical(cache.load('a'), shared), isTrue);
      cache.release('a');
      expect(requests, hasLength(1));
      expect(requests.single.isCancelled, isFalse, reason: '仍有可见引用');

      cache.release('a');
      expect(requests.single.isCancelled, isTrue, reason: '最后引用离开即取消');
      completers[0].completeError(
        const StException(StChannel.network, 'CANCELED'),
      );
      expect(await shared, isNull);
      expect(cache.peek('a'), isNull, reason: '取消的半成品不落缓存');

      cache.retain('a');
      final retried = cache.load('a');
      expect(requests, hasLength(2), reason: '重新可见应发起新请求');
      final bytes = _bytes(3);
      completers[1].complete(bytes);
      expect(await retried, same(bytes));
      expect(cache.peek('a'), same(bytes));
    });

    test('dispose 取消所有在途可取消请求并拒绝迟到缓存', () async {
      final requests = <ChatImageRequest>[];
      final completer = Completer<Uint8List?>();
      final cache = ChatImageCache(
        cancellableFetch: (path, request) {
          requests.add(request);
          return completer.future;
        },
      );
      cache.retain('a');
      final pending = cache.load('a');
      cache.dispose();
      expect(requests.single.isCancelled, isTrue);
      completer.completeError(const StException(StChannel.network, 'CANCELED'));
      expect(await pending, isNull);
      expect(cache.peek('a'), isNull);
    });
  });

  group('配图文件名与落盘', () {
    test('文件名取受限路径基名并替换跨平台非法字符', () {
      expect(chatImageFileName('/user/images/2026/cat.png'), 'cat.png');
      expect(chatImageFileName('user/files/a b:c?.webp'), 'a b_c_.webp');
      expect(chatImageFileName('/user/images/../secret.png'), 'secret.png');
      expect(chatImageFileName('/user/images/'), 'chat_image.png');
      expect(chatImageFileName(''), 'chat_image.png');
      expect(chatImageFileName('..'), 'chat_image.png');
      expect(chatImageFileName(r'/user/images/a\b\c.png'), 'a_b_c.png');
    });

    test('saveChatImageBytes 写入应用文档目录下的 chat_images', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final payload = _bytes(6, 7);

      final saved = await saveChatImageBytes(
        payload,
        '/user/images/2026/图片 01.png',
        directory: temp,
      );
      final file = File(saved);
      expect(file.existsSync(), isTrue);
      expect(file.readAsBytesSync(), payload);
      final sep = Platform.pathSeparator;
      expect(saved, contains('${sep}chat_images$sep'));
      expect(saved, endsWith('图片 01.png'));
    });

    test('同名不同配图保存到不同文件，不覆盖已保存图片', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final firstPayload = _bytes(6, 3);
      final secondPayload = _bytes(7, 9);

      final first = await saveChatImageBytes(
        firstPayload,
        '/user/images/alice/cat.png',
        directory: temp,
      );
      final second = await saveChatImageBytes(
        secondPayload,
        '/user/images/bob/cat.png',
        directory: temp,
      );

      expect(second, isNot(first), reason: '不同来源的同名配图必须各自落盘');
      expect(File(first).existsSync(), isTrue);
      expect(File(first).readAsBytesSync(), firstPayload);
      expect(File(second).readAsBytesSync(), secondPayload);
      final saved = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(saved, hasLength(2));
    });

    test('同一配图重复保存复用已有文件，不重复落盘', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final payload = _bytes(6, 3);

      final first = await saveChatImageBytes(
        payload,
        '/user/images/alice/cat.png',
        directory: temp,
      );
      final again = await saveChatImageBytes(
        payload,
        '/user/images/alice/cat.png',
        directory: temp,
      );

      expect(again, first);
      final saved = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(saved, hasLength(1));
      expect(saved.single.readAsBytesSync(), payload);
    });

    test('覆盖同名图片途中会话失效，取消保存且保留原图片', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final original = _bytes(6, 3);
      final replacement = _bytes(7, 9);
      final first = await saveChatImageBytes(
        original,
        '/user/images/alice/cat.png',
        directory: temp,
      );
      var checks = 0;

      await expectLater(
        saveChatImageBytes(
          replacement,
          '/user/images/bob/cat.png',
          directory: temp,
          isAllowed: () => ++checks <= 3,
        ),
        throwsA(isA<ChatImageSaveCancelled>()),
      );

      final file = File(first);
      expect(file.existsSync(), isTrue, reason: '在途取消不得删除之前保存的图片');
      expect(file.readAsBytesSync(), original);
      final saved = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(saved, hasLength(1));
      expect(saved.single.path, first);
    });

    test('配图改名落盘后会话才失效，撤销新文件且不提示成功', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final original = _bytes(6, 3);
      final replacement = _bytes(7, 9);
      final first = await saveChatImageBytes(
        original,
        '/user/images/alice/cat.png',
        directory: temp,
      );
      var checks = 0;

      await expectLater(
        saveChatImageBytes(
          replacement,
          '/user/images/bob/cat.png',
          directory: temp,
          // 入参、读取目录、创建目录、写临时文件后仍有权限；改名落盘后
          // 账号才被注销，原本的已保存图片不能被覆盖或删除。
          isAllowed: () => ++checks <= 4,
        ),
        throwsA(isA<ChatImageSaveCancelled>()),
      );

      final file = File(first);
      expect(file.existsSync(), isTrue, reason: '之前保存的图片必须保留');
      expect(file.readAsBytesSync(), original);
      final saved = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(saved, hasLength(1), reason: '改名落盘后才发现会话失效，刚写入的新文件也必须撤销');
      expect(saved.single.path, first);
    });

    test('并发保存同名不同配图各自编号落盘，不互相覆盖', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final firstPayload = _bytes(8, 17);
      final secondPayload = _bytes(9, 29);

      final saved = await Future.wait([
        saveChatImageBytes(
          firstPayload,
          '/user/images/alice/cat.png',
          directory: temp,
        ),
        saveChatImageBytes(
          secondPayload,
          '/user/images/bob/cat.png',
          directory: temp,
        ),
      ]);

      expect(saved.toSet(), hasLength(2), reason: '并发保存必须各自获得不冲突的编号文件名');
      expect(File(saved[0]).existsSync(), isTrue, reason: '先保存的图片不能被后一个覆盖删除');
      expect(File(saved[1]).existsSync(), isTrue);
      expect(File(saved[0]).readAsBytesSync(), firstPayload);
      expect(File(saved[1]).readAsBytesSync(), secondPayload);
      final files = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(files, hasLength(2), reason: '两个并发保存都必须保留');
    });

    test('复用已有相同配图返回前复核会话，失效时取消保存', () async {
      final temp = Directory.systemTemp.createTempSync('stgo-chat-image-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final payload = _bytes(6, 3);
      final first = await saveChatImageBytes(
        payload,
        '/user/images/alice/cat.png',
        directory: temp,
      );
      var checks = 0;

      await expectLater(
        saveChatImageBytes(
          payload,
          '/user/images/bob/cat.png',
          directory: temp,
          // 入参、读取目录、创建目录后仍有权限；查找到相同内容时账号才失效。
          isAllowed: () => ++checks <= 3,
        ),
        throwsA(isA<ChatImageSaveCancelled>()),
      );

      final file = File(first);
      expect(file.existsSync(), isTrue, reason: '复用路径也不得删除已有图片');
      expect(file.readAsBytesSync(), payload);
      final files = Directory(
        '${temp.path}${Platform.pathSeparator}chat_images',
      ).listSync().whereType<File>().toList();
      expect(files, hasLength(1));
    });
  });
}
