import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';

import '../core/app_db.dart';
import '../core/reader_style.dart';
import '../core/repository.dart';
import '../core/session_store.dart';

/// 在 main() 里用 overrideWithValue 注入。
final appDbProvider = Provider<AppDb>(
  (ref) => throw UnimplementedError('appDbProvider 需要在 main() 里 override'),
);
final sessionStoreProvider = Provider<SessionStore>(
  (ref) =>
      throw UnimplementedError('sessionStoreProvider 需要在 main() 里 override'),
);
final initialSessionProvider = Provider<StoredSession?>((ref) => null);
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

  @override
  SessionState build() {
    final saved = ref.watch(initialSessionProvider);
    if (saved == null) return const SessionState();
    final client = SillyTavernClient(baseUrl: saved.baseUrl)
      ..restoreSession(saved.client);
    return SessionState(
      client: client,
      baseUrl: saved.baseUrl,
      handle: saved.handle,
    );
  }

  Future<void> login({
    required String baseUrl,
    required String handle,
    required String password,
  }) async {
    final normalized = SillyTavernClient.normalizeBaseUrl(baseUrl);
    if (normalized.isEmpty) {
      throw const StException(StChannel.network, 'NO_ROUTE');
    }
    final client = _clientFor(normalized);
    try {
      await client.login(handle: handle, password: password);
    } on StException {
      rethrow;
    }
    await ref
        .read(sessionStoreProvider)
        .save(
          StoredSession(
            baseUrl: normalized,
            handle: handle,
            client: client.exportSession(),
          ),
        );
    _pending = null;
    state = SessionState(client: client, baseUrl: normalized, handle: handle);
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
    _pending?.close();
    _pending = null;
    final c = state.client;
    try {
      await c?.logout();
    } on Object {
      // 网络/接口错误不影响本地登出。
    }
    c?.close();
    try {
      await ref.read(sessionStoreProvider).clear();
    } on Object {
      // 存储不可用也允许退出。
    }
    state = const SessionState();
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
  return StRepository(client: client, db: ref.watch(appDbProvider));
});

/// 主题模式（system / light / dark），持久化到本地库。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(initialThemeModeProvider);

  Future<void> setMode(ThemeMode mode) async {
    state = mode;
    await ref.read(appDbProvider).saveKv('setting|theme_mode', mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// 启动时从 kv 读回的阅读样式。
final initialReaderStyleProvider = Provider<ReaderStyle>(
  (ref) => const ReaderStyle(),
);

/// 阅读器正文字号 / 行高，改完立刻生效并落 kv。
class ReaderStyleNotifier extends Notifier<ReaderStyle> {
  @override
  ReaderStyle build() => ref.watch(initialReaderStyleProvider);

  Future<void> setFontSize(double v) async {
    state = state.copyWith(fontSize: v);
    await _save();
  }

  Future<void> setLineHeight(double v) async {
    state = state.copyWith(lineHeight: v);
    await _save();
  }

  Future<void> reset() async {
    state = const ReaderStyle();
    await _save();
  }

  Future<void> _save() =>
      ref.read(appDbProvider).saveKv('setting|reader_style', state.toJson());
}

final readerStyleProvider = NotifierProvider<ReaderStyleNotifier, ReaderStyle>(
  ReaderStyleNotifier.new,
);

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
  RemoteTarget? build() => null;

  void select(RemoteTarget target) => state = target;

  void clear() => state = null;
}

final remoteTargetProvider =
    NotifierProvider<RemoteTargetNotifier, RemoteTarget?>(
      RemoteTargetNotifier.new,
    );
