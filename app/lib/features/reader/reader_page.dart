import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

/// 阅读器：先显示本地缓存，再拉最新快照（替换并落盘）。
class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({super.key, required this.avatar, required this.chat});

  final String avatar;
  final String chat;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage> {
  List<ChatMessage>? _messages;
  int _fetchedAt = 0;
  bool _fromCache = false;
  bool _loadingFresh = true;
  StException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    setState(() => _loadingFresh = true);

    try {
      final cached = await repo.cachedChat(widget.avatar, widget.chat);
      if (!mounted) return;
      if (cached != null) {
        setState(() {
          _messages = cached.messages;
          _fetchedAt = cached.fetchedAt;
          _fromCache = true;
          _error = null;
        });
      }
    } on Object {
      // 本地缓存读失败（如损坏行）当没有缓存，继续走网络刷新。
      if (!mounted) return;
    }

    try {
      final fresh = await repo.fetchChat(widget.avatar, widget.chat);
      if (!mounted) return;
      setState(() {
        _messages = fresh;
        _fetchedAt = DateTime.now().millisecondsSinceEpoch;
        _fromCache = false;
        _error = null;
        _loadingFresh = false;
      });
    } on StException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loadingFresh = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = StException(StChannel.protocol, 'BAD_RESPONSE', detail: '$e');
        _loadingFresh = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.chat.endsWith('.jsonl')
        ? widget.chat.substring(0, widget.chat.length - 6)
        : widget.chat;
    final messages = _messages;

    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _loadingFresh ? null : _load,
          ),
        ],
        bottom: _loadingFresh
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: messages == null
          ? (_error == null
                ? const Center(child: CircularProgressIndicator())
                : ErrorRetry(message: _error!.userMessage, onRetry: _load))
          : Column(
              children: [
                if (_error != null)
                  _Banner(
                    text: '刷新失败：${_error!.userMessage}（显示的是本地缓存）',
                    onRetry: _load,
                  ),
                if (_error == null && _fromCache)
                  _Banner(
                    text: '离线缓存 · 更新于 ${formatDateTime(_fetchedAt)}',
                  ),
                Expanded(
                  child: messages.isEmpty
                      ? const EmptyHint('这个聊天还没有消息')
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: messages.length,
                          itemBuilder: (context, i) =>
                              _MessageTile(message: messages[i]),
                        ),
                ),
              ],
            ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, this.onRetry});

  final String text;
  final VoidCallback? onRetry;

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
              child: Text(text, style: TextStyle(color: scheme.onSecondaryContainer)),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.isUser;
    final scheme = theme.colorScheme;
    final bg = isUser ? scheme.primaryContainer : scheme.surfaceContainerHighest;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.86;
    const mkStyle = TextStyle(fontSize: 15, height: 1.45);

    return Padding(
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
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(14),
                  topRight: const Radius.circular(14),
                  bottomLeft: Radius.circular(isUser ? 14 : 4),
                  bottomRight: Radius.circular(isUser ? 4 : 14),
                ),
              ),
              child: message.mes.trim().isEmpty
                  ? const SizedBox.shrink()
                  : GptMarkdown(message.mes, style: mkStyle),
            ),
          ),
        ],
      ),
    );
  }
}
