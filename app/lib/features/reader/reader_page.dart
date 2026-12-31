import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

import '../../core/format.dart';
import '../../core/app_db.dart';
import '../../core/bookmarks.dart';
import '../../core/reading_progress.dart';
import '../../core/render_worker.dart';
import '../../core/repository.dart';
import '../../core/safe_markdown.dart';
import '../../core/sync_coordinator.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';
import '../remote/remote_status.dart';
import 'chat_image.dart';
import 'export_sheet.dart';
import 'floor_actions.dart';
import 'search.dart';
import 'search_worker.dart';
import 'swipe.dart';

/// 供回归测试确认快照更新时只重建受影响楼层（仅 debug/测试断言内累加）。
final Map<int, int> debugReaderMessageTileBuilds = <int, int>{};

/// 阅读器路由观察者：被新路由（例如另一聊天的通知深链）盖住时暂停同步，
/// 返回旧阅读器后重新挂接协调器，保证自动更新不会因路由栈而停止。
final RouteObserver<ModalRoute<void>> readerRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// 清空楼层 Widget 重建计数；测试在触发快照前后调用。
void debugResetReaderMessageTileBuilds() =>
    debugReaderMessageTileBuilds.clear();

typedef _TileSignature = ({
  String name,
  String sendDate,
  bool isUser,
  String resultText,
  DisplayRenderMode mode,
  bool missingBody,
  int swipeIndex,
  int swipeCount,
  bool highlight,
  TextStyle textStyle,
  double paragraphSpacing,
  String imageSlots,
  ChatImageCache? imageCache,
  bool Function()? imageCanSave,
  Listenable? imageInvalidation,
});

/// 单楼请求 memo：原始消息对象、swipe、深度、标签或正则可变对象未变时
/// 直接复用请求与 FNV key，避免滚动通知和每次 setState 重复哈希长正文。
class _RequestCacheEntry {
  const _RequestCacheEntry({
    required this.message,
    required this.shown,
    required this.depth,
    required this.tags,
    required this.excludedTags,
    required this.regex,
    required this.request,
    required this.key,
  });

  final ChatMessage message;
  final int shown;
  final int? depth;
  final List<String> tags;
  final List<String> excludedTags;
  final DisplayRegexConfig regex;
  final DisplayRequest request;
  final String key;
}

