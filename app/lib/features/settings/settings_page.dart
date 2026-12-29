import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_render_assets/st_render_assets.dart';

import '../../core/app_db.dart';
import '../../core/config.dart';
import '../../core/diagnostics.dart';
import '../../core/reader_style.dart';
import '../../core/safe_markdown.dart';
import '../../state/providers.dart';

/// 「我的」：外观、服务器会话、关于。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  bool _diagnosticsBusy = false;

  Future<void> _confirmLogout(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final session = ref.read(sessionProvider);
    final revoked = ValueNotifier<bool>(false);
    final sub = ref.listenManual<SessionState>(sessionProvider, (_, next) {
      if (!identical(next, session)) revoked.value = true;
    });
    bool? ok;
    try {
      ok = await showDialog<bool>(
        context: context,
        builder: (_) => _LogoutDialog(
          canLogout: () =>
              !revoked.value &&
              mounted &&
              identical(ref.read(sessionProvider), session),
          invalidation: revoked,
        ),
      );
    } finally {
      sub.close();
      revoked.dispose();
    }
    // 确认框可能停留到账号切换/注销之后；旧会话的确认绝不能注销后来登录的账号。
    if (ok != true ||
        !mounted ||
        !identical(ref.read(sessionProvider), session)) {
      return;
    }
    try {
      await ref.read(sessionProvider.notifier).logout();
    } on Object {
      if (mounted) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('已退出当前会话，但本机登录凭据未能清除；请检查系统安全存储后重试。')),
        );
      }
    }
  }

  Future<void> _showDiagnostics(BuildContext context, WidgetRef ref) async {
    if (_diagnosticsBusy) return;
    final session = ref.read(sessionProvider);
    final db = ref.read(appDbProvider);
    setState(() => _diagnosticsBusy = true);
    try {
      AppDbStats stats;
      try {
        stats = await db.stats();
      } on Object {
        stats = const AppDbStats(
          snapshots: 0,
          messages: 0,
          kv: 0,
          drafts: 0,
          pendingByState: {},
        );
      }
      if (!mounted ||
          !context.mounted ||
          !identical(ref.read(sessionProvider), session)) {
        return;
      }
      final text = buildDiagnosticsText(
        DiagnosticsSnapshot(
          appVersion: kAppVersion,
          platform: defaultTargetPlatform.name,
          serverHost: serverHostOf(session.baseUrl),
          themeMode: ref.read(themeModeProvider).name,
          stats: stats,
          generatedAt: DateTime.now(),
        ),
      );
      final revoked = ValueNotifier<bool>(false);
      final sub = ref.listenManual<SessionState>(sessionProvider, (_, next) {
        if (!identical(next, session)) revoked.value = true;
      });
      bool? copied;
      try {
        copied = await showDialog<bool>(
          context: context,
          builder: (_) => _DiagnosticsDialog(
            text: text,
            canUse: () =>
                !revoked.value &&
                mounted &&
                identical(ref.read(sessionProvider), session),
            invalidation: revoked,
          ),
        );
      } finally {
        sub.close();
        revoked.dispose();
      }
      if (copied == true &&
          mounted &&
          context.mounted &&
          identical(ref.read(sessionProvider), session)) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('诊断信息已复制，可直接贴给开发者')));
      }
    } finally {
      if (mounted) setState(() => _diagnosticsBusy = false);
    }
  }

  Future<void> _editHiddenTags(BuildContext context, WidgetRef ref) async {
    final session = ref.read(sessionProvider);
    final current = ref.read(readerHiddenTagsProvider);
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _HiddenTagsDialog(current: current),
    );
    if (raw == null ||
        !mounted ||
        !context.mounted ||
        !identical(ref.read(sessionProvider), session)) {
      return;
    }
    final ok = await ref.read(readerHiddenTagsProvider.notifier).setTags(raw);
    if (!mounted ||
        !context.mounted ||
        !identical(ref.read(sessionProvider), session)) {
      return;
    }
    if (!ok) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('隐藏标签无效，未应用')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(themeModeProvider);
    final session = ref.watch(sessionProvider);
    final reader = ref.watch(readerStyleProvider);
    final hiddenTags = ref.watch(readerHiddenTagsProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text('外观', style: theme.textTheme.titleSmall),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(
                  value: ThemeMode.system,
                  label: Text('跟随系统'),
                  icon: Icon(Icons.brightness_auto_outlined),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  label: Text('浅色'),
                  icon: Icon(Icons.light_mode_outlined),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  label: Text('深色'),
                  icon: Icon(Icons.dark_mode_outlined),
                ),
              ],
              selected: {mode},
              onSelectionChanged: (s) =>
                  ref.read(themeModeProvider.notifier).setMode(s.first),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Row(
              children: [
                const Expanded(child: Text('正文字号')),
                Text('${reader.fontSize.round()}'),
              ],
            ),
          ),
          Slider(
            value: reader.fontSize,
            min: ReaderStyle.minFontSize,
            max: ReaderStyle.maxFontSize,
            divisions: 12,
            label: '${reader.fontSize.round()}',
            onChanged: (v) =>
                ref.read(readerStyleProvider.notifier).setFontSize(v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Row(
              children: [
                const Expanded(child: Text('行高')),
                Text(reader.lineHeight.toStringAsFixed(2)),
              ],
            ),
          ),
          Slider(
            value: reader.lineHeight,
            min: ReaderStyle.minLineHeight,
            max: ReaderStyle.maxLineHeight,
            divisions: 9,
            label: reader.lineHeight.toStringAsFixed(1),
            onChanged: (v) =>
                ref.read(readerStyleProvider.notifier).setLineHeight(v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Row(
              children: [
                const Expanded(child: Text('段间距')),
                Text('${reader.paragraphSpacing.toStringAsFixed(2)} 倍'),
              ],
            ),
          ),
          Slider(
            value: reader.paragraphSpacing,
            min: ReaderStyle.minParagraphSpacing,
            max: ReaderStyle.maxParagraphSpacing,
            divisions: 6,
            label: '${reader.paragraphSpacing.toStringAsFixed(2)} 倍',
            onChanged: (v) =>
                ref.read(readerStyleProvider.notifier).setParagraphSpacing(v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SafeMarkdown(
                key: const ValueKey('settings-paragraph-preview'),
                '预览：她抬起头，窗外的雨还没停。\n'
                '第二段看看行高和段间距合不合适。',
                style: TextStyle(
                  fontSize: reader.fontSize,
                  height: reader.lineHeight,
                ),
                paragraphSpacing: reader.paragraphSpacing * reader.fontSize,
              ),
            ),
          ),
          ListTile(
            key: const ValueKey('settings-hidden-tags'),
            leading: const Icon(Icons.visibility_off_outlined),
            title: const Text('额外隐藏标签'),
            subtitle: Text(
              hiddenTags.isEmpty
                  ? '默认不额外隐藏；可填 internal_note 等标签'
                  : '已隐藏：${hiddenTags.join(', ')}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editHiddenTags(context, ref),
          ),
          const Divider(height: 32),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('服务器', style: theme.textTheme.titleSmall),
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(session.baseUrl ?? '未登录'),
            subtitle: Text(
              session.handle == null ? '' : '账号 ${session.handle}',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: OutlinedButton.icon(
              onPressed: () => _confirmLogout(context, ref),
              icon: const Icon(Icons.logout),
              label: const Text('退出登录'),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('诊断信息'),
            subtitle: const Text('只含版本、主机和本地计数，可安全复制'),
            onTap: () => _showDiagnostics(context, ref),
          ),
          const Divider(height: 32),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('关于'),
            subtitle: Text(
              'st-go M2 · $kAppVersion\nSillyTavern 独立手机客户端（遥控阶段）',
            ),
          ),
        ],
      ),
    );
  }
}

