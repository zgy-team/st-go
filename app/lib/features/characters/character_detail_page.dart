import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

/// 角色详情：角色卡字段 + 该角色的全部聊天记录。
class CharacterDetailPage extends ConsumerWidget {
  const CharacterDetailPage({super.key, required this.avatar});

  final String avatar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cards = ref.watch(charactersProvider).asData?.value ?? const [];
    CharacterCard? card;
    for (final c in cards) {
      if (c.avatar == avatar) {
        card = c;
        break;
      }
    }
    final chats = ref.watch(characterChatsProvider(avatar));
    final theme = Theme.of(context);

    void refresh() {
      ref.invalidate(charactersProvider);
      ref.invalidate(characterChatsProvider(avatar));
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(card?.name ?? avatar),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: refresh,
          ),
        ],
      ),
      body: chats.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetry(
          message: e is StException ? e.userMessage : '$e',
          onRetry: refresh,
        ),
        data: (list) {
          final sorted = [...list]
            ..sort((a, b) => b.lastMes.compareTo(a.lastMes));
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(characterChatsProvider(avatar));
              await ref.read(characterChatsProvider(avatar).future);
            },
            child: ListView(
              children: [
                if (card != null) _CardHeader(card: card),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    '聊天记录（${sorted.length}）',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (sorted.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: EmptyHint('这个角色还没有聊天记录', icon: Icons.chat_bubble_outline),
                  )
                else
                  for (final c in sorted)
                    ListTile(
                      leading: const Icon(Icons.chat_bubble_outline),
                      title: Text(
                        c.fileId,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${c.chatItems} 楼 · ${formatDateTime(c.lastMes)}\n${c.mes}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      iconColor: theme.colorScheme.primary,
                      isThreeLine: true,
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push(
                        '/chat?avatar=${Uri.encodeQueryComponent(avatar)}'
                        '&chat=${Uri.encodeQueryComponent(c.fileName)}',
                      ),
                    ),
                const SizedBox(height: 24),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CardHeader extends StatelessWidget {
  const _CardHeader({required this.card});

  final CharacterCard card;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const mkStyle = TextStyle(fontSize: 14, height: 1.45);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 24,
                child: Text(
                  firstChar(card.name),
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(card.name, style: theme.textTheme.titleLarge),
                    if (card.creator.isNotEmpty || card.characterVersion.isNotEmpty)
                      Text(
                        [
                          if (card.creator.isNotEmpty) 'by ${card.creator}',
                          if (card.characterVersion.isNotEmpty)
                            'v${card.characterVersion}',
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (card.tags.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in card.tags) Chip(label: Text(t)),
              ],
            ),
          ],
          if (card.description.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(card.description, style: mkStyle),
          ],
          if (card.personality.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('性格：${card.personality}', style: mkStyle),
          ],
          if (card.firstMes.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('开场白', style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            GptMarkdown(card.firstMes, style: mkStyle),
          ],
        ],
      ),
    );
  }
}