/// 阅读器：先显示本地缓存，再拉最新快照（替换并落盘）。
class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({
    super.key,
    required this.avatar,
    required this.chat,
    this.focusFloor,
    this.latest = false,
    this.focusBookmarkId,
    this.renderer,
    this.searchExecutor,
  });

  final String avatar;
  final String chat;

  /// 测试可注入确定性渲染器或真实 isolate；生产默认见 [defaultDisplayRenderer]。
  final DisplayRenderer? renderer;

  /// 测试可注入确定性搜索执行器或真实 isolate；生产默认见 [defaultReaderSearchExecutor]。
  final ReaderSearchExecutor? searchExecutor;

  /// 深链要定位的楼层下标（0 = 第一楼）；null 表示不跳。
  final int? focusFloor;

  /// 用户显式选择“最新回复”：不自动恢复续读进度，首次加载后定位到尾部。
  final bool latest;

  /// Issue #7：跨聊天（同角色、同账号）跳转的本地书签 id。
  final int? focusBookmarkId;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with RouteAware, WidgetsBindingObserver {
  List<ChatMessage>? _messages;
  int _fetchedAt = 0;
  bool _fromCache = false;
  bool _loadingFresh = true;
  StException? _error;

  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _search = TextEditingController();
  final _itemScroll = ItemScrollController();
  final _itemPositions = ItemPositionsListener.create();
  late final RenderCache _renderCache;

  /// 已构建楼层 Widget 的小窗口缓存。输入、渲染结果、swipe、高亮、样式与
  /// 配图都没变时直接返回同一个 Widget 实例，Flutter 会跳过该楼 Element
  /// 重建；只改一楼或尾部追加时不重建其余可见楼。
  final Map<int, ({_TileSignature signature, Widget widget})> _tileCache = {};
  final Map<int, _RequestCacheEntry> _requestCache = {};
  int _requestKeyComputations = 0;
  late final int _cachePageSize;
  late final DisplayRenderer _displayRenderer;
  late final ReaderSearchExecutor _searchExecutor;
  int _renderEpoch = 0;
  final Set<String> _requestedRenderKeys = <String>{};
  final Map<String, String> _renderFailures = <String, String>{};
  DisplayRegexConfig _displayRenderRegex = const DisplayRegexConfig();
  List<String> _displayRenderHiddenTags = const <String>[];
  bool _disposed = false;
  DisplayRegexConfig _regex = const DisplayRegexConfig();
  String? _regexScope;
  List<String> _hiddenTags = const <String>[];
  Map<int, int> _depthByIndex = const {};
  bool _searchOpen = false;
  bool _immersive = false;
  bool _immersiveComposer = false;
  int? _focusIndex;
  bool _floorJumped = false;
  bool _focusAppliedInSync = false;

  /// 用户主动滚动/离开初始目标后，显式“最新回复”/深链只应保持为一次性
  /// 定位；后续同步快照必须跟随用户所在楼层，不能再次套用入口目标。
  bool _explicitTargetAbandoned = false;
  bool _jumpToFloorDialogOpen = false;
  final Map<int, int> _swipeView = {};

  /// Issue #5：搜索投影与匹配在后台 isolate 或测试同步适配器中执行。
  /// 以下只是输入/结果快照，UI build 不再调用同步 renderDisplay。
  List<ChatMessage>? _searchInputMessages;
  List<String>? _searchInputTags;
  List<String>? _searchInputHiddenTags;
  DisplayRegexConfig? _searchInputRegex;
  Map<int, int> _searchInputSwipes = const {};
  Map<int, int>? _searchInputDepthByIndex;
  String _searchInputQuery = '';
  String _searchInputChatKey = '';
  String _searchInputCharacterName = '';
  int _searchGeneration = 0;
  List<MessageMatch>? _searchResults;
  bool _searchFailed = false;
  bool _searchIncomplete = false;

  /// Issue #5：生产 isolate 搜索会在启动时复制整段聊天，连续输入时等停顿
  /// 180ms 再提交最终查询，避免每个字符都取消并重建 worker。
  static const _searchDebounceDelay = Duration(milliseconds: 180);
  Timer? _searchDebounce;

  /// 缓存窗口：只常驻最新一页，[_windowStart] 指向最旧已加载楼层的下标。
  /// 在线快照仍全量替换；旧楼层只在用户向上滚动、搜索、导出或深链时按需补齐。
  int _windowStart = 0;
  int _totalCount = 0;
  bool _hasOlder = false;
  bool _loadingOlder = false;
  bool _windowFailed = false;
  int _windowGeneration = 0;
  bool _olderLoadScheduled = false;
  bool _userScrolled = false;
  int _olderPrefetchCount = 0;
  int? _olderPrefetchTriggerFloor;
  int? _olderPrefetchFromStart;
  bool get _isWindowed => _windowStart > 0;
  PendingRequest? _pending;
  String _sendStatus = '';
  bool _sending = false;
  String? _unconfirmedText;
  RemoteObserve? _observe;

  /// 电脑主动追加新楼层但未强制跳底时，累计尚未查看的新内容数量。
  int _newContentCount = 0;
  bool _hasNewerAfterRestore = false;

  /// Issue #7：本地续读进度。只在用户停顿/离页/后台时落盘，绝不写回服务器。
  StRepository? _progressRepo;
  Future<void>? _progressHydration;
  ReadingProgress? _savedProgress;
  bool _progressHydrated = false;
  bool _restoreApplied = false;
  Timer? _progressTimer;
  bool _progressDirty = false;
  bool _progressForceSave = false;
  int _progressCaptureRetries = 0;
  bool _latestRouteJumped = false;
  bool _latestAppliedInSync = false;
  String? _progressNotice;

  /// Issue #7 第二阶段：本地只读书签。书签不写回服务器，只恢复原楼与候选版本。
  final List<FloorBookmark> _bookmarks = <FloorBookmark>[];
  StRepository? _bookmarksRepo;
  Future<void>? _bookmarksHydration;
  // 书签读取可能由返回阅读器、打开面板、保存/删除多处并发发起；只允许
  // 最新一次查询写回内存列表，较早但迟到的结果不能覆盖较新的本地库状态。
  int _bookmarksLoadSeq = 0;
  FloorBookmark? _routeBookmark;
  bool _routeBookmarkLoaded = false;
  bool _routeBookmarkApplied = false;
  bool _routeBookmarkNoticeShown = false;
  // 书签定位动画尚未结束：期间收到的在线快照仍锚定书签目标，而不是把
  // 中间帧当成用户位置拉回。动画结束或用户主动拖动后清除。
  bool _bookmarkNavigationPending = false;
  FloorBookmark? _bookmarkNavigationBookmark;

  SyncCoordinator? _coordinator;
  StreamSubscription<SyncEvent>? _syncSub;
  StreamSubscription<bool>? _onlineSub;
  late final ProviderContainer _providerContainer;
  bool _online = true;
  ModalRoute<void>? _subscribedRoute;
  bool _covered = false;

  Timer? _draftTimer;
  bool _draftLoaded = false;
  bool _draftEditedWhileLoading = false;
  StRepository? _repoRef;
  String _draftSeenText = '';
  Timer? _renderPersistTimer;
  final Map<String, DisplayResult> _pendingRenderPersist = {};
  final Set<String> _queuedRenderPersistKeys = {};
  StRepository? _renderRepo;
  Future<void>? _renderHydration;
  int _persistedRenderCacheEntries = 0;
  SessionState? _imageGuardSession;
  bool Function()? _imageCanSave;
  final ValueNotifier<int> _imageInvalidation = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _providerContainer = ProviderScope.containerOf(context, listen: false);
    final capacity = ref.read(readerCacheBudgetProvider).renderCacheCapacity;
    _cachePageSize = capacity;
    _renderCache = RenderCache(capacity: capacity);
    _displayRenderer = widget.renderer ?? defaultDisplayRenderer();
    _searchExecutor = widget.searchExecutor ?? defaultReaderSearchExecutor();
    _input.addListener(_onInputChanged);
    _itemPositions.itemPositions.addListener(_onVisiblePositionsChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      readerRouteObserver.unsubscribe(this);
      readerRouteObserver.subscribe(this, route);
      _subscribedRoute = route;
    }
  }

  @override
  void dispose() {
    _flushReadingProgress();
    WidgetsBinding.instance.removeObserver(this);
    readerRouteObserver.unsubscribe(this);
    _subscribedRoute = null;
    unawaited(_syncSub?.cancel());
    _syncSub = null;
    unawaited(_onlineSub?.cancel());
    _onlineSub = null;
    _coordinator?.detachReader(_target);
    _coordinator = null;
    _windowGeneration++;
    _draftTimer?.cancel();
    _flushPendingRenderCache();
    _renderHydration = null;
    _itemPositions.itemPositions.removeListener(_onVisiblePositionsChanged);
    _disposed = true;
    _invalidateRenderJobs();
    unawaited(_displayRenderer.dispose());
    _clearSearchMemo();
    unawaited(_searchExecutor.dispose());
    _renderCache.clear();
    _tileCache.clear();
    _depthByIndex = const {};
    _input.removeListener(_onInputChanged);
    if (_draftLoaded || _draftEditedWhileLoading) {
      unawaited(_persistDraft(_input.text));
    }
    _input.dispose();
    _inputFocus.dispose();
    _search.dispose();
    _imageInvalidation.value++;
    _imageInvalidation.dispose();
    super.dispose();
  }

  /// 新的聊天/通知路由盖住本阅读器时立即停止它的同步，避免两个阅读器
  /// 同时拉快照；返回本页时在 didPopNext 中重新挂接并补拉期间的变化。
  @override
  void didPushNext() {
    if (_covered) return;
    _covered = true;
    _flushReadingProgress();
    _coordinator?.detachReader(_target);
  }

  @override
  void didPopNext() {
    if (!_covered) return;
    _covered = false;
    _coordinator?.attachReader(_target);
    final repo = ref.read(repositoryProvider);
    if (repo != null && _isCurrentRepo(repo)) {
      // 被推入的阅读器可能删除了跨聊天书签；返回后刷新列表与楼层上的
      // 书签标记，不能继续展示已经删除的本地引用。
      unawaited(_reloadBookmarks(repo));
    }
  }

  @override
  void didPop() {
    _covered = true;
    _flushReadingProgress();
    _coordinator?.detachReader(_target);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 进入后台/锁屏前立即写回尚未到防抖期限的阅读位置；不依赖页面销毁。
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _flushReadingProgress();
    }
  }

  // ---- 草稿：按聊天隔离，退出不清；发送成功即清（设计稿 §7） ----

  Future<void> _loadDraft() async {
    if (!mounted) return;
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    _repoRef = repo;
    String? loaded;
    try {
      final d = await repo.loadDraft(widget.avatar, _chatId);
      loaded = d?.text;
    } on Object {
      // 草稿读失败不阻塞阅读。
    }
    // 迟到结果只能在仍是同一账号/同一仓库且页面未销毁时应用。
    if (!mounted || !identical(ref.read(repositoryProvider), repo)) return;
    final editedWhileLoading = _draftEditedWhileLoading;
    _draftEditedWhileLoading = false;
    final onDisk = loaded ?? '';
    _draftLoaded = true;
    _draftSeenText = onDisk;
    // 用户在加载窗口内已经输入、清空或发送过时，输入框以用户操作为准；
    // 迟到的旧草稿不能把刚清空的输入框重新填满。
    if (!editedWhileLoading &&
        loaded != null &&
        loaded.isNotEmpty &&
        _input.text.isEmpty) {
      _input.text = loaded;
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    }
    // 以磁盘内容为基准，加载窗口内的修改（包括清空）交给输入防抖落库。
    if (_input.text != onDisk) _onInputChanged();
  }

  void _onInputChanged() {
    if (!_draftLoaded) {
      _draftEditedWhileLoading = true;
      return;
    }
    final repo = _repoRef;
    if (repo == null) return;
    // 光标/选区变动也会通知，内容没变不重复落盘。
    final text = _input.text;
    if (text == _draftSeenText) return;
    _draftSeenText = text;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persistDraft(text));
    });
  }

  Future<void> _persistDraft(String text, {StRepository? repo}) async {
    final target = repo ?? _repoRef;
    if (target == null) return;
    try {
      if (text.trim().isEmpty) {
        await target.deleteDraft(widget.avatar, _chatId);
      } else {
        await target.saveDraft(widget.avatar, _chatId, text);
      }
    } on Object {
      // 草稿写失败不打扰阅读。
    }
  }

  String get _characterName => widget.avatar.replaceAll(
    RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false),
    '',
  );

  String get _chatId => widget.chat.endsWith('.jsonl')
      ? widget.chat.substring(0, widget.chat.length - 6)
      : widget.chat;

  RemoteTarget get _target =>
      RemoteTarget(avatar: widget.avatar, chat: _chatId);

  /// 楼层深度：最新一条非系统消息为 0，越旧越大；与显示正则的 depth 过滤一致。
  static Map<int, int> _computeDepths(List<ChatMessage> messages) {
    final depths = <int, int>{};
    var depth = 0;
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.isSystem) continue;
      depths[m.index] = depth++;
    }
    return depths;
  }

  DisplayRequest _requestFor(
    ChatMessage m,
    int shown,
    List<String> tags,
    DisplayRegexConfig regex,
  ) {
    return DisplayRequest(
      rawText: displayTextFor(m, shown),
      name: m.name,
      characterName: m.isUser ? '你' : _characterName,
      isUser: m.isUser,
      isSystem: m.isSystem,
      extraType: m.extraType,
      depth: m.isSystem ? null : _depthByIndex[m.index],
      readerTags: tags,
      excludedTags: _hiddenTags,
      regex: regex,
      swipeIndex: shown,
      chatKey: '${widget.avatar}|${widget.chat}',
    );
  }

  String get _renderCacheChatKey => '${widget.avatar}|${widget.chat}';

  /// 首次展示消息前恢复持久渲染结果；同一页面/协调器只需读一次库。
  Future<void> _ensureRenderCacheHydrated(StRepository? repo) {
    if (repo == null) return Future<void>.value();
    final existing = _renderHydration;
    if (existing != null) return existing;
    final future = _hydrateRenderCache(repo);
    _renderHydration = future;
    return future;
  }

  Future<void> _hydrateRenderCache(StRepository repo) async {
    List<({String requestKey, DisplayResult result})> rows;
    try {
      rows = await repo.loadRenderCache(
        _renderCacheChatKey,
        limit: _renderCache.capacity,
      );
    } on Object {
      // 派生缓存损坏或读取失败只按未命中处理，不阻塞消息展示。
      return;
    }
    if (!mounted || !identical(_renderRepo, repo)) return;
    // 库按最近使用倒序返回；先注入较旧的，超容量时留下较新的在 LRU 尾部。
    var added = 0;
    for (final row in rows.reversed) {
      if (_renderCache.seed(row.requestKey, row.result)) added++;
    }
    _persistedRenderCacheEntries = added;
    if (added > 0 && mounted) setState(() {});
  }

  void _queueRenderCachePersist(String requestKey, DisplayResult result) {
    final repo = _renderRepo;
    if (repo == null) return;
    if (!_queuedRenderPersistKeys.add(requestKey)) return;
    _pendingRenderPersist[requestKey] = result;
    _renderPersistTimer ??= Timer(const Duration(milliseconds: 400), () {
      _flushPendingRenderCache(repo: repo);
    });
  }

  /// 把已算出的派生结果批量写回当前账号的仓库；切换账号/退出时先写回旧
  /// 仓库再清空待写队列，避免把上一账号的正文串到下一账号。
  void _flushPendingRenderCache({StRepository? repo, String? chatKey}) {
    _renderPersistTimer?.cancel();
    _renderPersistTimer = null;
    final target = repo ?? _renderRepo;
    final entries = Map<String, DisplayResult>.of(_pendingRenderPersist);
    _pendingRenderPersist.clear();
    _queuedRenderPersistKeys.clear();
    if (target == null || entries.isEmpty) return;
    final key = chatKey ?? _renderCacheChatKey;
    unawaited(_persistRenderCacheEntries(target, key, entries));
  }

  Future<void> _persistRenderCacheEntries(
    StRepository repo,
    String chatKey,
    Map<String, DisplayResult> entries,
  ) async {
    try {
      await repo.saveRenderCache(chatKey, entries);
    } on Object {
      // 持久化派生缓存失败不影响阅读；下次重新渲染可以再写入。
    }
  }

  /// 取消当前代次的全部隔离渲染请求并清空错误态；迟到的结果按 epoch 丢弃。
  void _invalidateRenderJobs() {
    _renderEpoch++;
    _requestedRenderKeys.clear();
    _renderFailures.clear();
    _displayRenderer.cancelAll();
  }

  void _ensureAsyncRender(_RequestCacheEntry entry) {
    if (_disposed || !_requestedRenderKeys.add(entry.key)) return;
    unawaited(_runAsyncRender(entry));
  }

  Future<void> _runAsyncRender(_RequestCacheEntry entry) async {
    final epoch = _renderEpoch;
    try {
      final result = await _displayRenderer.render(
        requestKey: entry.key,
        request: entry.request,
      );
      if (_disposed || !mounted || epoch != _renderEpoch) return;
      final inserted = _renderCache.storeComputed(entry.key, result);
      if (inserted) _queueRenderCachePersist(entry.key, result);
      _requestedRenderKeys.remove(entry.key);
      _renderFailures.remove(entry.key);
      setState(() {});
    } on RenderCancelled {
      if (epoch == _renderEpoch) _requestedRenderKeys.remove(entry.key);
    } on Object catch (error) {
      if (_disposed || !mounted || epoch != _renderEpoch) return;
      _requestedRenderKeys.remove(entry.key);
      _renderFailures[entry.key] = error is RenderJobTimeout
          ? '渲染超时，已终止本次排版'
          : '正文渲染失败，请重试';
      setState(() {});
    }
  }

  void _retryRender(_RequestCacheEntry entry) {
    if (!mounted) return;
    setState(() {
      _renderFailures.remove(entry.key);
      _requestedRenderKeys.remove(entry.key);
    });
    _ensureAsyncRender(entry);
  }

  static bool _sameTags(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 快照解析每次都会重建 `ChatMessage` 对象；请求缓存只关心进入
  /// `DisplayRequest` 的字段，不能因对象不是同一实例而让未变化楼层重算。
  /// `raw` 只供图片/扩展提取，改动它不会改变这里的正文请求。
  static bool _sameRequestMessage(ChatMessage a, ChatMessage b) {
    if (a.index != b.index ||
        a.name != b.name ||
        a.isUser != b.isUser ||
        a.isSystem != b.isSystem ||
        a.extraType != b.extraType ||
        a.mes != b.mes ||
        displayTextOverride(a) != displayTextOverride(b) ||
        a.swipes.length != b.swipes.length) {
      return false;
    }
    for (var i = 0; i < a.swipes.length; i++) {
      if (a.swipes[i] != b.swipes[i]) return false;
    }
    return true;
  }

  /// 楼层深度只由位置、下标与系统消息标记决定；迟到图片等原地更新
  /// 不改变这些布局输入时，复用深度表而不是每次快照都全量重算。
  static bool _sameDepthLayout(List<ChatMessage> a, List<ChatMessage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].index != b[i].index || a[i].isSystem != b[i].isSystem) {
        return false;
      }
    }
    return true;
  }

  /// 窗口前插/补齐后，只淘汰已不存在或正文请求输入变化的缓存条目。
  /// 窗口态 `_messages` 的 `index` 不是从 0 开始，必须按消息下标查找，
  /// 不能拿 `index` 直接当列表位置。
  void _retainRequestsFor(List<ChatMessage> messages) {
    final byIndex = <int, ChatMessage>{
      for (final message in messages) message.index: message,
    };
    _requestCache.removeWhere((index, entry) {
      final current = byIndex[index];
      return current == null || !_sameRequestMessage(entry.message, current);
    });
  }

  /// 返回可跨列表重建/滚动通知复用的请求与 key；任何输入变化都会重算。
  _RequestCacheEntry _requestEntryFor(
    ChatMessage m,
    int shown,
    List<String> tags,
    DisplayRegexConfig regex,
  ) {
    final depth = m.isSystem ? null : _depthByIndex[m.index];
    final cached = _requestCache[m.index];
    final sameBase =
        cached != null &&
        _sameRequestMessage(cached.message, m) &&
        cached.shown == shown &&
        identical(cached.regex, regex) &&
        _sameTags(cached.tags, tags) &&
        _sameTags(cached.excludedTags, _hiddenTags);
    if (sameBase && cached.depth == depth) {
      return cached;
    }
    final request = _requestFor(m, shown, tags, regex);
    // 显示正则不消费 depth（例如 minDepth 0 无上界）时，电脑追加新楼让
    // 旧楼 depth 顺移并不改变输出或请求 key。保留旧请求/key，只更新记录
    // 的 depth，避免整屏正文重新哈希；真正依赖 depth 的正则仍会重算。
    if (sameBase && depth != null && !depthAffectsRequestKey(request)) {
      final entry = _RequestCacheEntry(
        message: m,
        shown: shown,
        depth: depth,
        tags: cached.tags,
        excludedTags: cached.excludedTags,
        regex: regex,
        request: cached.request,
        key: cached.key,
      );
      _requestCache[m.index] = entry;
      return entry;
    }
    final key = computeRequestKey(request);
    _requestKeyComputations++;
    final entry = _RequestCacheEntry(
      message: m,
      shown: shown,
      depth: depth,
      tags: List<String>.of(tags),
      excludedTags: List<String>.of(_hiddenTags),
      regex: regex,
      request: request,
      key: key,
    );
    _requestCache[m.index] = entry;
    return entry;
  }

  Widget _messageTileFor({
    required int i,
    required ChatMessage m,
    required DisplayResult result,
    required int shown,
    required int count,
    required List<String?> imageSlots,
    required ChatImageCache? imageCache,
    required bool Function()? imageCanSave,
    required Listenable? imageInvalidation,
    required TextStyle textStyle,
    required double paragraphSpacing,
  }) {
    final multiple = count > 1;
    final signature = (
      name: m.name,
      sendDate: m.sendDate,
      isUser: m.isUser,
      resultText: result.text,
      mode: result.mode,
      missingBody: result.missingBody,
      swipeIndex: multiple ? shown : -1,
      swipeCount: multiple ? count : 1,
      highlight: _focusIndex == i,
      textStyle: textStyle,
      paragraphSpacing: paragraphSpacing,
      imageSlots: imageSlots.map((p) => p ?? '\u0001').join('\u0000'),
      imageCache: imageCache,
      imageCanSave: imageCanSave,
      imageInvalidation: imageInvalidation,
    );
    final cached = _tileCache[m.index];
    if (cached != null && cached.signature == signature) {
      return cached.widget;
    }
    final widget = _MessageTile(
      key: ValueKey('reader-floor-${m.index}'),
      message: m,
      highlight: _focusIndex == i,
      onLongPress: () => _openFloorActions(i),
      result: result,
      swipeIndex: multiple ? shown : -1,
      swipeCount: count,
      onShiftSwipe: (d) => _shiftSwipeView(_messageAt(i) ?? m, d),
      imageSlots: imageSlots,
      imageCache: imageCache,
      imageCanSave: imageCanSave,
      imageInvalidation: imageInvalidation,
      textStyle: textStyle,
      paragraphSpacing: paragraphSpacing,
    );
    _tileCache[m.index] = (signature: signature, widget: widget);
    return widget;
  }

  void _onVisiblePositionsChanged() {
    if (!mounted) return;
    final msgs = _messages;
    if (msgs == null || msgs.isEmpty) return;
    final positions = _itemPositions.itemPositions.value;
    if (positions.isEmpty) return;
    final tags = _effectiveTags();
    final keep = <String>{};
    for (final p in positions) {
      // 当前窗口及前后各两楼预取；其余从内存缓存剔除，滚动回来再按需计算。
      for (var i = p.index - 2; i <= p.index + 2; i++) {
        final m = _messageAt(i);
        if (m == null) continue;
        final shown = _swipeView[m.index] ?? initialSwipeIndex(m);
        keep.add(_requestEntryFor(m, shown, tags, _regex).key);
      }
    }
    if (keep.isNotEmpty) _renderCache.retainOnly(keep);
    // 随可视窗口回收离屏楼层 Widget，缓存始终只保留可视楼层附近。
    int? minFloor;
    int? maxFloor;
    for (final p in positions) {
      if (_messageAt(p.index) == null) continue;
      if (minFloor == null || p.index < minFloor) minFloor = p.index;
      if (maxFloor == null || p.index > maxFloor) maxFloor = p.index;
    }
    if (minFloor != null && maxFloor != null) {
      final lo = minFloor - 2;
      final hi = maxFloor + 2;
      _tileCache.removeWhere((i, _) => i < lo || i > hi);
    }
    final loaderVisible = positions.any((p) => p.index < _windowStart);
    final visible = positions.where(
      (p) => p.itemTrailingEdge > 0 && p.itemLeadingEdge < 1,
    );
    final firstVisible = visible.isEmpty
        ? null
        : visible.map((p) => p.index).reduce((a, b) => a < b ? a : b);
    // 用户真正滚动过、且距窗口顶部只剩两楼时，提前在后台取更早一页；
    // 初始直接定位窗口首楼不触发。前插旧页后锚点距新窗口顶部通常还有
    // 整页距离，因此不会连锁加载，只有继续向上滚到接近顶部才再预取。
    final prefetchNearTop =
        _userScrolled &&
        firstVisible != null &&
        firstVisible >= _windowStart &&
        firstVisible <= _windowStart + 2;
    if (_isWindowed &&
        _hasOlder &&
        !_loadingOlder &&
        !_windowFailed &&
        !_olderLoadScheduled &&
        (loaderVisible || prefetchNearTop)) {
      if (prefetchNearTop && !loaderVisible) {
        _olderPrefetchCount++;
        _olderPrefetchTriggerFloor = firstVisible;
        _olderPrefetchFromStart = _windowStart;
      }
      final generation = _windowGeneration;
      _olderLoadScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _windowGeneration) return;
        _olderLoadScheduled = false;
        unawaited(_loadOlder());
      });
    }
    // 程序化锚点恢复/后台快照也会触发位置通知，不能当成用户停顿来重置
    // 防抖计时器；否则持续同步时首次打开或书签定位可能一直无法落盘。
    if (_userScrolled) _scheduleReadingProgressSave();
  }

  /// 供回归测试确认低内存通知确实释放了阅读器进程内渲染缓存。
  int get debugRenderCacheLength => _renderCache.length;

  /// 供回归测试确认 depth 顺移不会让未变化楼层重新投影/清洗。
  int get debugRenderCacheMisses => _renderCache.misses;

  /// 供回归测试确认内层重建与持久缓存还原都真正命中并刷新了 LRU。
  int get debugRenderCacheHits => _renderCache.hits;

  /// 供回归测试确认重复构建/滚动不会重新哈希未变化楼层的整段正文。
  int get debugRequestKeyComputations => _requestKeyComputations;

  /// 供回归测试确认楼层 Widget 缓存会随可视窗口回收。
  int get debugTileCacheLength => _tileCache.length;

  /// 供回归测试确认设备档位预算已作用于渲染窗口。
  int get debugRenderCacheCapacity => _renderCache.capacity;

  /// 供回归测试确认只加载了一页缓存，以及按需补齐后的窗口范围。
  int get debugLoadedFloorCount => _messages?.length ?? 0;
  int get debugPersistedRenderCacheEntries => _persistedRenderCacheEntries;
  int get debugWindowStart => _windowStart;
  int get debugTotalFloorCount => _totalCount;
  int get debugOlderPrefetchCount => _olderPrefetchCount;
  int? get debugOlderPrefetchTriggerFloor => _olderPrefetchTriggerFloor;
  int? get debugOlderPrefetchFromStart => _olderPrefetchFromStart;
  int? get debugFirstVisibleFloor {
    final visible = _itemPositions.itemPositions.value.where(
      (p) => p.itemTrailingEdge > 0 && p.itemLeadingEdge < 1,
    );
    if (visible.isEmpty) return null;
    return visible.map((p) => p.index).reduce((a, b) => a < b ? a : b);
  }

  /// 当前已加载窗口中的第 [i] 楼；窗口外或下标错位时返回 null。
  ChatMessage? _messageAt(int i) {
    final msgs = _messages;
    if (msgs == null || i < _windowStart) return null;
    final pos = i - _windowStart;
    if (pos < 0 || pos >= msgs.length) return null;
    final m = msgs[pos];
    return m.index == i ? m : null;
  }

  /// 当前视口中最上面一个可见项及其相对视口前缘的位置比例。
  ({int index, double alignment})? _visibleTopAnchor() {
    // 只以真实已加载楼层为锚点：占位项没有正文高度，滚动经过占位时
    // 它们不能代表用户正在阅读的位置。取最上面的真实楼并记录其前缘比例，
    // 前插/全量替换后把它放回同一视口位置。
    final visible = _itemPositions.itemPositions.value.where(
      (p) =>
          _messageAt(p.index) != null &&
          p.itemTrailingEdge > 0 &&
          p.itemLeadingEdge < 1,
    );
    if (visible.isEmpty) return null;
    final top = visible.reduce((a, b) => a.index <= b.index ? a : b);
    return (index: top.index, alignment: top.itemLeadingEdge.clamp(0.0, 1.0));
  }

  /// 显式进入（最新回复/深链）的初始目标；用户尚未主动滚动前，后续快照
  /// 也必须锚定在这个目标，不能把程序化滚动动画的中间帧当成用户位置。
  ({int index, double alignment})? _explicitRouteAnchor(
    List<ChatMessage> msgs,
  ) {
    final count = msgs.length;
    if (count <= 0) return null;
    final navigating = _bookmarkNavigationBookmark;
    if (_bookmarkNavigationPending && navigating != null && msgs.isNotEmpty) {
      final res = resolveFloorBookmark(navigating, msgs);
      if (res.floor != null) return (index: res.floor!, alignment: 0.1);
    }
    final bookmark = _routeBookmark;
    if (_restoreApplied || _explicitTargetAbandoned) return null;
    if (widget.latest) return (index: count - 1, alignment: 0);
    final floor = widget.focusFloor;
    if (floor != null && floor >= 0 && floor < count) {
      return (index: floor, alignment: 0.1);
    }
    if (bookmark != null && _routeBookmarkApplied && msgs.isNotEmpty) {
      final res = resolveFloorBookmark(bookmark, msgs);
      if (res.floor != null) return (index: res.floor!, alignment: 0.1);
    }
    return null;
  }

  /// 取消书签滚动导航的显式锚点，改以用户当前可见位置为准。
  void _clearBookmarkNavigation() {
    _bookmarkNavigationPending = false;
    _bookmarkNavigationBookmark = null;
  }

  /// 列表数据替换后保持原先可见楼层的视口位置（锚点越界时贴近新窗口边界）。
  void _restoreAnchor(
    ({int index, double alignment})? anchor, {
    int minIndex = 0,
  }) {
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScroll.isAttached || _totalCount <= 0) return;
      var index = anchor.index;
      if (index < minIndex) index = minIndex;
      if (index >= _totalCount) index = _totalCount - 1;
      _itemScroll.jumpTo(
        index: index,
        alignment: index == anchor.index ? anchor.alignment : 0,
      );
    });
  }

  /// 当前生效的正文标签：角色级覆盖优先，否则使用账号级全局默认。
  List<String> _effectiveTags() {
    final override = ref.read(readerCharacterTagsProvider(widget.avatar));
    return override ?? ref.read(readerTagsProvider);
  }

  Future<void> _openReaderTagEditor() async {
    final avatar = widget.avatar;
    final session = ref.read(sessionProvider);
    final override = ref.read(readerCharacterTagsProvider(avatar));
    final global = ref.read(readerTagsProvider);
    final result =
        await showDialog<({String? raw, bool forCharacter, bool reset})>(
          context: context,
          builder: (context) => _ReaderTagsDialog(
            current: override ?? global,
            global: global,
            hasOverride: override != null,
          ),
        );
    // 弹窗期间切换账号/退出时，旧会话的标签输入不能落到新账号。
    if (result == null || !_isCurrentSession(session)) return;
    if (result.reset) {
      if (result.forCharacter) {
        await ref.read(readerCharacterTagsProvider(avatar).notifier).clear();
        if (!_isCurrentSession(session)) return;
        _showSnack('已恢复为全局默认标签');
      } else {
        await ref.read(readerTagsProvider.notifier).reset();
        if (!_isCurrentSession(session)) return;
        _showSnack('已恢复默认正文标签');
      }
      return;
    }
    final raw = result.raw ?? '';
    final ok = result.forCharacter
        ? await ref
              .read(readerCharacterTagsProvider(avatar).notifier)
              .setTags(raw)
        : await ref.read(readerTagsProvider.notifier).setTags(raw);
    if (!_isCurrentSession(session)) return;
    if (!ok) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('标签无效，未应用')));
    }
  }

  bool _isCurrentSession(SessionState session) =>
      mounted && identical(ref.read(sessionProvider), session);

  bool _isCurrentRepo(StRepository repo) =>
      mounted && identical(ref.read(repositoryProvider), repo);

  // ---- Issue #7：本地阅读进度（只读恢复 + 节流落盘，绝不写回服务器） ----

  Future<void> _ensureReadingProgress(StRepository repo) {
    if (_progressHydrated && identical(_progressRepo, repo)) {
      return Future<void>.value();
    }
    if (identical(_progressRepo, repo) && _progressHydration != null) {
      return _progressHydration!;
    }
    _progressRepo = repo;
    final future = _loadReadingProgressFor(repo);
    _progressHydration = future;
    return future;
  }

  Future<void> _loadReadingProgressFor(StRepository repo) async {
    if (widget.focusBookmarkId != null) {
      FloorBookmark? bookmark;
      ReadingProgress? saved;
      try {
        bookmark = await repo.loadBookmark(widget.focusBookmarkId!);
      } on Object {
        bookmark = null;
      }
      // 书签可能已经被删除或原楼丢失；同时读取当前账号本聊天的旧续读
      // 位置，仅在书签确认无法定位时作为安全回退，有效书签始终优先。
      try {
        saved = await repo.loadReadingProgress(widget.avatar, widget.chat);
      } on Object {
        saved = null;
      }
      if (!mounted ||
          !_isCurrentRepo(repo) ||
          !identical(_progressRepo, repo)) {
        return;
      }
      _savedProgress = saved;
      _routeBookmark = bookmark;
      _routeBookmarkLoaded = true;
      _progressHydrated = true;
      return;
    }
    // 显式“最新回复”或通知/链接指定楼层优先，不能被旧续读记录抢走位置。
    if (widget.latest || widget.focusFloor != null) {
      if (mounted && _isCurrentRepo(repo) && identical(_progressRepo, repo)) {
        _progressHydrated = true;
      }
      return;
    }
    ReadingProgress? saved;
    try {
      saved = await repo.loadReadingProgress(widget.avatar, widget.chat);
    } on Object {
      // 本地续读记录缺失或损坏只当作没有记录，不阻塞进入聊天。
      saved = null;
    }
    if (!mounted || !_isCurrentRepo(repo) || !identical(_progressRepo, repo)) {
      return;
    }
    _savedProgress = saved;
    _progressHydrated = true;
  }

  /// 在 setState 内应用恢复结果：只读候选仅当内容版本仍一致时恢复。
  void _applyRestoredFields(
    ReadingAnchorResolution restored,
    List<ChatMessage> msgs,
  ) {
    final m = msgs[restored.floor];
    final viewed = restored.viewedSwipe;
    if (viewed != null) _swipeView[m.index] = viewed;
    _hasNewerAfterRestore = restored.floor < msgs.length - 1;
    _progressNotice = restored.notice;
  }

  String? _bookmarkFallbackNotice(
    String? bookmarkNotice,
    ReadingAnchorResolution restored,
  ) {
    final parts = <String>[
      if (bookmarkNotice != null && bookmarkNotice.isNotEmpty) bookmarkNotice,
      if (restored.notice != null && restored.notice!.isNotEmpty)
        restored.notice!,
      '已回到上次阅读位置',
    ];
    return parts.join('；');
  }

  /// 显式书签无法定位时，回到同账号同聊天保存的旧续读位置，并保留
  /// 书签失效提示；不静默落到顶部或猜测其他楼层。
  void _applyMissingBookmarkFallback(ReadingAnchorResolution restored) {
    final bookmarkNotice = _progressNotice;
    setState(() {
      _applyRestoredFields(restored, _messages!);
      _progressNotice = _bookmarkFallbackNotice(bookmarkNotice, restored);
    });
    _applyInitialPosition(restored: restored);
  }

  /// 首次展示数据后的定位：续读、显式最新或深链楼层只执行一次。
  void _applyInitialPosition({ReadingAnchorResolution? restored}) {
    if (restored != null) {
      _restoreAnchor((index: restored.floor, alignment: restored.alignment));
      return;
    }
    if (widget.latest && !_latestRouteJumped) {
      _latestRouteJumped = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _jumpToLatest();
      });
      return;
    }
    if (widget.focusFloor != null) {
      _jumpToFocusFloor(_totalCount);
      _progressForceSave = true;
      _scheduleReadingProgressSave(force: true);
      return;
    }
    // 没有旧记录（或显式重新进入）时，首次展示的位置就是本次阅读位置；
    // 等首帧挂载/滚动完成后落一次，使“最近读过”能反映真实打开过的聊天。
    _progressForceSave = true;
    _scheduleReadingProgressSave(force: true);
  }

  // ---- Issue #7 第二阶段：本地只读书签 ----

  Future<void> _ensureBookmarks(StRepository repo) {
    if (identical(_bookmarksRepo, repo) && _bookmarksHydration != null) {
      return _bookmarksHydration!;
    }
    _bookmarksRepo = repo;
    final seq = ++_bookmarksLoadSeq;
    final future = _loadBookmarksFor(repo, seq);
    _bookmarksHydration = future;
    return future;
  }

  Future<void> _loadBookmarksFor(StRepository repo, int seq) async {
    List<FloorBookmark> rows;
    try {
      rows = await repo.listBookmarks(avatar: widget.avatar);
    } on Object {
      rows = const <FloorBookmark>[];
    }
    if (!mounted ||
        seq != _bookmarksLoadSeq ||
        !_isCurrentRepo(repo) ||
        !identical(_bookmarksRepo, repo) ||
        !identical(ref.read(repositoryProvider), repo)) {
      return;
    }
    setState(() {
      _bookmarks
        ..clear()
        ..addAll(rows);
    });
  }

  Future<void> _reloadBookmarks(StRepository repo) {
    _bookmarksRepo = repo;
    final seq = ++_bookmarksLoadSeq;
    final future = _loadBookmarksFor(repo, seq);
    _bookmarksHydration = future;
    return future;
  }

  FloorBookmark? _bookmarkForMessage(ChatMessage msg) {
    final chat = normalizeChatName(widget.chat);
    for (final b in _bookmarks) {
      if (b.chat == chat &&
          b.sendDate == msg.sendDate &&
          b.isUser == msg.isUser) {
        return b;
      }
    }
    return null;
  }

  bool _tryApplyRouteBookmark(List<ChatMessage> msgs) {
    if (widget.focusBookmarkId == null) return false;
    if (_routeBookmarkApplied) return true;
    if (!_routeBookmarkLoaded) return false;
    if (!mounted) return false;
    final b = _routeBookmark;
    if (b == null ||
        b.avatar != widget.avatar ||
        b.chat != normalizeChatName(widget.chat)) {
      if (!_routeBookmarkNoticeShown) {
        _routeBookmarkNoticeShown = true;
        setState(() => _progressNotice = '书签不存在或不属于当前账号');
      }
      return false;
    }
    final res = resolveFloorBookmark(b, msgs);
    if (res.floor == null) {
      if (!_routeBookmarkNoticeShown) {
        _routeBookmarkNoticeShown = true;
        setState(() => _progressNotice = res.notice ?? '原楼已变化或无法确认，书签未跳转');
      }
      return false;
    }
    _routeBookmarkApplied = true;
    _restoreApplied = true;
    _bookmarkNavigationPending = true;
    _bookmarkNavigationBookmark = b;
    final index = res.floor!;
    final m = msgs[index];
    setState(() {
      final viewed = res.viewedSwipe;
      if (viewed != null) {
        _swipeView[m.index] = viewed;
      } else {
        // 书签指向服务器当前候选（或旧只读候选已失效）时，清除本页此前
        // 留下的只读覆盖，避免明确的书签跳转仍显示另一个候选。
        _swipeView.remove(m.index);
      }
      _focusIndex = m.index;
      _progressNotice = res.notice;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_itemScroll.isAttached) {
        _clearBookmarkNavigation();
        return;
      }
      unawaited(
        _itemScroll
            .scrollTo(
              index: index,
              duration: const Duration(milliseconds: 300),
              alignment: 0.1,
            )
            .whenComplete(() {
              if (mounted && identical(_bookmarkNavigationBookmark, b)) {
                _clearBookmarkNavigation();
              }
            }),
      );
    });
    _progressForceSave = true;
    _scheduleReadingProgressSave(force: true);
    return true;
  }

  Future<void> _openBookmarks() async {
    final session = ref.read(sessionProvider);
    final repo = ref.read(repositoryProvider);
    if (repo == null || !_isCurrentSession(session)) return;
    // 书签可能在其他阅读器/路由中被移除；每次打开列表都从本地库重读。
    await _reloadBookmarks(repo);
    if (!mounted || !_isCurrentSession(session) || !_isCurrentRepo(repo)) {
      return;
    }
    if (_isWindowed) {
      final full = await _ensureFullMessages(repo);
      if (full == null || !mounted || !_isCurrentSession(session)) return;
      if (!_isCurrentRepo(repo)) return;
    }
    final currentChat = normalizeChatName(widget.chat);
    final msgs = _messages;
    final rows = List<FloorBookmark>.of(_bookmarks);
    final action =
        await showModalBottomSheet<({FloorBookmark bookmark, bool remove})>(
          context: context,
          isScrollControlled: true,
          builder: (ctx) => ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ListTile(
                    dense: true,
                    leading: Icon(Icons.bookmarks_outlined),
                    title: Text('书签'),
                  ),
                  if (rows.isEmpty)
                    const Padding(
                      key: ValueKey('bookmarks-empty'),
                      padding: EdgeInsets.fromLTRB(24, 16, 24, 28),
                      child: Text('还没有书签。长按正文楼层可加入书签。'),
                    )
                  else
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final b in rows)
                            ListTile(
                              key: ValueKey('bookmark-row-${b.id}'),
                              title: Text(
                                b.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                [
                                  _bookmarkStatusLabel(b, currentChat, msgs),
                                  if (b.chat != currentChat) '聊天 ${b.chat}',
                                  '更新于 ${formatDateTime(b.updatedAt)}',
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => Navigator.pop(ctx, (
                                bookmark: b,
                                remove: false,
                              )),
                              trailing: IconButton(
                                tooltip: '移除书签',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => Navigator.pop(ctx, (
                                  bookmark: b,
                                  remove: true,
                                )),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
    if (action == null || !mounted || !_isCurrentSession(session)) return;
    if (!_isCurrentRepo(repo)) return;
    if (action.remove) {
      await _removeBookmark(action.bookmark, session: session, repo: repo);
      return;
    }
    await _openBookmark(action.bookmark, session, repo);
  }

  String _bookmarkStatusLabel(
    FloorBookmark b,
    String currentChat,
    List<ChatMessage>? msgs,
  ) {
    if (b.chat == currentChat && msgs != null) {
      final r = resolveFloorBookmark(b, msgs);
      if (r.floor == null) return '原楼已变化，无法定位';
      if (r.exact) return '第 ${r.floor! + 1} 楼 · 原位置';
      return '第 ${r.floor! + 1} 楼 · 内容已更新';
    }
    return '来自聊天 ${b.chat}';
  }

  Future<void> _openBookmark(
    FloorBookmark b,
    SessionState session,
    StRepository repo,
  ) async {
    if (b.chat == normalizeChatName(widget.chat)) {
      if (_isWindowed) {
        final full = await _ensureFullMessages(repo);
        if (full == null || !mounted || !_isCurrentSession(session)) return;
        if (!_isCurrentRepo(repo)) return;
      }
      final msgs = _messages;
      if (msgs == null || !mounted) return;
      final res = resolveFloorBookmark(b, msgs);
      if (res.floor == null) {
        setState(() => _progressNotice = res.notice ?? '原楼已变化或无法确认，书签未跳转');
        return;
      }
      final index = res.floor!;
      final m = msgs[index];
      // 用户已通过书签明确导航；晚到的旧续读记录不得再接管初始位置。
      _restoreApplied = true;
      setState(() {
        final viewed = res.viewedSwipe;
        if (viewed != null) {
          _swipeView[m.index] = viewed;
        } else {
          _swipeView.remove(m.index);
        }
        _focusIndex = m.index;
        _progressNotice = res.notice;
        _searchOpen = false;
        _search.clear();
        _clearSearchMemo();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!_itemScroll.isAttached) {
          _clearBookmarkNavigation();
          return;
        }
        unawaited(
          _itemScroll
              .scrollTo(
                index: index,
                duration: const Duration(milliseconds: 300),
                alignment: 0.1,
              )
              .whenComplete(() {
                if (mounted && identical(_bookmarkNavigationBookmark, b)) {
                  _clearBookmarkNavigation();
                }
              }),
        );
      });
      _bookmarkNavigationPending = true;
      _bookmarkNavigationBookmark = b;
      _progressForceSave = true;
      _scheduleReadingProgressSave(force: true);
      return;
    }
    if (b.id == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          avatar: b.avatar,
          chat: b.chat,
          focusBookmarkId: b.id,
          key: ValueKey('bookmark|${b.id}|${b.updatedAt}'),
        ),
      ),
    );
  }

  Future<void> _removeBookmark(
    FloorBookmark b, {
    required SessionState session,
    required StRepository repo,
  }) async {
    if (b.id == null) return;
    try {
      await repo.deleteBookmark(b.id!);
      if (!mounted || !_isCurrentSession(session) || !_isCurrentRepo(repo)) {
        return;
      }
      await _reloadBookmarks(repo);
      if (!mounted || !_isCurrentSession(session) || !_isCurrentRepo(repo)) {
        return;
      }
      ref.invalidate(characterBookmarksProvider(widget.avatar));
      _showSnack('已移除书签');
    } on Object {
      if (mounted && _isCurrentSession(session) && _isCurrentRepo(repo)) {
        _showSnack('移除书签失败，请重试');
      }
    }
  }

  Future<String?> _promptBookmarkName(int index, ChatMessage msg) {
    final who = msg.name.isEmpty ? (msg.isUser ? '用户' : '角色') : msg.name;
    return showDialog<String>(
      context: context,
      builder: (_) => _BookmarkNameDialog(subtitle: '第 ${index + 1} 楼 · $who'),
    );
  }

  ({StRepository repo, ReadingProgress progress})? _captureReadingProgress() {
    final repo = _progressRepo;
    final msgs = _messages;
    if (repo == null || msgs == null || msgs.isEmpty) return null;
    final anchor = _visibleTopAnchor();
    if (anchor == null) return null;
    final m = _messageAt(anchor.index);
    if (m == null) return null;
    // 只有完整快照才能证明原楼 send_date 全局唯一；窗口化列表只按附近位置
    // 保存（stableIdentity=false），不把局部唯一冒充全局稳定身份。
    final full = _windowStart == 0 && msgs.length == _totalCount;
    final localIndex = anchor.index - _windowStart;
    final stable =
        full &&
        localIndex >= 0 &&
        localIndex < msgs.length &&
        isStableReadingIdentity(msgs, localIndex);
    final maxSwipe = swipeTexts(m).length - 1;
    var shown = _swipeView[m.index] ?? initialSwipeIndex(m);
    if (shown < 0 || shown > maxSwipe) {
      shown = initialSwipeIndex(m).clamp(0, maxSwipe).toInt();
    }
    return (
      repo: repo,
      progress: ReadingProgress(
        baseUrl: repo.baseUrl,
        account: repo.account,
        avatar: widget.avatar,
        chat: normalizeChatName(widget.chat),
        floorIndex: anchor.index,
        sendDate: m.sendDate,
        isUser: m.isUser,
        swipeId: m.swipeId,
        contentVersion: contentVersion(
          mes: m.mes,
          name: m.name,
          type: m.extraType,
        ),
        viewedSwipe: shown,
        viewedContentVersion: contentVersion(
          mes: swipeText(m, shown),
          name: m.name,
          type: m.extraType,
        ),
        stableIdentity: stable,
        anchorFraction: anchor.alignment.clamp(0.0, 1.0),
        totalFloors: _totalCount,
        fetchedAt: _fetchedAt,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// 防抖保存：滚动期间只重置定时器，停顿 600ms 后才写一次 SQLite。
  void _scheduleReadingProgressSave({bool force = false}) {
    if (force) _progressForceSave = true;
    if (!_progressHydrated ||
        _progressRepo == null ||
        _messages == null ||
        _messages!.isEmpty) {
      return;
    }
    // 初始恢复/后台快照刷新不是用户主动改变阅读位置，不覆盖原记录；
    // 用户真实拖动、切换候选、跳楼或显式选择最新后才开始记录。
    if (!_userScrolled && !_progressForceSave) return;
    _progressDirty = true;
    _progressCaptureRetries = 0;
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(milliseconds: 600), () {
      _progressTimer = null;
      _writeReadingProgressNow();
    });
  }

  void _writeReadingProgressNow() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!_progressDirty) return;
    final captured = _captureReadingProgress();
    if (captured == null) {
      // 首帧尚未挂载、或可视化列表正在重建时，不能先清掉待保存标记；
      // 否则首次打开聊天会一直缺少“最近阅读”。短暂重试，离页仍会 flush。
      if (mounted && _progressDirty && _progressCaptureRetries < 20) {
        _progressCaptureRetries++;
        _progressTimer = Timer(const Duration(milliseconds: 150), () {
          _progressTimer = null;
          _writeReadingProgressNow();
        });
      }
      return;
    }
    _progressDirty = false;
    _progressForceSave = false;
    _progressCaptureRetries = 0;
    unawaited(_persistReadingProgress(captured.repo, captured.progress));
  }

  /// 离页、被新路由盖住、进后台或销毁时立即写回未到期记录。
  void _flushReadingProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!_progressDirty) return;
    final captured = _captureReadingProgress();
    if (captured == null) return;
    _progressDirty = false;
    _progressForceSave = false;
    _progressCaptureRetries = 0;
    unawaited(_persistReadingProgress(captured.repo, captured.progress));
  }

  Future<void> _persistReadingProgress(
    StRepository repo,
    ReadingProgress progress,
  ) async {
    try {
      await repo.saveReadingProgress(progress);
      // dispose 时离页落盘仍在异步进行；保存完成后即使页面已卸载，
      // 也要让仍挂载的对话页刷新最近阅读，不能要求用户手动刷新。
      _providerContainer.invalidate(recentReadingProgressProvider);
    } on Object {
      // 续读记录是本地派生缓存；写入失败不影响阅读与服务器聊天。
    }
  }

  /// 绑定/切换同步协调器。只在 build 或生命周期回调中调用；
  /// 切换账号时立刻丢弃上一个仓库的展示数据，避免短暂串号。
  void _bindCoordinator(SyncCoordinator? next) {
    final old = _coordinator;
    if (identical(old, next)) return;
    // 先以旧仓库、旧消息与旧 swipe 视图落盘，再重置新账号作用域。
    _flushReadingProgress();
    _progressTimer?.cancel();
    _progressTimer = null;
    _progressDirty = false;
    _progressForceSave = false;
    _progressCaptureRetries = 0;
    _progressRepo = null;
    _progressHydration = null;
    _savedProgress = null;
    _progressHydrated = false;
    _restoreApplied = false;
    _latestRouteJumped = false;
    _latestAppliedInSync = false;
    _progressNotice = null;
    _hasNewerAfterRestore = false;
    _bookmarks.clear();
    _bookmarksRepo = null;
    _bookmarksHydration = null;
    _bookmarksLoadSeq++;
    _routeBookmark = null;
    _routeBookmarkLoaded = false;
    _routeBookmarkApplied = false;
    _routeBookmarkNoticeShown = false;
    final oldSub = _syncSub;
    _syncSub = null;
    if (oldSub != null) unawaited(oldSub.cancel());
    final oldOnlineSub = _onlineSub;
    _onlineSub = null;
    if (oldOnlineSub != null) unawaited(oldOnlineSub.cancel());
    old?.detachReader(_target);
    _coordinator = next;
    _online = next?.isOnline ?? true;
    _windowGeneration++;
    // 先把旧账号/旧协调器尚未落盘的渲染结果写回旧仓库，再清空内存。
    _flushPendingRenderCache(repo: _renderRepo, chatKey: _renderCacheChatKey);
    _renderRepo = null;
    _renderHydration = null;
    _persistedRenderCacheEntries = 0;
    _messages = null;
    _depthByIndex = const {};
    _invalidateRenderJobs();
    _renderCache.clear();
    _tileCache.clear();
    _requestCache.clear();
    _fetchedAt = 0;
    _fromCache = false;
    _error = null;
    _loadingFresh = next != null;
    _windowStart = 0;
    _totalCount = 0;
    _hasOlder = false;
    _loadingOlder = false;
    _windowFailed = false;
    _olderLoadScheduled = false;
    _userScrolled = false;
    _olderPrefetchCount = 0;
    _olderPrefetchTriggerFloor = null;
    _olderPrefetchFromStart = null;
    _searchOpen = false;
    _search.clear();
    _clearSearchMemo();
    _focusIndex = null;
    _floorJumped = false;
    _focusAppliedInSync = false;
    _explicitTargetAbandoned = false;
    _swipeView.clear();
    _pending = null;
    _sendStatus = '';
    _sending = false;
    _unconfirmedText = null;
    _newContentCount = 0;
    // 沉浸阅读与输入焦点属于当前账号的阅读现场；切账号/退出后不得把旧账号
    // 的沉浸状态和键盘焦点带给下一个账号，也不得在新正文回来时突然隐藏头部。
    _immersive = false;
    _immersiveComposer = false;
    _inputFocus.unfocus();
    // 切换账号/协调器会重置输入与草稿状态；先把仍在防抖期或尚未落库的
    // 旧草稿写回原仓库，避免刚输入的内容丢失或已清空的草稿下次复活。
    final oldRepo = _repoRef;
    if (oldRepo != null &&
        (_draftLoaded || _draftEditedWhileLoading || _input.text.isNotEmpty)) {
      unawaited(_persistDraft(_input.text, repo: oldRepo));
    }
    _draftTimer?.cancel();
    _draftTimer = null;
    _draftLoaded = false;
    _repoRef = null;
    _draftSeenText = '';
    if (_input.text.isNotEmpty) _input.clear();
    _draftEditedWhileLoading = false;
    if (next == null) return;
    _syncSub = next.events.listen((event) {
      if (!identical(_coordinator, next)) return;
      _onSyncEvent(event);
    });
    _onlineSub = next.onlineChanges.listen((online) {
      if (!mounted || !identical(_coordinator, next)) return;
      setState(() {
        _online = online;
        if (!online) _loadingFresh = false;
      });
    });
    // 电脑页或通知入口可能已在同一协调器中登记了待定任务；进入该聊天的
    // 阅读器必须从协调器恢复占用状态，否则会用空 _pending 放行重复发送。
    final existingPending = next.pendingFor(_target);
    if (existingPending != null &&
        existingPending.state != PendingRequestState.acknowledged) {
      _pending = existingPending;
      _sendStatus = describePendingRequest(existingPending);
    }
    scheduleMicrotask(_loadDraft);
    final repo = ref.read(repositoryProvider);
    _renderRepo = repo;
    final hydration = _ensureRenderCacheHydrated(repo);
    final progressHydration = repo == null
        ? Future<void>.value()
        : _ensureReadingProgress(repo);
    if (repo != null) unawaited(_ensureBookmarks(repo));
    if (repo != null) unawaited(_loadCache(repo));
    if (!_covered) {
      // 首次挂接同步协调器前先恢复本聊天的持久渲染缓存，确保首帧就能命中，
      // 不会先按未命中渲染一遍再被迟到结果覆盖。
      unawaited(
        Future.wait<void>([hydration, progressHydration]).whenComplete(() {
          if (!mounted || !identical(_coordinator, next) || _covered) return;
          next.attachReader(_target);
        }),
      );
    }
  }

  /// 先展示本地缓存；协调器随后推送的新快照会无缝替换，不打断滚动。
  Future<void> _loadCache(StRepository repo) async {
    await _ensureReadingProgress(repo);
    final hydration = _ensureRenderCacheHydrated(repo);
    MessageWindow? cached;
    try {
      final saved = _savedProgress;
      if (saved != null || widget.focusBookmarkId != null) {
        // 有续读记录时先读完整本地快照以校验原楼全局唯一身份与候选版本；
        // 只读本地缓存，不发网络请求，也不改变服务器聊天。
        final full = await repo.cachedChat(widget.avatar, widget.chat);
        if (full != null) {
          cached = MessageWindow(
            messages: full.messages,
            fetchedAt: full.fetchedAt,
            hasMore: false,
            oldestIndex: full.messages.isEmpty
                ? null
                : full.messages.first.index,
            totalCount: full.messages.length,
          );
        }
      } else {
        cached = await repo.cachedChatWindow(
          widget.avatar,
          widget.chat,
          limit: _cachePageSize,
        );
      }
    } on Object {
      cached = null;
    }
    await hydration;
    if (!mounted ||
        !identical(ref.read(repositoryProvider), repo) ||
        !identical(_progressRepo, repo) ||
        _messages != null) {
      return;
    }
    if (cached == null) return;
    final window = cached;
    final start = window.messages.isEmpty
        ? 0
        : (window.oldestIndex ?? window.totalCount - window.messages.length);
    ReadingAnchorResolution? restored;
    final saved = _savedProgress;
    final bookmarkRoute = widget.focusBookmarkId != null;
    if (!bookmarkRoute &&
        saved != null &&
        !_restoreApplied &&
        window.messages.isNotEmpty) {
      restored = resolveReadingProgress(saved, window.messages);
      _restoreApplied = true;
    }
    setState(() {
      _messages = window.messages;
      _depthByIndex = _computeDepths(window.messages);
      _requestCache.clear();
      _fetchedAt = window.fetchedAt;
      _fromCache = true;
      _error = null;
      _windowStart = start;
      _totalCount = window.totalCount;
      _hasOlder = window.hasMore;
      _loadingOlder = false;
      _windowFailed = false;
      _olderLoadScheduled = false;
      _userScrolled = false;
      _hasNewerAfterRestore = false;
      _progressNotice = null;
      if (restored != null) _applyRestoredFields(restored, window.messages);
    });
    if (bookmarkRoute) {
      if (_tryApplyRouteBookmark(window.messages)) return;
      if (saved != null && !_restoreApplied && window.messages.isNotEmpty) {
        _restoreApplied = true;
        _applyMissingBookmarkFallback(
          resolveReadingProgress(saved, window.messages),
        );
      }
      return;
    }
    if (restored != null) {
      _applyInitialPosition(restored: restored);
      return;
    }
    final floor = widget.focusFloor;
    if (floor != null && !_floorJumped && floor >= 0 && floor < _windowStart) {
      // 深链目标在缓存窗口之外：先补齐全量缓存，再跳转并高亮。
      await _ensureFullMessages(repo);
      if (!mounted) return;
    }
    if (_windowStart == 0 || floor == null || floor >= _windowStart) {
      _applyInitialPosition();
    }
  }

  void _onSyncEvent(SyncEvent event) {
    if (!mounted || event.target != _target) return;
    if (event is SyncSnapshotStartEvent) {
      // 只有用户主动刷新或首次加载时展示进度条；后台推送的增量更新静默进行。
      if (!_loadingFresh && _messages == null) {
        setState(() => _loadingFresh = true);
      }
      return;
    }
    if (event is SyncSnapshotEvent) {
      final msgs = event.messages;
      final old = _messages;
      final oldStart = _windowStart;
      final appended = old == null
          ? 0
          : _appendedFloorCount(old, msgs, oldStart);
      // 全量替换（编辑、删除、迟到图片或追加）都会保持当前可见真实楼层：
      // 主动阅读历史时新楼/图/编辑不得把读者强行拉到底。
      // 本次事件结束时会重置 _userScrolled；先保存用户已主动滚动的意图，
      // 让同一份迟到快照的显式跳转分支也不能把读者拉回入口目标。
      final wasUserScrolled = _userScrolled || _explicitTargetAbandoned;
      final explicitAnchor = !wasUserScrolled
          ? _explicitRouteAnchor(msgs)
          : null;
      final bookmarkTargetLost =
          _bookmarkNavigationPending &&
          _bookmarkNavigationBookmark != null &&
          !_userScrolled &&
          explicitAnchor == null;
      final anchor =
          explicitAnchor ?? (old != null ? _visibleTopAnchor() : null);
      final nextSwipeView = remapSwipeViews(
        oldMessages: old ?? const <ChatMessage>[],
        newMessages: msgs,
        views: _swipeView,
      );
      ReadingAnchorResolution? restored;
      final saved = _savedProgress;
      final bookmarkRoute = widget.focusBookmarkId != null;
      if (!bookmarkRoute && saved != null && !_restoreApplied) {
        _restoreApplied = true;
        if (msgs.isNotEmpty) {
          restored = resolveReadingProgress(saved, msgs);
        }
      }
      final sameDepthLayout = old != null && _sameDepthLayout(old, msgs);
      setState(() {
        _windowGeneration++;
        _messages = msgs;
        _clearSearchMemo();
        // 快速滚动的未变化楼层仍可复用请求与 key；只丢弃已消失或正文请求
        // 输入变化的条目，避免旧载体在长列表中无限滞留。
        _requestCache.removeWhere(
          (index, entry) =>
              index < 0 ||
              index >= msgs.length ||
              !_sameRequestMessage(entry.message, msgs[index]),
        );
        _windowStart = 0;
        _totalCount = msgs.length;
        _hasOlder = false;
        _loadingOlder = false;
        _windowFailed = false;
        _olderLoadScheduled = false;
        _userScrolled = false;
        if (!sameDepthLayout) _depthByIndex = _computeDepths(msgs);
        _fetchedAt = event.fetchedAt;
        _fromCache = false;
        _error = null;
        _loadingFresh = false;
        if (bookmarkTargetLost) {
          _clearBookmarkNavigation();
          _progressNotice = '原楼已变化或无法确认，书签未跳转';
        }
        if (appended > 0) _newContentCount += appended;
        if (event.removedIndexes.isNotEmpty) _focusIndex = null;
        _swipeView
          ..clear()
          ..addAll(nextSwipeView);
        if (restored != null) _applyRestoredFields(restored, msgs);
      });
      if (restored != null) {
        _applyInitialPosition(restored: restored);
        return;
      }
      // 书签跳转只执行一次；找不到原楼时回退同账号本聊天的旧续读位置
      // 并保留提示，绝不拿其他楼冒充书签目标。
      if (bookmarkRoute && !_routeBookmarkApplied) {
        if (!_tryApplyRouteBookmark(msgs)) {
          if (saved != null && !_restoreApplied && msgs.isNotEmpty) {
            _restoreApplied = true;
            _applyMissingBookmarkFallback(resolveReadingProgress(saved, msgs));
            return;
          }
          if (anchor != null) _restoreAnchor(anchor);
          return;
        }
        // 有效书签已接管初始位置；本次快照不再落入“最新回复/楼层深链”
        // 或旧续读的后续分支，避免相互覆盖。
        return;
      }
      // 显式“最新回复”/深链楼层优先于旧位置；即使首屏先展示了本地缓存，
      // 第一份在线快照也必须落回显式目标，不能被缓存锚点拉走。
      if (widget.latest && !_restoreApplied && !_latestAppliedInSync) {
        _latestAppliedInSync = true;
        if (!wasUserScrolled) {
          _jumpToLatest();
          return;
        }
      }
      if (widget.focusFloor != null &&
          !_restoreApplied &&
          !_focusAppliedInSync) {
        _focusAppliedInSync = true;
        if (!wasUserScrolled) {
          _floorJumped = false;
          _jumpToFocusFloor(msgs.length);
          return;
        }
        _floorJumped = true;
      }
      if (anchor != null) _restoreAnchor(anchor);
      _jumpToFocusFloor(msgs.length);
      if (old == null) _applyInitialPosition();
      return;
    }
    if (event is SyncSnapshotErrorEvent) {
      setState(() {
        _error = event.error;
        _loadingFresh = false;
      });
      return;
    }
    if (event is SyncObserveEvent) {
      final latest = event.observe;
      if (latest != null) _observe = latest;
      final err = event.error;
      if (err != null) {
        setState(() {
          _error = err;
          _loadingFresh = false;
        });
      }
      return;
    }
    if (event is SyncPendingEvent) {
      _applyPending(event.pending);
    }
  }

  /// 仅在聊天尾部确有追加时返回新增楼层数；编辑、删除、swipe 变化不提示。
  static int _appendedFloorCount(
    List<ChatMessage> old,
    List<ChatMessage> next,
    int oldStart,
  ) {
    if (old.isEmpty) return 0;
    final oldEnd = oldStart + old.length;
    if (oldEnd <= 0 || next.length <= oldEnd) return 0;
    final boundary = old.last;
    final candidate = next[oldEnd - 1];
    if (candidate.index != boundary.index ||
        candidate.sendDate != boundary.sendDate ||
        candidate.isUser != boundary.isUser ||
        candidate.name != boundary.name) {
      return 0;
    }
    return next.length - oldEnd;
  }

  /// 跳到底部查看累计的新内容；只响应用户点击，不在同步更新时打断历史阅读。
  void _jumpToLatest() {
    final msgs = _messages;
    if (msgs == null || _totalCount <= 0) return;
    _clearBookmarkNavigation();
    setState(() {
      _newContentCount = 0;
      _hasNewerAfterRestore = false;
      _progressNotice = null;
    });
    _progressForceSave = true;
    if (!_itemScroll.isAttached) {
      _scheduleReadingProgressSave(force: true);
      return;
    }
    _itemScroll.scrollTo(
      index: _totalCount - 1,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      alignment: 0,
    );
    _scheduleReadingProgressSave(force: true);
  }

  /// 向上滚动触发：从同一快照读取紧邻当前窗口的更早一页并前插。
  /// 迟到旧页（切账号、删除/替换快照期间）一律丢弃，不混入新状态。
  Future<void> _loadOlder({bool retry = false}) async {
    final repo = ref.read(repositoryProvider);
    if (!mounted || repo == null) return;
    if (_messages == null ||
        _windowStart <= 0 ||
        !_hasOlder ||
        _loadingOlder ||
        (_windowFailed && !retry)) {
      return;
    }
    final start = _windowStart;
    final generation = _windowGeneration;
    setState(() {
      _loadingOlder = true;
      _windowFailed = false;
    });
    MessageWindow? page;
    try {
      page = await repo.cachedChatWindow(
        widget.avatar,
        widget.chat,
        beforeIndex: start,
        limit: _cachePageSize,
      );
    } on Object {
      page = null;
    }
    if (!mounted ||
        !_isCurrentRepo(repo) ||
        generation != _windowGeneration ||
        _messages == null) {
      return;
    }
    if (page == null ||
        page.messages.isEmpty ||
        page.fetchedAt != _fetchedAt ||
        page.totalCount != _totalCount ||
        page.messages.last.index != start - 1) {
      setState(() {
        _loadingOlder = false;
        _windowFailed = true;
      });
      return;
    }
    final merged = [...page.messages, ..._messages!];
    // 加载期间用户可能继续滚动：按完成时的可见真实楼层恢复，而不是按
    // 发起请求时的旧位置把读者拉回去。
    final anchor = _visibleTopAnchor();
    setState(() {
      _messages = merged;
      _windowStart = page!.messages.first.index;
      _totalCount = page.totalCount;
      _hasOlder = page.hasMore;
      _loadingOlder = false;
      _windowFailed = false;
      _depthByIndex = _computeDepths(merged);
      _retainRequestsFor(merged);
    });
    _restoreAnchor(anchor, minIndex: _windowStart);
  }

  /// 搜索、导出、楼层操作和旧楼深链需要完整缓存时一次性补全。
  /// 保持当前可见楼锚点；若快照已被同步更新则放弃旧视图等待新快照。
  Future<List<ChatMessage>?> _ensureFullMessages(StRepository repo) async {
    final current = _messages;
    if (current == null) return null;
    if (!_isWindowed) return current;
    final generation = _windowGeneration;
    ({List<ChatMessage> messages, int fetchedAt})? full;
    try {
      full = await repo.cachedChat(widget.avatar, widget.chat);
    } on Object {
      full = null;
    }
    if (!mounted ||
        !_isCurrentRepo(repo) ||
        generation != _windowGeneration ||
        _messages == null) {
      return null;
    }
    final data = full;
    if (data == null || data.fetchedAt != _fetchedAt) {
      _showSnack('本地缓存已更新，请重试');
      return null;
    }
    final messages = data.messages;
    final anchor = _visibleTopAnchor();
    setState(() {
      _windowGeneration++;
      _messages = messages;
      // 补全缓存是在同一快照前插更早楼层，已加载窗口的正文请求输入未变；
      // 保留仍存在的缓存条目，避免读者在长按/搜索/导出返回时重算。
      _retainRequestsFor(messages);
      _windowStart = 0;
      _totalCount = messages.length;
      _hasOlder = false;
      _loadingOlder = false;
      _windowFailed = false;
      _olderLoadScheduled = false;
      _depthByIndex = _computeDepths(messages);
      _fetchedAt = data.fetchedAt;
    });
    if (anchor != null) _restoreAnchor(anchor);
    return messages;
  }

  Future<void> _openSearch() async {
    if (_searchOpen) {
      setState(() {
        _searchOpen = false;
        _search.clear();
        _clearSearchMemo();
      });
      return;
    }
    if (_isWindowed) {
      final repo = ref.read(repositoryProvider);
      if (repo == null) return;
      final full = await _ensureFullMessages(repo);
      if (full == null || !mounted) return;
    }
    setState(() {
      _searchOpen = true;
      _clearSearchMemo();
    });
  }

  /// 按 1-based 楼层号跳转。窗口化阅读先一次性补齐完整快照（与搜索、
  /// 导出、楼层操作一致，并保持当前阅读锚点），再校验目标是否仍然存在。
  Future<void> _openJumpToFloor() async {
    if (_jumpToFloorDialogOpen) return;
    final session = ref.read(sessionProvider);
    final total = _totalCount;
    if (total <= 0 || _messages == null) return;
    final anchor = _visibleTopAnchor();
    final currentFloor = ((anchor?.index ?? _windowStart) + 1).clamp(1, total);
    _jumpToFloorDialogOpen = true;
    // 跳转弹窗停留或补齐完整缓存的等待期间切换账号/注销时，旧账号的
    // 弹窗必须撤销，确认后也不能把旧楼层号施加到新会话的聊天上。
    final revoked = ValueNotifier<bool>(false);
    final sub = ref.listenManual<SessionState>(sessionProvider, (_, next) {
      if (!identical(next, session)) revoked.value = true;
    });
    int? selected;
    try {
      selected = await showDialog<int>(
        context: context,
        builder: (_) => _JumpToFloorDialog(
          total: total,
          currentFloor: currentFloor,
          canJump: () => !revoked.value && _isCurrentSession(session),
          invalidation: revoked,
        ),
      );
    } finally {
      sub.close();
      revoked.dispose();
      if (mounted) {
        setState(() => _jumpToFloorDialogOpen = false);
      } else {
        _jumpToFloorDialogOpen = false;
      }
    }
    if (selected == null || !mounted || !_isCurrentSession(session)) return;
    if (_isWindowed) {
      final repo = ref.read(repositoryProvider);
      if (repo == null) return;
      final full = await _ensureFullMessages(repo);
      if (full == null || !mounted || !_isCurrentSession(session)) return;
    }
    final messages = _messages;
    if (messages == null || !_isCurrentSession(session)) return;
    final index = selected - 1;
    if (index < 0 || index >= messages.length) {
      _showSnack('楼层 $selected 不存在，当前共 ${messages.length} 楼');
      return;
    }
    _jumpToFloor(index);
  }

  Future<void> _openExport() async {
    final session = ref.read(sessionProvider);
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    final full = await _ensureFullMessages(repo);
    if (full == null || !mounted || !_isCurrentSession(session)) return;
    // 导出弹窗打开期间账号或会话变化时，立即撤销弹窗和后续导出动作，
    // 避免旧账号的完整聊天在注销/换号后仍可复制、落盘或分享。
    final revoked = ValueNotifier<bool>(false);
    final sub = ref.listenManual<SessionState>(sessionProvider, (_, next) {
      if (!identical(next, session)) revoked.value = true;
    });
    try {
      await showExportDialog(
        context,
        characterName: _characterName,
        messages: full,
        canExport: () => !revoked.value && _isCurrentSession(session),
        invalidation: revoked,
      );
    } finally {
      sub.close();
      revoked.dispose();
    }
  }

  void _applyPending(PendingRequest? resolved) {
    if (!mounted) return;
    if (resolved == null ||
        resolved.state == PendingRequestState.acknowledged) {
      if (_pending == null) return;
      setState(() {
        _pending = null;
        _sendStatus = '';
      });
      return;
    }
    final old = _pending;
    final changed =
        old == null ||
        old.requestId != resolved.requestId ||
        old.state != resolved.state ||
        old.error != resolved.error ||
        old.job?.state != resolved.job?.state ||
        old.job?.reason != resolved.job?.reason ||
        old.job?.updated != resolved.job?.updated;
    if (!changed) return;
    final acceptedAfterUnconfirmed =
        old != null &&
        old.requestId == resolved.requestId &&
        old.state == PendingRequestState.unconfirmed &&
        resolved.state == PendingRequestState.sent &&
        resolved.job != null;
    final clearConfirmedInput =
        acceptedAfterUnconfirmed &&
        _input.text.isNotEmpty &&
        _input.text == _unconfirmedText;
    setState(() {
      _pending = resolved;
      _sendStatus = describePendingRequest(resolved);
      if (clearConfirmedInput) {
        _input.clear();
        _draftSeenText = '';
      }
    });
    if (clearConfirmedInput) {
      _unconfirmedText = null;
      _draftTimer?.cancel();
      unawaited(_persistDraft(''));
    }
  }

  /// 手动刷新：走同一协调器的 single-flight 请求，并强制重读一次快照。
  Future<void> _refresh({bool manual = false}) async {
    final coordinator = _coordinator;
    if (coordinator == null) return;
    final target = _target;
    if (manual && mounted) {
      setState(() => _loadingFresh = true);
    }
    final result = await coordinator.refreshNow(target, forceSnapshot: true);
    if (!mounted ||
        !identical(_coordinator, coordinator) ||
        target != _target) {
      return;
    }
    // observe 被协调器在已知离线/会话失效时立即结算为 null，不会再发出
    // SyncObserveErrorEvent；不清进度标记会让刷新按钮永久禁用、进度条常驻。
    if (result == null && _loadingFresh) {
      setState(() => _loadingFresh = false);
    }
  }

  /// 通知/深链指定楼层：首次拿到消息后跳一次并高亮；越界就安静忽略。
  void _jumpToFocusFloor(int count) {
    final floor = widget.focusFloor;
    if (_floorJumped || floor == null) return;
    _floorJumped = true;
    if (floor < 0 || floor >= count) return;
    _clearBookmarkNavigation();
    setState(() => _focusIndex = floor);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScroll.isAttached) return;
      _itemScroll.scrollTo(
        index: floor,
        duration: const Duration(milliseconds: 300),
        alignment: 0.1,
      );
    });
    _progressForceSave = true;
    _scheduleReadingProgressSave(force: true);
  }

  // ---- 发送与待定请求（设计稿 §6.2） ----

  bool _guardUnresolvedPending() {
    final active = _pending;
    if (active != null && StRepository.blocksNewRequest(active)) {
      _showSnack('上一条请求还没有确认结果，请先等待或到电脑页核对，不要重复发送');
      setState(() => _sendStatus = describePendingRequest(active));
      return false;
    }
    return true;
  }

  Future<void> _send() async {
    if (_sending) return;
    if (!_guardUnresolvedPending()) return;
    final text = _input.text;
    final invalid = validateSendText(text);
    if (invalid != null) {
      _showSnack(invalid);
      return;
    }
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    _repoRef ??= repo;
    setState(() {
      _sending = true;
      _sendStatus = '正在确认电脑状态…';
    });
    try {
      final observe = await repo.client.remoteObserve(_target);
      if (!_isCurrentRepo(repo)) return;
      final view = describeRemoteStatus(observe);
      if (!view.canSend) {
        setState(
          () => _sendStatus =
              '${view.title}${view.hint.isEmpty ? '' : '：${view.hint}'}',
        );
        return;
      }
      final pending = await repo.sendPending(
        target: _target,
        text: text,
        epoch: observe.epoch,
        serverVersion: observe.serverVersion,
      );
      if (!_isCurrentRepo(repo)) return;
      setState(() {
        _pending = pending;
        _sendStatus = describePendingRequest(pending);
      });
      _coordinator?.trackPending(pending, initialObserve: observe);
      if (pending.state == PendingRequestState.unconfirmed) {
        // 没拿到入队回执不等于失败：保留输入和草稿，等同一 requestId
        // 被电脑确认接单后再清空，避免把可能根本没执行的消息从界面删掉。
        _unconfirmedText = text;
      }
      if (pending.state == PendingRequestState.sent && pending.job != null) {
        _input.clear();
        _draftTimer?.cancel();
        unawaited(_persistDraft(''));
      }
    } on StException catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '发送失败：${e.userMessage}');
      _showSnack(e.userMessage);
    } on Object catch (e) {
      if (!_isCurrentRepo(repo)) return;
      setState(() => _sendStatus = '发送失败：$e');
    } finally {
      if (_isCurrentRepo(repo)) setState(() => _sending = false);
    }
  }

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  // ---- 楼层操作（设计稿 §6.3）：长按楼层 → 编辑 / 删除 / 重 roll ----

  IconData _iconFor(FloorActionKind kind) => switch (kind) {
    FloorActionKind.copy => Icons.copy_outlined,
    FloorActionKind.bookmark => Icons.bookmarks_outlined,
    FloorActionKind.edit => Icons.edit_outlined,
    FloorActionKind.delete => Icons.delete_outline,
    FloorActionKind.roll => Icons.refresh,
    FloorActionKind.tag => Icons.local_offer_outlined,
  };

  String _labelOf(FloorActionKind kind) => switch (kind) {
    FloorActionKind.copy => '复制正文',
    FloorActionKind.bookmark => '书签',
    FloorActionKind.edit => '编辑',
    FloorActionKind.delete => '删除',
    FloorActionKind.roll => '重 roll',
    FloorActionKind.tag => '柏宝绘 tag',
  };

  Future<void> _copyFloorText(ChatMessage msg, SessionState session) async {
    if (!_isCurrentSession(session)) return;
    final shown = _swipeView[msg.index] ?? initialSwipeIndex(msg);
    final text = swipeText(msg, shown);
    if (text.trim().isEmpty) {
      _showSnack('这一楼没有可复制的正文');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!_isCurrentSession(session)) return;
      _showSnack('已复制第 ${msg.index + 1} 楼正文');
    } catch (_) {
      if (!_isCurrentSession(session)) return;
      _showSnack('复制失败，请重试');
    }
  }

  Future<void> _openFloorActions(int index) async {
    // 弹层/确认框可能停留较久：期间不可被切换账号撤走当前会话所代表的
    // 正文或操作目标。所有 await 返回后都要确认仍是同一会话。
    final session = ref.read(sessionProvider);
    final repo = ref.read(repositoryProvider);
    // 等待补全窗口或书签读取期间快照可能前插/删除楼层；先记下长按的原楼，
    // 返回后复核同下标仍是原楼，不能把操作悄悄施加到移位后的相邻楼。
    final original = _messageAt(index);
    if (original == null) return;
    if (repo != null && _isWindowed) {
      final full = await _ensureFullMessages(repo);
      if (full == null || !mounted || !_isCurrentSession(session)) return;
    }
    if (repo != null) {
      await _ensureBookmarks(repo);
      if (!mounted || !_isCurrentSession(session)) return;
      if (!_isCurrentRepo(repo)) return;
    }
    final messages = _messages;
    if (messages == null || index < 0 || index >= messages.length) {
      _showSnack('这一楼已经变了，请重新选择');
      return;
    }
    final msg = messages[index];
    if (msg.index != original.index ||
        msg.sendDate != original.sendDate ||
        msg.isUser != original.isUser ||
        msg.swipeId != original.swipeId ||
        msg.mes != original.mes ||
        msg.name != original.name ||
        msg.extraType != original.extraType) {
      _showSnack('这一楼已经变了，请重新选择');
      return;
    }
    final shownSwipe = _swipeView[msg.index] ?? initialSwipeIndex(msg);
    final options = availableFloorActions(
      messages,
      index,
      observe: _observe,
      viewedSwipe: shownSwipe,
      isBookmarked: _bookmarkForMessage(msg) != null,
      includeBookmark: true,
    );
    if (options.isEmpty) {
      _showSnack('这一楼不能操作（缺少时间戳、重复或被系统隐藏）');
      return;
    }
    final selectedRef = floorRef(snapshotRows(messages), index);
    if (selectedRef == null) return;
    final who = msg.name.isEmpty ? (msg.isUser ? '用户' : '角色') : msg.name;
    final kind = await showModalBottomSheet<FloorActionKind>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  dense: true,
                  title: Text(
                    '第 ${index + 1} 楼 · $who',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                for (final o in options)
                  ListTile(
                    leading: Icon(_iconFor(o.kind)),
                    title: Text(o.label),
                    subtitle: o.hint.isEmpty ? null : Text(o.hint),
                    enabled: o.enabled,
                    onTap: o.enabled ? () => Navigator.pop(ctx, o.kind) : null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (kind == null || !mounted || !_isCurrentSession(session)) return;
    if (kind == FloorActionKind.bookmark) {
      if (repo == null) {
        _showSnack('书签需要本地存储，请稍后再试');
        return;
      }
      final latest = _messages;
      if (latest == null ||
          index < 0 ||
          index >= latest.length ||
          !confirmFloorRef(latest, selectedRef, 'bookmark')) {
        _showSnack('这一楼已经变了，请重新选择');
        return;
      }
      if (latest[index].isSystem ||
          findStableFloorIndex(
                latest,
                sendDate: latest[index].sendDate,
                isUser: latest[index].isUser,
              ) !=
              index) {
        _showSnack('原楼时间戳不唯一，无法加入书签');
        return;
      }
      final existing = _bookmarkForMessage(latest[index]);
      if (existing != null) {
        await _removeBookmark(existing, session: session, repo: repo);
        return;
      }
      final label = await _promptBookmarkName(index, latest[index]);
      if (label == null || !mounted || !_isCurrentSession(session)) return;
      if (!_isCurrentRepo(repo)) return;
      final after = _messages;
      if (after == null ||
          index < 0 ||
          index >= after.length ||
          !confirmFloorRef(after, selectedRef, 'bookmark')) {
        _showSnack('这一楼已经变了，请重新选择');
        return;
      }
      if (after[index].isSystem ||
          findStableFloorIndex(
                after,
                sendDate: after[index].sendDate,
                isUser: after[index].isUser,
              ) !=
              index) {
        _showSnack('原楼时间戳不唯一，无法加入书签');
        return;
      }
      final msg2 = after[index];
      final swipes = swipeTexts(msg2);
      final shown = (_swipeView[msg2.index] ?? initialSwipeIndex(msg2)).clamp(
        0,
        swipes.length - 1,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final bookmark = FloorBookmark(
        baseUrl: repo.baseUrl,
        account: repo.account,
        avatar: widget.avatar,
        chat: normalizeChatName(widget.chat),
        floorIndex: index,
        sendDate: msg2.sendDate,
        isUser: msg2.isUser,
        swipeId: msg2.swipeId,
        contentVersion: contentVersion(
          mes: msg2.mes,
          name: msg2.name,
          type: msg2.extraType,
        ),
        viewedSwipe: shown,
        viewedContentVersion: contentVersion(
          mes: swipes[shown],
          name: msg2.name,
          type: msg2.extraType,
        ),
        label: label.trim(),
        createdAt: now,
        updatedAt: now,
      );
      try {
        await repo.saveBookmark(bookmark);
        if (!mounted || !_isCurrentSession(session) || !_isCurrentRepo(repo)) {
          return;
        }
        await _reloadBookmarks(repo);
        if (!mounted || !_isCurrentSession(session) || !_isCurrentRepo(repo)) {
          return;
        }
        ref.invalidate(characterBookmarksProvider(widget.avatar));
        _showSnack('已加入书签');
      } on Object {
        if (mounted && _isCurrentSession(session) && _isCurrentRepo(repo)) {
          _showSnack('加入书签失败，请重试');
        }
      }
      return;
    }
    if (kind != FloorActionKind.copy &&
        _isViewingReadOnlySwipe(_messages ?? messages, index)) {
      _showSnack(readOnlySwipeHint);
      return;
    }
    if (kind == FloorActionKind.copy) {
      // 弹层打开期间自动同步可能已改写、替换或删除了这一楼。复制只允许
      // 使用当前快照里仍与选中 ref 一致的正文，不能把菜单创建时捕获的
      // 旧正文（甚至已不存在的楼层）写入剪贴板，也不需要发远端请求。
      final latest = _messages;
      if (latest == null ||
          index < 0 ||
          index >= latest.length ||
          !confirmFloorRef(latest, selectedRef, 'copy')) {
        _showSnack('这一楼已经变了，请重新选择');
        return;
      }
      await _copyFloorText(latest[index], session);
      return;
    }
    if (kind == FloorActionKind.tag) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('柏宝绘手动 tag'),
          content: Text(
            '只为第 ${index + 1} 楼当前回复生成 tag，不自动出图。\n'
            '请先在电脑关闭柏宝绘「自动生成 tag」和「自动生成图片」。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认生成'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || !_isCurrentSession(session)) return;
      await _runFloorAction(kind, selectedRef, session: session);
      return;
    }
    if (kind == FloorActionKind.edit) {
      final revoked = ValueNotifier<bool>(false);
      final sessionSub = ref.listenManual<SessionState>(sessionProvider, (
        previous,
        next,
      ) {
        if (!identical(next, session)) revoked.value = true;
      });
      try {
        final text = await _promptEdit(
          msg,
          canEdit: () => !revoked.value && _isCurrentSession(session),
          invalidation: revoked,
        );
        if (text == null ||
            revoked.value ||
            !mounted ||
            !_isCurrentSession(session)) {
          return;
        }
        await _runFloorAction(kind, selectedRef, session: session, text: text);
      } finally {
        sessionSub.close();
        revoked.dispose();
      }
    } else {
      final isDelete = kind == FloorActionKind.delete;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isDelete ? '删除这一楼？' : '重新生成最后一楼？'),
          content: Text(
            isDelete ? '删除后不能恢复，电脑处理完会刷新这条聊天。' : '会让电脑重新生成最后一楼的内容。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || !_isCurrentSession(session)) return;
      await _runFloorAction(kind, selectedRef, session: session);
    }
  }

  Future<String?> _promptEdit(
    ChatMessage msg, {
    bool Function()? canEdit,
    Listenable? invalidation,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _EditFloorDialog(
        initialText: msg.mes,
        canEdit: canEdit,
        invalidation: invalidation,
      ),
    );
  }

  Future<void> _runFloorAction(
    FloorActionKind kind,
    FloorRef selectedRef, {
    required SessionState session,
    String? text,
  }) async {
    if (!_isCurrentSession(session)) return;
    if (kind == FloorActionKind.bookmark) return;
    if (_sending) return;
    if (!_guardUnresolvedPending()) return;
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    final messages = _messages;
    if (messages == null) return;
    final action = switch (kind) {
      FloorActionKind.copy => 'copy',
      FloorActionKind.bookmark => 'bookmark',
      FloorActionKind.edit => RemoteActions.edit,
      FloorActionKind.delete => RemoteActions.delete,
      FloorActionKind.roll => RemoteActions.roll,
      FloorActionKind.tag => RemoteActions.tag,
    };
    if (kind == FloorActionKind.edit) {
      final t = text ?? '';
      if (t.length > 20000 || t.contains('\u0000')) {
        _showSnack('内容不合法：不能含空字符，最多 20000 字');
        return;
      }
    }
    if (!confirmFloorRef(messages, selectedRef, action)) {
      _showSnack('这一楼已经变了，已刷新，请重新选择');
      await _refresh(manual: true);
      return;
    }
    if (kind != FloorActionKind.copy &&
        _isViewingReadOnlySwipe(messages, selectedRef.index)) {
      _showSnack(readOnlySwipeHint);
      return;
    }
    if (kind == FloorActionKind.tag &&
        !canTagFloor(messages, selectedRef.index)) {
      _showSnack('这楼已有 tag、不是助手回复或已编辑，不能生成');
      return;
    }
    setState(() {
      _sending = true;
      _sendStatus = '正在确认电脑状态…';
    });
    try {
      final observe = await repo.client.remoteObserve(_target);
      if (!_isCurrentRepo(repo) || !_isCurrentSession(session)) return;
      _observe = observe;
      final view = describeRemoteStatus(observe);
      if (!view.canSend) {
        final why = view.hint.isEmpty
            ? view.title
            : '${view.title}：${view.hint}';
        setState(() => _sendStatus = why);
        _showSnack(why);
        return;
      }
      if (kind == FloorActionKind.tag) {
        final why = tagBlockReason(observe);
        if (why != null) {
          setState(() => _sendStatus = why);
          _showSnack(why);
          return;
        }
      }
      // observe 期间快照可能已被自动同步更新：入队前再用最新快照复核一次。
      if (!_isCurrentRepo(repo) || !_isCurrentSession(session)) return;
      final latest = _messages;
      if (latest == null || !confirmFloorRef(latest, selectedRef, action)) {
        _showSnack('这一楼已经变了，已刷新，请重新选择');
        if (mounted) setState(() => _sending = false);
        await _refresh(manual: true);
        return;
      }
      if (kind != FloorActionKind.copy &&
          _isViewingReadOnlySwipe(latest, selectedRef.index)) {
        _showSnack(readOnlySwipeHint);
        return;
      }
      if (kind == FloorActionKind.tag &&
          !canTagFloor(latest, selectedRef.index)) {
        final why = '这楼已有 tag、不是助手回复或已编辑，不能生成';
        setState(() => _sendStatus = why);
        _showSnack(why);
        return;
      }
      final pending = await repo.enqueuePending(
        target: _target,
        action: action,
        epoch: observe.epoch,
        text: kind == FloorActionKind.edit ? text : null,
        ref: selectedRef,
        serverVersion: observe.serverVersion,
      );
      if (!_isCurrentRepo(repo) || !_isCurrentSession(session)) return;
      setState(() {
        _pending = pending;
        _sendStatus = describePendingRequest(pending);
      });
      _coordinator?.trackPending(pending, initialObserve: observe);
    } on StException catch (e) {
      if (!_isCurrentRepo(repo) || !_isCurrentSession(session)) return;
      setState(() => _sendStatus = '${_labelOf(kind)}失败：${e.userMessage}');
      _showSnack(e.userMessage);
    } on Object catch (e) {
      if (!_isCurrentRepo(repo) || !_isCurrentSession(session)) return;
      setState(() => _sendStatus = '${_labelOf(kind)}失败：$e');
    } finally {
      if (_isCurrentRepo(repo) && _isCurrentSession(session)) {
        setState(() => _sending = false);
      }
    }
  }

  void _shiftSwipeView(ChatMessage m, int delta) {
    final count = swipeTexts(m).length;
    if (count <= 1) return;
    final shown = _swipeView[m.index] ?? initialSwipeIndex(m);
    final next = shiftSwipe(m, shown, delta);
    if (next == shown) return;
    setState(() => _swipeView[m.index] = next);
    _scheduleReadingProgressSave(force: true);
  }

  /// 指定楼层当前是否显示服务器当前 swipe 之外的只读候选版本。
  bool _isViewingReadOnlySwipe(List<ChatMessage> messages, int index) {
    if (index < 0 || index >= messages.length) return false;
    final m = messages[index];
    final shown = _swipeView[m.index] ?? initialSwipeIndex(m);
    return isReadOnlySwipeView(m, shown);
  }

  void _jumpToFloor(int index) {
    FocusScope.of(context).unfocus();
    setState(() {
      _searchOpen = false;
      _search.clear();
      _clearSearchMemo();
      _focusIndex = index;
      _progressNotice = null;
    });
    // 搜索结果视图里没有消息列表：等这一帧重建出列表后再跳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScroll.isAttached) return;
      _itemScroll.scrollTo(
        index: index,
        duration: const Duration(milliseconds: 300),
        alignment: 0.1,
      );
    });
    _progressForceSave = true;
    _scheduleReadingProgressSave(force: true);
  }

  void _clearSearchMemo() {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _searchGeneration++;
    _searchExecutor.cancel();
    _searchInputMessages = null;
    _searchInputTags = null;
    _searchInputHiddenTags = null;
    _searchInputRegex = null;
    _searchInputSwipes = const {};
    _searchInputDepthByIndex = null;
    _searchInputQuery = '';
    _searchInputChatKey = '';
    _searchInputCharacterName = '';
    _searchResults = null;
    _searchFailed = false;
    _searchIncomplete = false;
  }

  bool _searchInputsMatch(
    List<ChatMessage> messages,
    List<String> tags,
    DisplayRegexConfig regex, {
    required String query,
    required String chatKey,
    required String characterName,
  }) {
    if (_searchInputQuery != query ||
        _searchInputChatKey != chatKey ||
        _searchInputCharacterName != characterName ||
        !identical(_searchInputMessages, messages) ||
        !identical(_searchInputTags, tags) ||
        !identical(_searchInputHiddenTags, _hiddenTags) ||
        !identical(_searchInputRegex, regex) ||
        !identical(_searchInputDepthByIndex, _depthByIndex) ||
        _searchInputSwipes.length != _swipeView.length) {
      return false;
    }
    for (final entry in _searchInputSwipes.entries) {
      if (_swipeView[entry.key] != entry.value) return false;
    }
    for (final entry in _swipeView.entries) {
      if (_searchInputSwipes[entry.key] != entry.value) return false;
    }
    return true;
  }

  void _onSearchChanged(String value) {
    if (value.trim().isEmpty) {
      _clearSearchMemo();
    } else if (!_searchExecutor.isSynchronous) {
      // 立即取消上一轮异步任务并清掉旧结果，但在静默期内保持加载骨架，
      // 不向 isolate 提交中间查询。
      _clearSearchMemo();
      _searchDebounce = Timer(_searchDebounceDelay, () {
        if (!mounted || _disposed) return;
        _searchDebounce = null;
        setState(() {});
      });
    }
    setState(() {});
  }

  ReaderSearchRequest _searchRequestFor(
    List<ChatMessage> messages,
    List<String> tags,
    DisplayRegexConfig regex,
    String query,
  ) {
    return ReaderSearchRequest(
      messages: messages,
      query: query,
      swipeView: Map<int, int>.of(_swipeView),
      tags: tags,
      hiddenTags: _hiddenTags,
      regex: regex,
      characterName: _characterName,
      depthByIndex: _depthByIndex,
      chatKey: '${widget.avatar}|${widget.chat}',
    );
  }

  /// 返回当前查询的命中；同步测试适配器立即给出，生产 isolate 未完成时返回 null。
  /// 输入或查询变化会取消旧代次，迟到结果不能覆盖当前视图。
  List<MessageMatch>? _ensureSearch(
    List<ChatMessage> messages,
    List<String> tags,
    DisplayRegexConfig regex,
  ) {
    final query = _search.text.trim();
    final chatKey = '${widget.avatar}|${widget.chat}';
    if (_searchDebounce != null) return null;
    if (_searchInputsMatch(
      messages,
      tags,
      regex,
      query: query,
      chatKey: chatKey,
      characterName: _characterName,
    )) {
      return _searchResults;
    }
    _searchGeneration++;
    final generation = _searchGeneration;
    _searchExecutor.cancel();
    _searchInputMessages = messages;
    _searchInputTags = tags;
    _searchInputHiddenTags = _hiddenTags;
    _searchInputRegex = regex;
    _searchInputSwipes = Map<int, int>.of(_swipeView);
    _searchInputDepthByIndex = _depthByIndex;
    _searchInputQuery = query;
    _searchInputChatKey = chatKey;
    _searchInputCharacterName = _characterName;
    _searchResults = null;
    _searchFailed = false;
    _searchIncomplete = false;
    final request = _searchRequestFor(messages, tags, regex, query);
    if (_searchExecutor.isSynchronous) {
      try {
        final sync = _searchExecutor.searchSync(request);
        if (sync != null) {
          if (!mounted || generation != _searchGeneration) return null;
          _searchResults = sync;
          return sync;
        }
      } on Object {
        if (!mounted || generation != _searchGeneration) return null;
        _searchFailed = true;
        return null;
      }
    }
    unawaited(_runSearch(request, generation));
    return null;
  }

  Future<void> _runSearch(ReaderSearchRequest request, int generation) async {
    try {
      final results = await _searchExecutor.search(
        request,
        onBatch: (batch) {
          if (!mounted || _disposed || generation != _searchGeneration) return;
          if (batch.isEmpty) return;
          setState(() {
            _searchResults = <MessageMatch>[...?_searchResults, ...batch];
            _searchIncomplete = true;
            _searchFailed = false;
          });
        },
      );
      if (!mounted || _disposed || generation != _searchGeneration) return;
      setState(() {
        _searchResults = results;
        _searchFailed = false;
        _searchIncomplete = false;
      });
    } on ReaderSearchCancelled {
      // 用户继续输入、关闭搜索或离页时旧代次被取消，忽略即可。
    } on Object {
      if (!mounted || _disposed || generation != _searchGeneration) return;
      setState(() {
        _searchResults = null;
        _searchFailed = true;
        _searchIncomplete = false;
      });
    }
  }

  Widget _buildSearchResults(
    List<ChatMessage> messages,
    List<String> tags,
    DisplayRegexConfig regex,
  ) {
    final results = _ensureSearch(messages, tags, regex);
    if (_searchFailed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const EmptyHint('搜索失败，请重试'),
            TextButton(
              key: const ValueKey('reader-search-retry'),
              onPressed: () => setState(_clearSearchMemo),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (results == null) {
      return const Center(
        child: CircularProgressIndicator(
          key: ValueKey('reader-search-loading'),
        ),
      );
    }
    final matches = results;
    if (matches.isEmpty) {
      return const EmptyHint('本地快照里没有找到这个词');
    }
    final scheme = Theme.of(context).colorScheme;
    final list = ListView.separated(
      itemCount: matches.length,
      separatorBuilder: (context, i) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final m = matches[i];
        final tail = m.matchStart + m.matchLength;
        return ListTile(
          leading: Text('#${m.index + 1}'),
          title: Text(
            m.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium,
          ),
          subtitle: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: m.snippet.substring(0, m.matchStart)),
                TextSpan(
                  text: m.snippet.substring(m.matchStart, tail),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                    backgroundColor: scheme.primaryContainer,
                  ),
                ),
                TextSpan(text: m.snippet.substring(tail)),
              ],
            ),
          ),
          onTap: () => _jumpToFloor(m.index),
        );
      },
    );
    if (!_searchIncomplete) return list;
    return Column(
      children: [
        const LinearProgressIndicator(
          key: ValueKey('reader-search-partial-progress'),
        ),
        Expanded(child: list),
      ],
    );
  }

  void _enterImmersive() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_immersive) return;
    setState(() {
      _immersive = true;
      _immersiveComposer = false;
    });
  }

  void _exitImmersive() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_immersive && !_immersiveComposer) return;
    setState(() {
      _immersive = false;
      _immersiveComposer = false;
    });
  }

  void _openImmersiveComposer() {
    if (!_immersive) return;
    setState(() => _immersiveComposer = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_immersive || !_immersiveComposer) return;
      _inputFocus.requestFocus();
    });
  }

  void _closeImmersiveComposer() {
    _inputFocus.unfocus();
    if (!_immersiveComposer) return;
    setState(() => _immersiveComposer = false);
  }

  /// 沉浸阅读的底部单手栏：只保留输入、楼层、最新、标签与退出，常驻高度
  /// 远小于顶栏 + 完整输入栏；原有搜索/导出/书签/刷新在退出沉浸后继续可用。
  Widget _buildImmersiveDock() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_sendStatus.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Tooltip(
                    message: _sendStatus,
                    child: Text(
                      _sendStatus,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  tooltip: '输入消息',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: _sending ? null : _openImmersiveComposer,
                ),
                IconButton(
                  tooltip: '跳转到楼层',
                  icon: const Icon(Icons.format_list_numbered),
                  onPressed: _sending || _jumpToFloorDialogOpen
                      ? null
                      : () => unawaited(_openJumpToFloor()),
                ),
                IconButton(
                  tooltip: '回到最新',
                  icon: const Icon(Icons.vertical_align_bottom),
                  onPressed: _jumpToLatest,
                ),
                IconButton(
                  tooltip: '正文标签',
                  icon: const Icon(Icons.sell_outlined),
                  onPressed: _openReaderTagEditor,
                ),
                IconButton(
                  tooltip: '退出沉浸阅读',
                  icon: const Icon(Icons.fullscreen_exit),
                  onPressed: _exitImmersive,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_sendStatus.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    _sendStatus,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: scheme.outline),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      focusNode: _inputFocus,
                      enabled: !_sending,
                      minLines: 1,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        hintText: '输入消息…',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: _immersive ? '收起输入栏' : '进入沉浸阅读',
                    icon: Icon(
                      _immersive
                          ? Icons.keyboard_hide_outlined
                          : Icons.fullscreen,
                    ),
                    onPressed: _immersive
                        ? _closeImmersiveComposer
                        : _enterImmersive,
                  ),
                  IconButton(
                    tooltip: '跳转到楼层',
                    icon: const Icon(Icons.format_list_numbered),
                    onPressed: _sending || _jumpToFloorDialogOpen
                        ? null
                        : () => unawaited(_openJumpToFloor()),
                  ),
                  IconButton.filled(
                    tooltip: '发送',
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send),
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 系统低内存时清空正文投影/渲染缓存；不重建数据、不打断当前阅读位置。
    ref.listen<int>(memoryPressureProvider, (_, _) {
      _invalidateRenderJobs();
      _renderCache.clear();
      _tileCache.clear();
      _requestCache.clear();
      _clearSearchMemo();
    });
    final title = widget.chat.endsWith('.jsonl')
        ? widget.chat.substring(0, widget.chat.length - 6)
        : widget.chat;
    final coordinator = ref.watch(syncCoordinatorProvider);
    _bindCoordinator(coordinator);
    final messages = _messages;
    final style = ref.watch(readerStyleProvider);
    final globalTags = ref.watch(readerTagsProvider);
    final characterTags = ref.watch(readerCharacterTagsProvider(widget.avatar));
    final tags = characterTags ?? globalTags;
    final hiddenTags = ref.watch(readerHiddenTagsProvider);
    if (!_sameTags(_displayRenderHiddenTags, hiddenTags)) {
      _displayRenderHiddenTags = List<String>.of(hiddenTags);
      _invalidateRenderJobs();
      _renderCache.clear();
      _tileCache.clear();
      _requestCache.clear();
      _clearSearchMemo();
    }
    _hiddenTags = hiddenTags;
    final regexAsync = ref.watch(displayRegexProvider);
    final session = ref.watch(sessionProvider);
    if (!identical(session, _imageGuardSession)) {
      // 每个会话绑定自己的永久失效判断；旧查看器即使还持有旧回调也只能
      // 得到 false。通知让已经打开的全屏查看器立即撤销并自动关闭。
      final expected = session;
      _imageGuardSession = session;
      _imageCanSave = () => _isCurrentSession(expected);
      _imageInvalidation.value++;
    }
    final imageCanSave = _imageCanSave;
    if (imageCanSave == null) {
      throw StateError('image session guard must be initialized in build');
    }
    final imageCache = ref.watch(chatImageCacheProvider);
    final scope = session.loggedIn && session.baseUrl != null
        ? '${session.baseUrl}|${session.handle}'
        : null;
    if (scope != _regexScope) {
      _regexScope = scope;
      _regex = const DisplayRegexConfig();
      _displayRenderRegex = _regex;
      _invalidateRenderJobs();
      _renderCache.clear();
      _tileCache.clear();
      _requestCache.clear();
      _clearSearchMemo();
    }
    // AsyncLoading/AsyncError 会保留上一次的 value；账号切换后新配置尚未
    // 成功返回时，hasValue 仍为真，绝不能把上一账号的显示正则套到当前正文。
    if (regexAsync is AsyncData<DisplayRegexConfig>) {
      _regex = regexAsync.requireValue;
    }
    if (!identical(_displayRenderRegex, _regex)) {
      _displayRenderRegex = _regex;
      _invalidateRenderJobs();
      _renderCache.clear();
      _tileCache.clear();
      _requestCache.clear();
      _clearSearchMemo();
    }
    final regex = _regex;
    final immersive = _immersive && messages != null;

    return PopScope(
      canPop: !immersive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && immersive) _exitImmersive();
      },
      child: Scaffold(
        appBar: immersive
            ? null
            : AppBar(
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  IconButton(
                    tooltip: '书签',
                    icon: const Icon(Icons.bookmarks_outlined),
                    onPressed: messages == null
                        ? null
                        : () => unawaited(_openBookmarks()),
                  ),
                  IconButton(
                    tooltip: '正文标签',
                    icon: const Icon(Icons.sell_outlined),
                    onPressed: _openReaderTagEditor,
                  ),
                  IconButton(
                    tooltip: '搜索消息',
                    icon: Icon(_searchOpen ? Icons.search_off : Icons.search),
                    onPressed: messages == null
                        ? null
                        : () => unawaited(_openSearch()),
                  ),
                  IconButton(
                    tooltip: '导出',
                    icon: const Icon(Icons.ios_share),
                    onPressed: messages == null
                        ? null
                        : () => unawaited(_openExport()),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    icon: const Icon(Icons.refresh),
                    onPressed: _loadingFresh
                        ? null
                        : () => _refresh(manual: true),
                  ),
                ],
                bottom: _loadingFresh
                    ? const PreferredSize(
                        preferredSize: Size.fromHeight(2),
                        child: LinearProgressIndicator(minHeight: 2),
                      )
                    : null,
              ),
        body: SafeArea(
          top: immersive,
          bottom: false,
          left: false,
          right: false,
          child: messages == null
              ? (_error == null
                    ? const Center(child: CircularProgressIndicator())
                    : ErrorRetry(
                        message: _error!.userMessage,
                        onRetry: () => _refresh(manual: true),
                      ))
              : Column(
                  children: [
                    if (!_online)
                      const _Banner(text: '网络已断开 · 显示本地缓存，恢复后会自动同步'),
                    if (_error != null &&
                        !(_error!.channel == StChannel.network &&
                            _error!.code == 'OFFLINE'))
                      _Banner(
                        text: _error!.channel == StChannel.network
                            ? '刷新失败：${_error!.userMessage}（显示的是本地缓存，会自动重试）'
                            : '刷新失败：${_error!.userMessage}（显示的是本地缓存）',
                        onRetry: () => _refresh(manual: true),
                      ),
                    if (_online && _error == null && _fromCache)
                      _Banner(text: '离线缓存 · 更新于 ${formatDateTime(_fetchedAt)}'),
                    if (_progressNotice != null)
                      _Banner(
                        key: const ValueKey('reader-progress-notice'),
                        text: _progressNotice!,
                        onDismiss: () => setState(() => _progressNotice = null),
                      ),
                    if (_searchOpen)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                        child: TextField(
                          controller: _search,
                          autofocus: true,
                          decoration: InputDecoration(
                            hintText: '搜索消息…',
                            prefixIcon: const Icon(Icons.search),
                            isDense: true,
                            border: const OutlineInputBorder(),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清除',
                                    icon: const Icon(Icons.clear),
                                    onPressed: () {
                                      _clearSearchMemo();
                                      setState(_search.clear);
                                    },
                                  ),
                          ),
                          onChanged: _onSearchChanged,
                        ),
                      ),
                    Expanded(
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: _searchOpen && _search.text.trim().isNotEmpty
                                ? _buildSearchResults(messages, tags, regex)
                                : messages.isEmpty
                                ? const EmptyHint('这个聊天还没有消息')
                                : NotificationListener<ScrollNotification>(
                                    onNotification: (notification) {
                                      // ScrollablePositionedList 的 ScrollPosition
                                      // 不派发 UserScrollNotification；以拖动来源的
                                      // ScrollStart/ScrollUpdate 识别真实用户滚动。
                                      if ((notification
                                                  is ScrollStartNotification &&
                                              notification.dragDetails !=
                                                  null) ||
                                          (notification
                                                  is ScrollUpdateNotification &&
                                              notification.dragDetails !=
                                                  null)) {
                                        _userScrolled = true;
                                        _explicitTargetAbandoned = true;
                                        _clearBookmarkNavigation();
                                      }
                                      return false;
                                    },
                                    child: ScrollablePositionedList.builder(
                                      itemScrollController: _itemScroll,
                                      itemPositionsListener: _itemPositions,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      initialScrollIndex: _windowStart,
                                      itemCount: _totalCount,
                                      itemBuilder: (context, i) {
                                        if (i < _windowStart) {
                                          // 未加载楼层只保留一个占位入口，其余占固定高度：
                                          // 零高度会让滚动位置塌缩进虚拟历史下标，用户一
                                          // 拖就从窗口首楼跳到很远处的空白。
                                          if (i != _windowStart - 1) {
                                            return const SizedBox(height: 96);
                                          }
                                          return _OlderFloorsTile(
                                            key: const ValueKey(
                                              'reader-older-loader',
                                            ),
                                            failed: _windowFailed,
                                            loading: _loadingOlder,
                                            enabled: _hasOlder,
                                            onTap: () => unawaited(
                                              _loadOlder(retry: true),
                                            ),
                                          );
                                        }
                                        final m = _messageAt(i);
                                        if (m == null) {
                                          return const SizedBox.shrink();
                                        }
                                        final count = swipeTexts(m).length;
                                        final shown =
                                            _swipeView[m.index] ??
                                            initialSwipeIndex(m);
                                        final requestEntry = _requestEntryFor(
                                          m,
                                          shown,
                                          tags,
                                          regex,
                                        );
                                        final DisplayResult result;
                                        if (_displayRenderer.isSynchronous) {
                                          // 主机测试同步别名：命中时刷新 LRU 与命中
                                          // 计数，未命中时落盘。
                                          final hadCached =
                                              _renderCache.peek(
                                                requestEntry.key,
                                              ) !=
                                              null;
                                          result = _renderCache.renderWithKey(
                                            requestEntry.request,
                                            requestEntry.key,
                                          );
                                          if (!hadCached) {
                                            _queueRenderCachePersist(
                                              requestEntry.key,
                                              result,
                                            );
                                          }
                                        } else {
                                          final cached = _renderCache.peek(
                                            requestEntry.key,
                                          );
                                          if (cached != null) {
                                            result = _renderCache.lookup(
                                              requestEntry.key,
                                            )!;
                                          } else {
                                            final failure =
                                                _renderFailures[requestEntry
                                                    .key];
                                            if (failure != null) {
                                              return _RenderStateTile(
                                                key: ValueKey(
                                                  'reader-render-error-${m.index}',
                                                ),
                                                title: m.name,
                                                message: failure,
                                                retryKey: ValueKey(
                                                  'reader-render-retry-${m.index}',
                                                ),
                                                onRetry: () =>
                                                    _retryRender(requestEntry),
                                              );
                                            }
                                            if (!_requestedRenderKeys.contains(
                                              requestEntry.key,
                                            )) {
                                              // 首次真正未命中才计数；等待与重绘
                                              // 不重复增加 misses，也不重复派发。
                                              _renderCache.lookup(
                                                requestEntry.key,
                                              );
                                              _ensureAsyncRender(requestEntry);
                                            }
                                            return _RenderStateTile(
                                              key: ValueKey(
                                                'reader-render-pending-${m.index}',
                                              ),
                                              title: m.name,
                                              message: '正在排版…',
                                              loading: true,
                                            );
                                          }
                                        }
                                        final imageSlots = result.missingBody
                                            ? const <String?>[]
                                            : chatImageSlots(
                                                m,
                                                swipeId: shown,
                                                messageText: swipeText(
                                                  m,
                                                  shown,
                                                ),
                                              );
                                        return _messageTileFor(
                                          i: i,
                                          m: m,
                                          result: result,
                                          shown: shown,
                                          count: count,
                                          imageSlots: imageSlots,
                                          imageCache: imageCache,
                                          imageCanSave: imageCanSave,
                                          imageInvalidation: _imageInvalidation,
                                          textStyle: TextStyle(
                                            fontSize: style.fontSize,
                                            height: style.lineHeight,
                                          ),
                                          paragraphSpacing:
                                              style.paragraphSpacing *
                                              style.fontSize,
                                        );
                                      },
                                    ),
                                  ),
                          ),
                          if ((_newContentCount > 0 || _hasNewerAfterRestore) &&
                              !(_searchOpen && _search.text.trim().isNotEmpty))
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 8,
                              child: Center(
                                child: FilledButton.tonal(
                                  key: const ValueKey('reader-new-content'),
                                  onPressed: _jumpToLatest,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.arrow_downward,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        _newContentCount > 0
                                            ? '有新内容 ($_newContentCount)'
                                            : '有新内容',
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (immersive)
                      _immersiveComposer
                          ? _buildComposer()
                          : _buildImmersiveDock()
                    else
                      _buildComposer(),
                  ],
                ),
        ),
      ),
    );
  }
}

