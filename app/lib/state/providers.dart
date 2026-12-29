import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

import '../core/app_db.dart';
import '../core/avatar_cache.dart';
import '../core/bookmarks.dart';
import '../core/device_profile.dart';
import '../core/network_status.dart';
import '../core/reader_style.dart';
import '../core/reading_progress.dart';
import '../core/remote_keepalive.dart';
import '../core/repository.dart';
import '../core/session_store.dart';
import '../core/sync_coordinator.dart';
import '../features/reader/chat_image.dart';

/// 在 main() 里用 overrideWithValue 注入。
final appDbProvider = Provider<AppDb>(
  (ref) => throw UnimplementedError('appDbProvider 需要在 main() 里 override'),
);
final sessionStoreProvider = Provider<SessionStore>(
  (ref) =>
      throw UnimplementedError('sessionStoreProvider 需要在 main() 里 override'),
);

/// 当前设备的阅读缓存预算：启动时由 [DeviceProfile] 探测一次，测试可覆盖。
final readerCacheBudgetProvider = Provider<ReaderCacheBudget>(
  (ref) => DeviceProfile.instance.budget,
);
final initialSessionProvider = Provider<StoredSession?>((ref) => null);

/// main() 在首个已登录会话存在时按服务器+账号预读主题后注入，避免启动闪烁。
/// 仅用于首个会话；切换账号/注销后由 [ThemeModeNotifier] 按新作用域加载或回默认。
final initialThemeModeProvider = Provider<ThemeMode>((ref) => ThemeMode.system);

/// 当前登录状态。
class SessionState {
  const SessionState({this.client, this.baseUrl, this.handle});

  final SillyTavernClient? client;
  final String? baseUrl;
  final String? handle;

  bool get loggedIn => client != null;
}

class SessionNotifier extends Notifier<SessionState> {
  /// 登录过程中的客户端（保留 cookie 罐，站点统一登录后接着用同一个）。
  SillyTavernClient? _pending;

  /// 每次登录/注销都会递增；晚到的异步结果据此放弃，不能覆盖/清理更新的会话。
  int _authEpoch = 0;

  /// 当前活动会话在安全存储中的标识；注销时据此只清理这一份旧凭据。
  String? _sessionId;

  @override
  SessionState build() {
    final saved = ref.watch(initialSessionProvider);
    if (saved == null) {
      _sessionId = null;
      return const SessionState();
    }
    try {
      final client = SillyTavernClient(baseUrl: saved.baseUrl)
        ..restoreSession(saved.client);
      _sessionId = saved.sessionId;
      return SessionState(
        client: client,
        baseUrl: saved.baseUrl,
        handle: saved.handle,
      );
    } on StException {
      // 旧会话地址不合规（如明文 http）时直接视为未登录，不激活凭据。
      _sessionId = null;
      return const SessionState();
    }
  }

