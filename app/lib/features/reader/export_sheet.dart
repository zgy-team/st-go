import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:st_protocol/st_protocol.dart';

import 'export.dart';

/// 分享文件的方式；默认交给系统分享面板，测试可注入。
typedef ShareFileCallback = Future<void> Function(String path, String name);

/// 导出确认对话框：必须勾选「可以离开手机」才允许复制/保存/分享。
Future<void> showExportDialog(
  BuildContext context, {
  required String characterName,
  required List<ChatMessage> messages,
  ShareFileCallback? shareFile,
  bool Function()? canExport,
  Listenable? invalidation,
}) {
  // 确认弹窗中的预览、字符数和最终写出的文件必须来自同一份快照，
  // 避免后台列表在确认期间变化导致“确认的内容”和“导出的内容”不一致。
  final snapshot = List<ChatMessage>.unmodifiable(messages);
  return showDialog<void>(
    context: context,
    builder: (_) => _ExportDialog(
      characterName: characterName,
      messages: snapshot,
      shareFile: shareFile,
      canExport: canExport,
      invalidation: invalidation,
    ),
  );
}

Future<void> _shareWithSystem(String path, String name, String mime) async {
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(path, name: name, mimeType: mime)],
      subject: name,
    ),
  );
}

class _ExportDialog extends StatefulWidget {
  const _ExportDialog({
    required this.characterName,
    required this.messages,
    this.shareFile,
    this.canExport,
    this.invalidation,
  });

  final String characterName;
  final List<ChatMessage> messages;
  final ShareFileCallback? shareFile;
  final bool Function()? canExport;
  final Listenable? invalidation;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  ChatExportFormat _format = ChatExportFormat.md;
  bool _includeDates = true;
  bool _confirmed = false;
  bool _busy = false;
  String _saveError = '';
  String? _cachedContent;
  ChatExportFormat? _cachedFormat;
  bool? _cachedIncludeDates;
  List<ChatMessage>? _cachedMessages;
  String? _cachedCharacterName;

  bool get _allowed => widget.canExport?.call() ?? true;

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
    setState(() {});
    if (!_allowed && !_busy) Navigator.of(context).maybePop();
  }

  bool _ensureAllowed() {
    if (_allowed) return true;
    if (mounted && !_busy) Navigator.of(context).maybePop();
    return false;
  }

  void _abortRevoked() {
    if (!mounted) return;
    _busy = false;
    Navigator.of(context).pop();
  }

  String get _content {
    final cached = _cachedContent;
    if (cached != null &&
        _cachedFormat == _format &&
        _cachedIncludeDates == _includeDates &&
        identical(_cachedMessages, widget.messages) &&
        _cachedCharacterName == widget.characterName) {
      return cached;
    }
    _cachedFormat = _format;
    _cachedIncludeDates = _includeDates;
    _cachedMessages = widget.messages;
    _cachedCharacterName = widget.characterName;
    return _cachedContent = buildExport(
      _format,
      characterName: widget.characterName,
      messages: widget.messages,
      includeDates: _includeDates,
    );
  }

  Future<void> _copy() async {
    if (_busy || !_ensureAllowed()) return;
    final messenger = ScaffoldMessenger.of(context);
    final content = _content;
    setState(() {
      _busy = true;
      _saveError = '';
    });
    try {
      await Clipboard.setData(ClipboardData(text: content));
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已复制 ${_format.name.toUpperCase()}（${widget.messages.length} 楼）',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = '复制失败：$e';
        });
      }
    }
  }

  Future<void> _save() async {
    if (_busy || !_ensureAllowed()) return;
    final messenger = ScaffoldMessenger.of(context);
    final content = _content;
    setState(() {
      _busy = true;
      _saveError = '';
    });
    try {
      final dir = await getApplicationDocumentsDirectory();
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      final out = Directory('${dir.path}/exports');
      await out.create(recursive: true);
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      final file = File(
        '${out.path}/${exportFileName(_format, characterName: widget.characterName, includeDates: _includeDates)}',
      );
      await file.writeAsString(content, flush: true);
      if (!mounted) return;
      if (!_allowed) {
        try {
          await file.delete();
        } on Object {
          // 会话失效后的导出文件清理失败不应覆盖“取消导出”的结果。
        }
        _abortRevoked();
        return;
      }
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text('已导出到 ${file.path}')));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = '导出失败：$e';
        });
      }
    }
  }

  Future<void> _share() async {
    if (_busy || !_ensureAllowed()) return;
    final messenger = ScaffoldMessenger.of(context);
    final content = _content;
    setState(() {
      _busy = true;
      _saveError = '';
    });
    try {
      final dir = await getTemporaryDirectory();
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      final out = Directory('${dir.path}/exports');
      await out.create(recursive: true);
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      final name = exportFileName(
        _format,
        characterName: widget.characterName,
        includeDates: _includeDates,
      );
      final file = File('${out.path}/$name');
      await file.writeAsString(content, flush: true);
      if (!mounted) return;
      if (!_allowed) {
        try {
          await file.delete();
        } on Object {
          // 会话失效后的临时文件清理失败不应覆盖“取消导出”的结果。
        }
        _abortRevoked();
        return;
      }
      final share =
          widget.shareFile ??
          (String p, String n) =>
              _shareWithSystem(p, n, exportMimeType(_format));
      await share(file.path, name);
      if (!mounted) return;
      if (!_allowed) {
        _abortRevoked();
        return;
      }
      Navigator.of(context).pop();
      messenger.showSnackBar(const SnackBar(content: Text('已交给系统分享')));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = '分享失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('导出聊天'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<ChatExportFormat>(
                segments: const [
                  ButtonSegment(value: ChatExportFormat.md, label: Text('MD')),
                  ButtonSegment(
                    value: ChatExportFormat.txt,
                    label: Text('TXT'),
                  ),
                  ButtonSegment(
                    value: ChatExportFormat.json,
                    label: Text('JSON'),
                  ),
                ],
                selected: {_format},
                onSelectionChanged: _busy || !_allowed
                    ? null
                    : (s) => setState(() => _format = s.first),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _includeDates,
                onChanged: _busy || !_allowed
                    ? null
                    : (v) => setState(() => _includeDates = v ?? true),
                title: const Text('包含时间戳'),
              ),
              Text(
                '共 ${widget.messages.length} 楼 · ${_content.length} 字符',
                style: TextStyle(color: scheme.outline, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Text(
                '导出文件包含完整聊天正文。文件只存在本机，不上传；离开手机前请自行脱敏。',
                style: TextStyle(color: scheme.outline, fontSize: 12),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _confirmed,
                onChanged: _busy || !_allowed
                    ? null
                    : (v) => setState(() => _confirmed = v ?? false),
                title: const Text('我确认这份内容可以离开手机'),
              ),
              if (!_allowed)
                Text(
                  '账号或会话已变化，此导出已失效。',
                  style: TextStyle(color: scheme.error, fontSize: 12),
                ),
              if (_saveError.isNotEmpty)
                Text(
                  _saveError,
                  style: TextStyle(color: scheme.error, fontSize: 12),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: !_confirmed || _busy || !_allowed ? null : _copy,
            child: const Text('复制'),
          ),
          FilledButton.tonal(
            onPressed: !_confirmed || _busy || !_allowed ? null : _share,
            child: const Text('分享'),
          ),
          FilledButton(
            onPressed: !_confirmed || _busy || !_allowed ? null : _save,
            child: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('导出到文件'),
          ),
        ],
      ),
    );
  }
}