class _HiddenTagsDialog extends StatefulWidget {
  const _HiddenTagsDialog({required this.current});

  final List<String> current;

  @override
  State<_HiddenTagsDialog> createState() => _HiddenTagsDialogState();
}

class _HiddenTagsDialogState extends State<_HiddenTagsDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.current.join(', '));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final raw = _controller.text;
    if (parseReaderExcludedTags(raw) == null) {
      setState(() => _error = '标签无效：请填小写标签名，不能是 content 或默认已隐藏标签');
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('额外隐藏标签'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('这些标签连同其中的内容不会显示，也不会被搜索命中；留空可清除。只影响本机当前账号的派生显示，不改服务器正文。'),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('hidden-tags-field'),
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '标签名',
              hintText: '例如：internal_note, meta_rule',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _save(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(''),
          child: const Text('清除'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _LogoutDialog extends StatefulWidget {
  const _LogoutDialog({this.canLogout, this.invalidation});

  final bool Function()? canLogout;
  final Listenable? invalidation;

  @override
  State<_LogoutDialog> createState() => _LogoutDialogState();
}

class _LogoutDialogState extends State<_LogoutDialog> {
  bool get _allowed => widget.canLogout?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.invalidation?.addListener(_onInvalidated);
  }

  @override
  void dispose() {
    widget.invalidation?.removeListener(_onInvalidated);
    super.dispose();
  }

  void _onInvalidated() {
    if (!mounted) return;
    if (!_allowed) {
      Navigator.of(context).maybePop(false);
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('退出登录'),
      content: Text(_allowed ? '会清掉本机保存的会话凭据和本地缓存的身份。' : '账号或会话已变化，此确认已失效。'),
      actions: [
        TextButton(
          onPressed: _allowed ? () => Navigator.of(context).pop(false) : null,
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _allowed ? () => Navigator.of(context).pop(true) : null,
          child: const Text('退出'),
        ),
      ],
    );
  }
}

class _DiagnosticsDialog extends StatefulWidget {
  const _DiagnosticsDialog({
    required this.text,
    this.canUse,
    this.invalidation,
  });

  final String text;
  final bool Function()? canUse;
  final Listenable? invalidation;

  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  bool _copying = false;
  String? _error;

  bool get _allowed => widget.canUse?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.invalidation?.addListener(_onInvalidated);
  }

  @override
  void dispose() {
    widget.invalidation?.removeListener(_onInvalidated);
    super.dispose();
  }

  void _onInvalidated() {
    if (!mounted) return;
    if (!_allowed) {
      // 即使系统剪贴板写入尚未返回，也先撤下旧会话的诊断正文和按钮。
      _abortRevoked();
      return;
    }
    setState(() {});
  }

  bool _ensureAllowed() {
    if (_allowed) return true;
    _abortRevoked();
    return false;
  }

  void _abortRevoked() {
    if (!mounted) return;
    _copying = false;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    Navigator.of(context).pop(false);
  }

  Future<void> _copy() async {
    if (_copying || !_ensureAllowed()) return;
    setState(() {
      _copying = true;
      _error = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      Navigator.of(context).pop(true);
    } on Object {
      // 剪贴板可能被系统或安全策略拒绝：保留弹窗和正文，允许重试或手动复制。
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      setState(() {
        _copying = false;
        _error = '复制失败：无法写入系统剪贴板，请重试或手动选择文本';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_copying,
      child: AlertDialog(
        title: const Text('诊断信息'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(widget.text),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _copying || !_allowed ? null : _copy,
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: _copying || !_allowed
                ? null
                : () => Navigator.of(context).pop(false),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}