  Future<void> login({
    required String baseUrl,
    required String handle,
    required String password,
  }) async {
    final normalized = SillyTavernClient.normalizeBaseUrl(baseUrl);
    final normalizedHandle = handle.trim();
    if (normalized.isEmpty) {
      throw const StException(StChannel.network, 'NO_ROUTE');
    }
    if (normalizedHandle.isEmpty || password.isEmpty) {
      throw const StException(StChannel.protocol, 'INVALID_CREDENTIALS');
    }
    final epoch = ++_authEpoch;
    final client = _clientFor(normalized);
    await client.login(handle: normalizedHandle, password: password);
    if (epoch != _authEpoch) {
      client.clearSession();
      if (identical(_pending, client)) _pending = null;
      client.close();
      return;
    }
    final StoredSession persisted;
    try {
      persisted = await ref
          .read(sessionStoreProvider)
          .save(
            StoredSession(
              baseUrl: normalized,
              handle: normalizedHandle,
              client: client.exportSession(),
            ),
          );
    } on Object {
      // 安全存储失败：绝不把未持久化的会话当成已登录，清掉内存凭据。
      client.clearSession();
      if (identical(_pending, client)) _pending = null;
      client.close();
      rethrow;
    }
    // 最近服务器只是便利信息；安全存储失败不影响本次已保存的登录会话。
    try {
      await ref.read(sessionStoreProvider).rememberServer(normalized);
    } on Object {
      // 忽略：最近使用列表写失败不阻断登录。
    }
    if (epoch != _authEpoch) {
      client.clearSession();
      if (identical(_pending, client)) _pending = null;
      client.close();
      final staleId = persisted.sessionId;
      if (staleId != null) {
        // 本次登录在等待安全写入/最近服务器期间已被更新的登录或注销取代：
        // 仅条件清理自己刚写下的旧会话，不能碰后来落盘的新账号。
        try {
          await ref.read(sessionStoreProvider).clear(retireSessionId: staleId);
        } on Object {
          // 更新后的操作已拥有清理/覆盖权；这里只做尽力回收。
        }
      }
      return;
    }
    _pending = null;
    _sessionId = persisted.sessionId;
    final previous = state.client;
    state = SessionState(
      client: client,
      baseUrl: normalized,
      handle: normalizedHandle,
    );
    if (previous != null && !identical(previous, client)) previous.close();
  }

  /// 站点统一登录页（home-auth）；只在 login 报 GATEWAY_REQUIRED 后用。
  Future<void> loginGateway({
    required String baseUrl,
    required String user,
    required String password,
    String? code,
    String? pending,
  }) async {
    final normalized = SillyTavernClient.normalizeBaseUrl(baseUrl);
    if (normalized.isEmpty) {
      throw const StException(StChannel.network, 'NO_ROUTE');
    }
    await _clientFor(normalized).gatewayLogin(
      user: user,
      password: password,
      code: code,
      pending: pending,
    );
  }

  SillyTavernClient _clientFor(String normalized) {
    final p = _pending;
    if (p != null) {
      if (p.baseUrl == normalized) return p;
      p.close();
    }
    final c = SillyTavernClient(baseUrl: normalized);
    _pending = c;
    return c;
  }