/// 隔离渲染尚未完成或失败时的中性占位：绝不展示未经清洗的原文。
class _RenderStateTile extends StatelessWidget {
  const _RenderStateTile({
    super.key,
    required this.title,
    required this.message,
    this.loading = false,
    this.retryKey,
    this.onRetry,
  });

  final String title;
  final String message;
  final bool loading;
  final Key? retryKey;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (loading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(Icons.text_snippet_outlined, color: scheme.outline),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (onRetry != null)
              TextButton(
                key: retryKey,
                onPressed: onRetry,
                child: const Text('重试'),
              ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({super.key, required this.text, this.onRetry, this.onDismiss});

  final String text;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
            if (onDismiss != null)
              IconButton(
                tooltip: '关闭',
                onPressed: onDismiss,
                icon: const Icon(Icons.close, size: 18),
              ),
          ],
        ),
      ),
    );
  }
}

/// 缓存窗口中尚未加载的更早楼层占位；进入视口时自动加载，失败后可手动重试。
class _OlderFloorsTile extends StatelessWidget {
  const _OlderFloorsTile({
    super.key,
    required this.failed,
    required this.loading,
    required this.enabled,
    required this.onTap,
  });

  final bool failed;
  final bool loading;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = failed
        ? '加载失败，点击重试'
        : loading
        ? '正在加载更早楼层…'
        : enabled
        ? '加载更早楼层'
        : '已经是最早的楼层';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Center(
        child: TextButton.icon(
          onPressed: loading || !enabled ? null : onTap,
          icon: loading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(failed ? Icons.refresh : Icons.expand_less, size: 18),
          label: Text(label),
        ),
      ),
    );
  }
}

