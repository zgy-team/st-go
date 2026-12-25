import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_db.dart';
import '../../core/config.dart';
import '../../core/diagnostics.dart';
import '../../core/reader_style.dart';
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
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('会清掉本机保存的会话凭据和本地缓存的身份。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(sessionProvider.notifier).logout();
      } on Object {
        messenger?.showSnackBar(
          const SnackBar(content: Text('已退出当前会话，但本机登录凭据未能清除；请检查系统安全存储后重试。')),
        );
      }
    }
  }

  Future<void> _showDiagnostics(BuildContext context, WidgetRef ref) async {
    if (_diagnosticsBusy) return;
    setState(() => _diagnosticsBusy = true);
    try {
      AppDbStats stats;
      try {
        stats = await ref.read(appDbProvider).stats();
      } on Object {
        stats = const AppDbStats(
          snapshots: 0,
          messages: 0,
          kv: 0,
          drafts: 0,
          pendingByState: {},
        );
      }
      if (!context.mounted) return;
      final text = buildDiagnosticsText(
        DiagnosticsSnapshot(
          appVersion: kAppVersion,
          platform: defaultTargetPlatform.name,
          serverHost: serverHostOf(ref.read(sessionProvider).baseUrl),
          themeMode: ref.read(themeModeProvider).name,
          stats: stats,
          generatedAt: DateTime.now(),
        ),
      );
      final copied = await showDialog<bool>(
        context: context,
        builder: (_) => _DiagnosticsDialog(text: text),
      );
      if (copied == true && context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('诊断信息已复制，可直接贴给开发者')));
      }
    } finally {
      if (mounted) setState(() => _diagnosticsBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(themeModeProvider);
    final session = ref.watch(sessionProvider);
    final reader = ref.watch(readerStyleProvider);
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
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '预览：她抬起头，窗外的雨还没停。\n第二行看看行高合不合适。',
                style: TextStyle(
                  fontSize: reader.fontSize,
                  height: reader.lineHeight,
                ),
              ),
            ),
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

class _DiagnosticsDialog extends StatefulWidget {
  const _DiagnosticsDialog({required this.text});

  final String text;

  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  bool _copying = false;
  String? _error;

  Future<void> _copy() async {
    if (_copying) return;
    setState(() {
      _copying = true;
      _error = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on Object {
      // 剪贴板可能被系统或安全策略拒绝：保留弹窗和正文，允许重试或手动复制。
      if (!mounted) return;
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
            onPressed: _copying ? null : _copy,
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: _copying ? null : () => Navigator.of(context).pop(false),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}