  Future<void> logout() async {
    ++_authEpoch;
    _pending?.close();
    _pending = null;
    final c = state.client;
    final retiredSessionId = c == null ? null : (_sessionId ?? 'legacy');
    _sessionId = null;
    // 先切到未登录态，让页面、仓库与缓存立即离开上一账号，再发注销请求。
    state = const SessionState();
    try {
      await c?.logout();
    } on Object {
      // 网络/接口错误不影响本地登出。
    }
    c?.close();
    // 即使等待期间新的登录尝试失败（epoch 已改变），也必须清理旧会话；
    // 若新会话已安全落盘，store 会按旧 sessionId 条件核对并保留新凭据。
    // 清除失败必须向上抛出：内存未登录不等于本机凭据已删除。
    await ref
        .read(sessionStoreProvider)
        .clear(retireSessionId: retiredSessionId);
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, SessionState>(
  SessionNotifier.new,
);

/// 仓库依赖当前登录会话；未登录时为 null。
final repositoryProvider = Provider<StRepository?>((ref) {
  final session = ref.watch(sessionProvider);
  final client = session.client;
  if (client == null) return null;
  return StRepository(
    client: client,
    db: ref.watch(appDbProvider),
    account: session.handle!,
  );
});

/// 当前服务器 + 已认证账号最近读过的聊天；未登录或未注入仓库时为空。
/// autoDispose 让从阅读页返回对话页时重新读取最新的本地续读记录。
final recentReadingProgressProvider =
    FutureProvider.autoDispose<List<ReadingProgress>>((ref) async {
      final repo = ref.watch(repositoryProvider);
      if (repo == null) return const [];
      return repo.listReadingProgress();
    });

/// 当前服务器 + 账号中同一角色（跨聊天）的本地楼层书签；未登录时为空。
final characterBookmarksProvider = FutureProvider.autoDispose
    .family<List<FloorBookmark>, String>((ref, avatar) async {
      final repo = ref.watch(repositoryProvider);
      if (repo == null) return const [];
      return repo.listBookmarks(avatar: avatar);
    });

/// 同步协调器：作用域与仓库一致（规范化服务器 + 已认证账号）。
///
/// 阅读器与电脑页共用同一份任务/快照轮询、前后台切换和前台服务保活；
/// 切账号、退出或仓库重建时旧协调器自动销毁，旧请求与定时器一并取消。
/// 平台网络传输监听源；测试可覆盖为可控的假实现。
final networkStatusSourceProvider = Provider<NetworkStatusSource>(
  (ref) => PlatformNetworkStatus(),
);

final syncCoordinatorProvider = Provider<SyncCoordinator?>((ref) {
  final repo = ref.watch(repositoryProvider);
  if (repo == null) return null;
  final keepAlive = ref.read(remoteKeepAliveProvider);
  final network = ref.watch(networkStatusSourceProvider);
  final coordinator = SyncCoordinator(
    repo: repo,
    network: network,
    keepAlive: SyncKeepAliveHooks(
      acquire: (text, {String avatar = '', String chat = ''}) =>
          keepAlive.acquire(text, avatar: avatar, chat: chat),
      touch: keepAlive.touch,
      release: keepAlive.release,
      label: (target) {
        List<CharacterCard> cards = const [];
        try {
          cards = ref.read(charactersProvider).value ?? const [];
        } on Object {
          cards = const [];
        }
        return remoteKeepAliveText(target.avatar, target.chat, cards);
      },
    ),
  );
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

/// 主题模式的本地键：内嵌规范化服务器地址，账号列仍隔离已认证账号。
/// 旧的无服务器键 `setting|theme_mode` 无法证明归属哪个服务器或账号，不自动认领。
String themeModeKvKey(String baseUrl) =>
    'setting|theme_mode|${jsonEncode([baseUrl])}';

ThemeMode themeModeFromKv(Object? value) {
  if (value is String) {
    for (final mode in ThemeMode.values) {
      if (mode.name == value) return mode;
    }
  }
  return ThemeMode.system;
}

/// 启动时按已保存会话的服务器+账号预读主题；未登录/未命中/损坏回跟随系统。
/// 旧的无身份全局键不读取，避免把不明归属的主题展示给当前账号。
Future<ThemeMode> loadInitialThemeMode(AppDb db, StoredSession? saved) async {
  if (saved == null) return ThemeMode.system;
  final value = (await db.loadKv(
    themeModeKvKey(saved.baseUrl),
    account: saved.handle,
  ))?.value;
  return themeModeFromKv(value);
}

/// 主题模式（system / light / dark），按服务器 + 已认证账号持久化到本地库。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  String? _scope;
  String? _account;
  String? _baseUrl;
  int _revision = 0;
  bool _firstBuild = true;

  @override
  ThemeMode build() {
    final session = ref.watch(sessionProvider);
    final scope = _readerScope(session);
    _scope = scope;
    _account = scope == null ? null : session.handle;
    _baseUrl = scope == null ? null : session.baseUrl;
    _revision++;
    // 启动预载只属于首个已登录会话；之后切换账号或重新登录不能沿用旧账号的值。
    final initial = _firstBuild
        ? ref.read(initialThemeModeProvider)
        : ThemeMode.system;
    _firstBuild = false;
    if (scope != null) {
      Future.microtask(() => _load(scope));
      return initial;
    }
    return ThemeMode.system;
  }

  Future<void> _load(String scope) async {
    if (_scope != scope) return;
    final account = _account;
    final baseUrl = _baseUrl;
    if (account == null || baseUrl == null) return;
    final revision = _revision;
    final Object? value;
    try {
      value =
          (await ref
                  .read(appDbProvider)
                  .loadKv(themeModeKvKey(baseUrl), account: account))
              ?.value;
    } on Object {
      return;
    }
    // 初始读取晚于用户刚选的主题或账号切换时丢弃旧值，不能把界面改回去。
    if (_scope != scope || revision != _revision) return;
    state = themeModeFromKv(value);
  }

  Future<void> setMode(ThemeMode mode) async {
    _revision++;
    state = mode;
    await _save();
  }

  Future<void> _save() async {
    final scope = _scope;
    final account = _account;
    final baseUrl = _baseUrl;
    if (scope == null || account == null || baseUrl == null) return;
    final db = ref.read(appDbProvider);
    final name = state.name;
    await db.saveKv(themeModeKvKey(baseUrl), name, account: account);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// 当前登录作用域：规范化服务器地址 + 账号；未登录为 null。
String? _readerScope(SessionState s) {
  if (!s.loggedIn || s.baseUrl == null || s.handle == null) return null;
  if (s.handle!.isEmpty) return null;
  return '${s.baseUrl}|${s.handle}';
}

/// 阅读样式的本地键：内嵌规范化服务器地址，账号列仍隔离已认证账号。
/// 旧的无服务器键 `setting|reader_style` 无法证明归属哪个服务器，不自动认领。
String readerStyleKvKey(String baseUrl) =>
    'setting|reader_style|${jsonEncode([baseUrl])}';

/// 阅读器正文字号 / 行高：按服务器 + 已认证账号隔离，改完立刻生效并落 kv。
class ReaderStyleNotifier extends Notifier<ReaderStyle> {
  String? _scope;
  String? _account;
  String? _baseUrl;
  int _revision = 0;

  @override
  ReaderStyle build() {
    final session = ref.watch(sessionProvider);
    final scope = _readerScope(session);
    _scope = scope;
    _account = scope == null ? null : session.handle;
    _baseUrl = scope == null ? null : session.baseUrl;
    if (scope != null) {
      Future.microtask(() => _load(scope));
    }
    // 切换账号或退出时先回到默认样式，绝不把上一账号的偏好展示给下一账号。
    return const ReaderStyle();
  }

  Future<void> _load(String scope) async {
    if (_scope != scope) return;
    final account = _account;
    final baseUrl = _baseUrl;
    if (account == null || baseUrl == null) return;
    final revision = _revision;
    final Object? value;
    try {
      value =
          (await ref
                  .read(appDbProvider)
                  .loadKv(readerStyleKvKey(baseUrl), account: account))
              ?.value;
    } on Object {
      return;
    }
    // 初始读取晚于用户刚调整的样式/恢复默认时丢弃旧值，不能把界面改回去。
    if (_scope != scope || revision != _revision) return;
    state = ReaderStyle.fromKv(value);
  }

  Future<void> setFontSize(double v) async {
    _revision++;
    state = state.copyWith(fontSize: v);
    await _save();
  }

  Future<void> setLineHeight(double v) async {
    _revision++;
    state = state.copyWith(lineHeight: v);
    await _save();
  }

  Future<void> setParagraphSpacing(double v) async {
    _revision++;
    state = state.copyWith(paragraphSpacing: v);
    await _save();
  }

  Future<void> reset() async {
    _revision++;
    state = const ReaderStyle();
    await _save();
  }

  Future<void> _save() async {
    final account = _account;
    final baseUrl = _baseUrl;
    if (_scope == null || account == null || baseUrl == null) return;
    await ref
        .read(appDbProvider)
        .saveKv(readerStyleKvKey(baseUrl), state.toJson(), account: account);
  }
}

final readerStyleProvider = NotifierProvider<ReaderStyleNotifier, ReaderStyle>(
  ReaderStyleNotifier.new,
);

/// 全局正文标签偏好的本地键：包含规范化服务器地址与账号列，避免同一账号名
/// 在两个服务器之间共用偏好。v4 之前不带服务器身份的旧键不自动认领。
String readerTagsKvKey(String baseUrl) =>
    'setting|reader_tags|${jsonEncode([baseUrl])}';

/// 角色级正文标签覆盖的本地键：服务器 + 账号列 + 角色（avatar）隔离。
String readerCharacterTagsKvKey(String baseUrl, String avatar) =>
    'setting|reader_character_tags|${jsonEncode([baseUrl, avatar])}';

/// 额外隐藏标签偏好的本地键：按规范化服务器地址与账号列隔离。
String readerHiddenTagsKvKey(String baseUrl) =>
    'setting|reader_hidden_tags|${jsonEncode([baseUrl])}';

/// 额外隐藏标签：与 [readerTagsProvider] 同样的服务器 + 账号作用域与晚到保护。
class ReaderHiddenTagsNotifier extends Notifier<List<String>> {
  String? _scope;
  String? _account;
  String? _baseUrl;
  int _revision = 0;

  @override
  List<String> build() {
    final session = ref.watch(sessionProvider);
    final scope = _readerScope(session);
    _scope = scope;
    _account = scope == null ? null : session.handle;
    _baseUrl = scope == null ? null : session.baseUrl;
    if (scope != null) {
      Future.microtask(() => _load(scope));
    }
    return const <String>[];
  }

  Future<void> _load(String scope) async {
    if (_scope != scope) return;
    final account = _account;
    final baseUrl = _baseUrl;
    if (account == null || baseUrl == null) return;
    final revision = _revision;
    Object? value;
    try {
      value =
          (await ref
                  .read(appDbProvider)
                  .loadKv(readerHiddenTagsKvKey(baseUrl), account: account))
              ?.value;
    } on Object {
      return;
    }
    if (_scope != scope || revision != _revision) return;
    if (value is List) {
      final parsed = parseReaderExcludedTags(
        value.whereType<String>().join(','),
      );
      if (parsed != null) {
        state = List<String>.unmodifiable(parsed);
      }
    }
  }

  /// 空输入表示清除额外隐藏；非法名称返回 false 并保持当前设置。
  Future<bool> setTags(String raw) async {
    final parsed = parseReaderExcludedTags(raw);
    if (parsed == null) return false;
    _revision++;
    state = List<String>.unmodifiable(parsed);
    await _save();
    return true;
  }

  Future<void> reset() async {
    _revision++;
    state = const <String>[];
    await _save();
  }

  Future<void> _save() async {
    final account = _account;
    final baseUrl = _baseUrl;
    if (_scope == null || account == null || baseUrl == null) return;
    await ref
        .read(appDbProvider)
        .saveKv(readerHiddenTagsKvKey(baseUrl), state, account: account);
  }
}

final readerHiddenTagsProvider =
    NotifierProvider<ReaderHiddenTagsNotifier, List<String>>(
      ReaderHiddenTagsNotifier.new,
    );

/// 正文标签偏好：按服务器 + 已认证账号隔离；改变只影响派生显示缓存。
class ReaderTagsNotifier extends Notifier<List<String>> {
  String? _scope;
  String? _account;
  String? _baseUrl;
  int _revision = 0;

  @override
  List<String> build() {
    final session = ref.watch(sessionProvider);
    final scope = _readerScope(session);
    _scope = scope;
    _account = scope == null ? null : session.handle;
    _baseUrl = scope == null ? null : session.baseUrl;
    if (scope != null) {
      Future.microtask(() => _load(scope));
    }
    // 切换或退出先回默认标签，避免把上一账号的正文规则用于下一账号。
    return List<String>.unmodifiable(defaultReaderTags);
  }

  Future<void> _load(String scope) async {
    if (_scope != scope) return;
    final account = _account;
    final baseUrl = _baseUrl;
    if (account == null || baseUrl == null) return;
    final revision = _revision;
    Object? value;
    try {
      value =
          (await ref
                  .read(appDbProvider)
                  .loadKv(readerTagsKvKey(baseUrl), account: account))
              ?.value;
    } on Object {
      return;
    }
    // 初始加载在用户刚修改/恢复默认之后才返回时必须丢弃旧值，
    // 否则慢查询会把刚保存的偏好改回旧标签。
    if (_scope != scope || revision != _revision) return;
    if (value is List) {
      final parsed = parseReaderTags(value.whereType<String>().join(','));
      if (parsed != null && parsed.isNotEmpty) {
        state = List<String>.unmodifiable(parsed);
      }
    }
  }

  /// 返回 false 表示输入非法（不改变当前生效标签）。
  Future<bool> setTags(String raw) async {
    final parsed = parseReaderTags(raw);
    if (parsed == null || parsed.isEmpty) return false;
    _revision++;
    state = List<String>.unmodifiable(parsed);
    await _save();
    return true;
  }

  Future<void> reset() async {
    _revision++;
    state = List<String>.unmodifiable(defaultReaderTags);
    await _save();
  }

  Future<void> _save() async {
    final account = _account;
    final baseUrl = _baseUrl;
    if (_scope == null || account == null || baseUrl == null) return;
    await ref
        .read(appDbProvider)
        .saveKv(readerTagsKvKey(baseUrl), state, account: account);
  }
}

final readerTagsProvider = NotifierProvider<ReaderTagsNotifier, List<String>>(
  ReaderTagsNotifier.new,
);

/// 角色级正文标签覆盖：`null` 表示未覆盖，沿用 [readerTagsProvider] 的全局值。
///
/// 键同时绑定规范化服务器、账号列与角色 avatar；切换角色/账号不会串用，
/// 清除覆盖只删除当前角色的行并立刻回落到全局默认。
class ReaderCharacterTagsNotifier extends Notifier<List<String>?> {
  ReaderCharacterTagsNotifier(this.avatar);

  final String avatar;
  String? _scope;
  String? _account;
  String? _baseUrl;
  int _revision = 0;

  @override
  List<String>? build() {
    final session = ref.watch(sessionProvider);
    final scope = _readerScope(session);
    _scope = scope;
    _account = scope == null ? null : session.handle;
    _baseUrl = scope == null ? null : session.baseUrl;
    if (scope != null) {
      Future.microtask(() => _load(scope));
    }
    return null;
  }

  Future<void> _load(String scope) async {
    if (_scope != scope) return;
    final account = _account;
    final baseUrl = _baseUrl;
    if (account == null || baseUrl == null) return;
    final revision = _revision;
    Object? value;
    try {
      value =
          (await ref
                  .read(appDbProvider)
                  .loadKv(
                    readerCharacterTagsKvKey(baseUrl, avatar),
                    account: account,
                  ))
              ?.value;
    } on Object {
      return;
    }
    if (_scope != scope || revision != _revision) return;
    if (value is List) {
      final parsed = parseReaderTags(value.whereType<String>().join(','));
      if (parsed != null && parsed.isNotEmpty) {
        state = List<String>.unmodifiable(parsed);
      }
    }
  }

  /// 返回 false 表示输入非法（不改变当前生效标签）。
  Future<bool> setTags(String raw) async {
    final parsed = parseReaderTags(raw);
    if (parsed == null || parsed.isEmpty) return false;
    _revision++;
    state = List<String>.unmodifiable(parsed);
    await _save();
    return true;
  }

  /// 清除当前角色的覆盖，回落到全局默认标签。
  Future<void> clear() async {
    _revision++;
    state = null;
    final account = _account;
    final baseUrl = _baseUrl;
    if (_scope == null || account == null || baseUrl == null) return;
    await ref
        .read(appDbProvider)
        .deleteKv(readerCharacterTagsKvKey(baseUrl, avatar), account: account);
  }

  Future<void> _save() async {
    final account = _account;
    final baseUrl = _baseUrl;
    if (_scope == null || account == null || baseUrl == null) return;
    await ref
        .read(appDbProvider)
        .saveKv(
          readerCharacterTagsKvKey(baseUrl, avatar),
          state,
          account: account,
        );
  }
}

final readerCharacterTagsProvider =
    NotifierProvider.family<ReaderCharacterTagsNotifier, List<String>?, String>(
      ReaderCharacterTagsNotifier.new,
    );

/// 当前账号的聊天配图缓存：作用域与仓库/同步协调器一致（服务器 + 账号）。
///
/// 切换账号、退出或客户端重建时 Riverpod 会 dispose 旧缓存并清空内存，
/// 迟到的下载结果不会再写入新作用域，也不会把上一账号的图片展示给下一账号。
final chatImageCacheProvider = Provider<ChatImageCache?>((ref) {
  final session = ref.watch(sessionProvider);
  final budget = ref.watch(readerCacheBudgetProvider);
  final client = session.client;
  final baseUrl = session.baseUrl;
  final handle = session.handle;
  if (client == null ||
      baseUrl == null ||
      baseUrl.isEmpty ||
      handle == null ||
      handle.isEmpty) {
    return null;
  }
  final cache = ChatImageCache(
    scope: '$baseUrl|$handle',
    maxBytes: budget.imageMaxBytes,
    maxEntries: budget.imageMaxEntries,
    fetch: client.fetchChatImage,
    cancellableFetch: (path, request) =>
        client.fetchChatImage(path, request: request),
  );
  ref.onDispose(cache.dispose);
  return cache;
});

/// 当前会话的角色头像缩略图内存缓存；按会话作用域重建，退出登录释放。
final avatarCacheProvider = Provider<AvatarCache>((ref) {
  final repo = ref.watch(repositoryProvider);
  final cache = AvatarCache((avatar) async {
    if (repo == null) return null;
    return repo.client.thumbnail(file: avatar);
  });
  ref.onDispose(cache.clear);
  return cache;
});

/// 系统低内存通知：每次内存压力递增，触发缓存让位。
///
/// 清理配图与头像字节缓存后由阅读器监听并清空渲染缓存；已显示的 Widget
/// 仍可在需要时重新按需加载/计算，不丢失聊天内容或未确认草稿。
class MemoryPressureNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void onMemoryPressure() {
    ref.read(chatImageCacheProvider)?.clear();
    ref.read(avatarCacheProvider).clear();
    state = state + 1;
  }
}

final memoryPressureProvider = NotifierProvider<MemoryPressureNotifier, int>(
  MemoryPressureNotifier.new,
);

/// 当前账号的显示正则配置；加载中/失败时退回无脚本，不阻塞阅读。
final displayRegexProvider = FutureProvider<DisplayRegexConfig>((ref) async {
  final repo = ref.watch(repositoryProvider);
  if (repo == null) return const DisplayRegexConfig();
  return repo.loadDisplayRegexConfig();
});

/// 角色列表（仓库内部网络失败会退本地缓存）。
final charactersProvider = FutureProvider<List<CharacterCard>>((ref) async {
  final repo = ref.watch(repositoryProvider);
  if (repo == null) return const [];
  return repo.loadCharacters();
});

/// 某角色的聊天列表。
final characterChatsProvider = FutureProvider.family<List<ChatSummary>, String>(
  (ref, avatar) async {
    final repo = ref.watch(repositoryProvider);
    if (repo == null) return const [];
    return repo.loadCharacterChats(avatar);
  },
);

/// 电脑页当前观察的聊天目标（会话内有效，不落盘）。
class RemoteTargetNotifier extends Notifier<RemoteTarget?> {
  @override
  RemoteTarget? build() {
    // 切换账号/退出后丢弃上一个会话观察的聊天目标。
    ref.watch(sessionProvider);
    return null;
  }

  void select(RemoteTarget target) => state = target;

  void clear() => state = null;
}

final remoteTargetProvider =
    NotifierProvider<RemoteTargetNotifier, RemoteTarget?>(
      RemoteTargetNotifier.new,
    );