class _MessageTile extends StatefulWidget {
  const _MessageTile({
    super.key,
    required this.message,
    required this.onLongPress,
    required this.result,
    required this.swipeIndex,
    required this.swipeCount,
    required this.onShiftSwipe,
    required this.textStyle,
    required this.paragraphSpacing,
    required this.imageSlots,
    required this.imageCache,
    this.imageCanSave,
    this.imageInvalidation,
    this.highlight = false,
  });

  final ChatMessage message;
  final VoidCallback onLongPress;

  /// 投影、显示正则和白名单清洗后的派生显示文档。
  final DisplayResult result;

  /// 当前 swipe 下标；-1 表示不显示切换条。
  final int swipeIndex;
  final int swipeCount;
  final ValueChanged<int> onShiftSwipe;
  final TextStyle textStyle;
  final double paragraphSpacing;
  final List<String?> imageSlots;
  final ChatImageCache? imageCache;
  final bool Function()? imageCanSave;
  final Listenable? imageInvalidation;
  final bool highlight;

  @override
  State<_MessageTile> createState() => _MessageTileState();
}

class _MessageTileState extends State<_MessageTile> {
  static const int _foldThreshold = 12000;
  static const int _foldPreviewLength = 200;
  static const String _slotMarker = '<div data-bbi-slot=""></div>';
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _MessageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result.text != widget.result.text) _expanded = false;
  }

  String _bindSlotMarkers(String text, DisplayRenderMode mode) {
    var slot = 0;
    return text.replaceAllMapped(_slotMarker, (_) {
      final index = slot++;
      return mode == DisplayRenderMode.html
          ? '<div data-bbi-slot="$index"></div>'
          : '<bbislot data-slot="$index"></bbislot>';
    });
  }

  Widget _imageSlot(BuildContext context, int slot, {bool append = false}) {
    final slots = widget.imageSlots;
    if (slot < 0 || slot >= slots.length) return const SizedBox.shrink();
    final path = slots[slot];
    if (path != null) {
      return Padding(
        padding: EdgeInsets.only(top: append ? 8 : 0),
        child: ChatImageTile(
          key: ValueKey('chat-image-tile-${widget.message.index}-$slot-$path'),
          cache: widget.imageCache,
          path: path,
          debugId: '${widget.message.index}-$slot-$path',
          canSave: widget.imageCanSave,
          invalidation: widget.imageInvalidation,
        ),
      );
    }
    // 多个缺失槽只显示一条提示，并放在第一个缺失槽的位置。
    if (slot != slots.indexWhere((p) => p == null)) {
      return const SizedBox.shrink();
    }
    return _pendingSlot(context, append: append);
  }

  Widget _pendingSlot(BuildContext context, {bool append = false}) {
    final slots = widget.imageSlots;
    final theme = Theme.of(context);
    final pending = slots.where((p) => p == null).length;
    final hasReady = slots.any((p) => p != null);
    return Padding(
      padding: EdgeInsets.only(top: append ? 6 : 0),
      child: Text(
        hasReady ? '还有 $pending 张配图尚未就绪，稍后会自动更新' : '配图尚未就绪，稍后会自动更新',
        key: ValueKey('chat-image-pending-${widget.message.index}'),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final result = widget.result;
    if (result.missingBody) {
      return Text(
        result.text,
        style: widget.textStyle.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontStyle: FontStyle.italic,
        ),
      );
    }
    final stripped = result.text.replaceAll(_slotMarker, '');
    final hasText = stripped.trim().isNotEmpty;
    final foldable =
        result.mode == DisplayRenderMode.markdown &&
        stripped.length > _foldThreshold;
    final slots = widget.imageSlots;
    if (foldable && !_expanded) {
      // 折叠预览按用户可见的字素簇截取，不能从代理对或 ZWJ 表情序列中间切开。
      final preview = '${stripped.characters.take(_foldPreviewLength)}…';
      final children = <Widget>[
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SafeMarkdown(
              preview,
              style: widget.textStyle,
              paragraphSpacing: widget.paragraphSpacing,
            ),
            TextButton(
              onPressed: () => setState(() => _expanded = true),
              child: const Text('展开全文'),
            ),
          ],
        ),
        for (var i = 0; i < slots.length; i++)
          if (slots[i] != null) _imageSlot(context, i, append: true),
        if (slots.any((p) => p == null)) _pendingSlot(context, append: true),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      );
    }
    if (!hasText && slots.isEmpty) return const SizedBox.shrink();
    final bound = _bindSlotMarkers(result.text, result.mode);
    final Widget rendered;
    if (result.mode == DisplayRenderMode.html) {
      rendered = HtmlWidget(
        bound,
        // HtmlWidget 只在 HTML 文本变化时重建 DOM；槽位内容从等待态变为
        // 迟到图（或换路径）时文本本身不变，必须用槽位签名触发重建，
        // 否则自定义 builder 仍保留旧的 pending 子树。
        key: slots.isEmpty
            ? null
            : ValueKey(
                'chat-image-slots-html-${widget.message.index}-'
                '${slots.map((p) => p ?? '').join('|')}',
              ),
        buildAsync: false,
        textStyle: widget.textStyle,
        customWidgetBuilder: slots.isEmpty
            ? null
            : (element) {
                if (element.localName != 'div') return null;
                final raw = element.attributes['data-bbi-slot'];
                if (raw == null) return null;
                final slot = int.tryParse(raw);
                if (slot == null) return null;
                return _imageSlot(context, slot);
              },
        onTapUrl: (_) async => false,
      );
    } else {
      rendered = SafeMarkdown(
        bound,
        style: widget.textStyle,
        paragraphSpacing: widget.paragraphSpacing,
        bbiSlotBuilder: slots.isEmpty
            ? null
            : (context, slot) => _imageSlot(context, slot),
      );
    }
    if (!foldable) return rendered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        rendered,
        TextButton(
          onPressed: () => setState(() => _expanded = false),
          child: const Text('收起'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    assert(() {
      debugReaderMessageTileBuilds.update(
        message.index,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      return true;
    }());
    final theme = Theme.of(context);
    final isUser = message.isUser;
    final scheme = theme.colorScheme;
    final bg = isUser
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.86;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Column(
          crossAxisAlignment: isUser
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 3, left: 2, right: 2),
              child: Text(
                message.sendDate.isEmpty
                    ? message.name
                    : '${message.name} · ${message.sendDate}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.outline,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: widget.highlight ? scheme.tertiaryContainer : bg,
                  border: widget.highlight
                      ? Border.all(color: scheme.tertiary, width: 1.5)
                      : null,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(14),
                    topRight: const Radius.circular(14),
                    bottomLeft: Radius.circular(isUser ? 14 : 4),
                    bottomRight: Radius.circular(isUser ? 4 : 14),
                  ),
                ),
                child: _buildBody(context),
              ),
            ),
            if (widget.swipeCount > 1)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '上一版（只读）',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.swipeIndex > 0
                          ? () => widget.onShiftSwipe(-1)
                          : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(
                      '${widget.swipeIndex + 1}/${widget.swipeCount}',
                      style: theme.textTheme.labelSmall,
                    ),
                    IconButton(
                      tooltip: '下一版（只读）',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.swipeIndex < widget.swipeCount - 1
                          ? () => widget.onShiftSwipe(1)
                          : null,
                      icon: const Icon(Icons.chevron_right),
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

/// 正文标签弹窗。由 State 持有输入控制器，确保退场动画结束后再释放。
class _ReaderTagsDialog extends StatefulWidget {
  const _ReaderTagsDialog({
    required this.current,
    required this.global,
    required this.hasOverride,
  });

  final List<String> current;
  final List<String> global;
  final bool hasOverride;

  @override
  State<_ReaderTagsDialog> createState() => _ReaderTagsDialogState();
}

class _ReaderTagsDialogState extends State<_ReaderTagsDialog> {
  late final TextEditingController _draft;
  bool _forCharacter = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _draft = TextEditingController(text: widget.current.join(', '));
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _switchScope(bool character) {
    if (_forCharacter == character) return;
    setState(() {
      _forCharacter = character;
      _draft.text = (character ? widget.current : widget.global).join(', ');
      _draft.selection = TextSelection.collapsed(offset: _draft.text.length);
      _error = null;
    });
  }

  void _submit() {
    if (parseReaderTags(_draft.text) == null) {
      setState(() => _error = '标签无效或为空，不能包含脚本/思考标签。');
      return;
    }
    Navigator.of(context)
        .pop((raw: _draft.text, forCharacter: _forCharacter, reset: false));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('正文标签'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('只显示这些标签里的正文，用逗号分隔，例如 content, main。'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ChoiceChip(
                  label: const Text('仅本角色'),
                  selected: _forCharacter,
                  onSelected: (_) => _switchScope(true),
                ),
                ChoiceChip(
                  label: const Text('全局默认'),
                  selected: !_forCharacter,
                  onSelected: (_) => _switchScope(false),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _forCharacter
                  ? (widget.hasOverride
                        ? '本角色已有独立设置；恢复默认会回落到全局：${widget.global.join(', ')}'
                        : '仅影响当前角色；未设置时沿用全局默认：${widget.global.join(', ')}')
                  : '影响所有未单独设置的角色',
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _draft,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '标签名',
                hintText: 'content',
                errorText: _error,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onFieldSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.of(context)
                  .pop((raw: null, forCharacter: _forCharacter, reset: true)),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('应用')),
      ],
    );
  }
}

/// 阅读器编辑楼层弹窗。控制器跟随弹窗 State 生命周期：对话框退场动画期间仍可用，
/// 路由完全移除时由 [dispose] 释放，不依赖固定延时。
class _EditFloorDialog extends StatefulWidget {
  const _EditFloorDialog({
    required this.initialText,
    this.canEdit,
    this.invalidation,
  });

  final String initialText;
  final bool Function()? canEdit;
  final Listenable? invalidation;

  @override
  State<_EditFloorDialog> createState() => _EditFloorDialogState();
}

class _EditFloorDialogState extends State<_EditFloorDialog> {
  late final TextEditingController _controller;

  bool get _allowed => widget.canEdit?.call() ?? true;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    widget.invalidation?.addListener(_onInvalidated);
  }

  @override
  void dispose() {
    widget.invalidation?.removeListener(_onInvalidated);
    _controller.dispose();
    super.dispose();
  }

  void _onInvalidated() {
    if (!mounted) return;
    setState(() {});
    if (!_allowed) {
      final route = ModalRoute.of(context);
      if (route?.isCurrent ?? false) Navigator.of(context).maybePop();
    }
  }

  void _submit() {
    if (!_allowed) return;
    Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      // 旧账号的正文不能停在仍可选中复制的输入框里等待退场动画。
      return const SizedBox.shrink();
    }
    return AlertDialog(
      title: const Text('编辑这一楼'),
      content: SizedBox(
        width: double.maxFinite,
        child: TextField(
          key: const ValueKey('edit-floor-input'),
          controller: _controller,
          enabled: _allowed,
          minLines: 3,
          maxLines: 10,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _allowed ? () => Navigator.of(context).pop() : null,
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('edit-floor-submit'),
          onPressed: _allowed ? _submit : null,
          child: const Text('发送编辑'),
        ),
      ],
    );
  }
}

/// 阅读器楼层号跳转弹窗。控制器由弹窗自己的 State 持有并在退场时释放，
/// 避免长聊天里关闭弹窗动画期间访问已释放的输入控制器。
class _JumpToFloorDialog extends StatefulWidget {
  const _JumpToFloorDialog({
    required this.total,
    required this.currentFloor,
    this.canJump,
    this.invalidation,
  });

  final int total;
  final int currentFloor;
  final bool Function()? canJump;
  final Listenable? invalidation;

  @override
  State<_JumpToFloorDialog> createState() => _JumpToFloorDialogState();
}

class _JumpToFloorDialogState extends State<_JumpToFloorDialog> {
  late final TextEditingController _controller;
  String? _error;

  bool get _allowed => widget.canJump?.call() ?? true;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentFloor.toString())
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.currentFloor.toString().length,
      );
    widget.invalidation?.addListener(_onInvalidated);
  }

  @override
  void dispose() {
    widget.invalidation?.removeListener(_onInvalidated);
    _controller.dispose();
    super.dispose();
  }

  void _onInvalidated() {
    if (!mounted) return;
    setState(() {});
    if (!_allowed) {
      final route = ModalRoute.of(context);
      if (route?.isCurrent ?? false) Navigator.of(context).maybePop();
    }
  }

  void _submit() {
    if (!_allowed) return;
    final floor = int.tryParse(_controller.text.trim());
    if (floor == null || floor < 1 || floor > widget.total) {
      setState(() => _error = '请输入 1–${widget.total} 之间的楼层号');
      return;
    }
    Navigator.of(context).pop(floor);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('跳转到楼层'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('共 ${widget.total} 楼'),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('jump-floor-input'),
            controller: _controller,
            enabled: _allowed,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textInputAction: TextInputAction.go,
            decoration: InputDecoration(
              labelText: '楼层号',
              border: const OutlineInputBorder(),
              errorText: _error,
              errorMaxLines: 2,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('jump-floor-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('jump-floor-confirm'),
          onPressed: _allowed ? _submit : null,
          child: const Text('跳转'),
        ),
      ],
    );
  }
}

/// 给本地书签起一个可选的名字；空白名字仍可保存为“第 N 楼”。
class _BookmarkNameDialog extends StatefulWidget {
  const _BookmarkNameDialog({required this.subtitle});

  final String subtitle;

  @override
  State<_BookmarkNameDialog> createState() => _BookmarkNameDialogState();
}

class _BookmarkNameDialogState extends State<_BookmarkNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('加入书签'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.subtitle),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('bookmark-name-input'),
            controller: _controller,
            autofocus: true,
            maxLength: 60,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              hintText: '可选：给这楼起个名字',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('bookmark-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('bookmark-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
