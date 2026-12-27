import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/filters.dart';
import '../../core/format.dart';
import '../../core/reading_progress.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

void _openChat(
  BuildContext context, {
  required String avatar,
  required String chat,
  bool latest = false,
}) {
  context.push(
    '/chat?avatar=${Uri.encodeQueryComponent(avatar)}'
    '&chat=${Uri.encodeQueryComponent(chat)}'
    '${latest ? '&latest=1' : ''}',
  );
}

/// 对话列表：按最近聊天时间排角色，点进去直接开最近一次聊天。
class ChatsPage extends ConsumerStatefulWidget {
  const ChatsPage({super.key});

  @override
  ConsumerState<ChatsPage> createState() => _ChatsPageState();
}

class _ChatsPageState extends ConsumerState<ChatsPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chars = ref.watch(charactersProvider);
    final repo = ref.watch(repositoryProvider);
    final recent =
        ref.watch(recentReadingProgressProvider).asData?.value ??
        const <ReadingProgress>[];
    final query = _search.text.trim();
    final lowerQuery = query.toLowerCase();
    return Scaffold(
      appBar: AppBar(
        title: const Text('对话'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              ref.invalidate(charactersProvider);
              ref.invalidate(recentReadingProgressProvider);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                hintText: '搜索角色名或聊天名',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除',
                        icon: const Icon(Icons.clear),
                        onPressed: () => setState(_search.clear),
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Expanded(
            child: chars.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => ErrorRetry(
                message: e is StException ? e.userMessage : '$e',
                onRetry: () => ref.invalidate(charactersProvider),
              ),
              data: (list) {
                final sorted = [...filterChats(list, query)]
                  ..sort((a, b) => b.dateLastChat.compareTo(a.dateLastChat));
                final byAvatar = {for (final c in list) c.avatar: c};
                final recentItems =
                    <({CharacterCard card, ReadingProgress p})>[];
                final seen = <String>{};
                for (final p in recent) {
                  // 只展示当前服务器、已认证账号仍存在的角色对应的真实聊天；
                  // 不把上一账号或已删除角色的本地记录带进列表。
                  if (repo == null ||
                      p.baseUrl != repo.baseUrl ||
                      p.account != repo.account) {
                    continue;
                  }
                  final card = byAvatar[p.avatar];
                  if (card == null) continue;
                  if (query.isNotEmpty &&
                      !card.name.toLowerCase().contains(lowerQuery) &&
                      !p.chat.toLowerCase().contains(lowerQuery)) {
                    continue;
                  }
                  if (!seen.add('${p.avatar}\u0000${p.chat}')) continue;
                  recentItems.add((card: card, p: p));
                }
                final progressByChat = <String, ReadingProgress>{
                  for (final item in recentItems)
                    if (item.card.chat != null &&
                        normalizeChatName(item.card.chat!) == item.p.chat)
                      '${item.p.avatar}\u0000${item.p.chat}': item.p,
                };
                if (sorted.isEmpty && recentItems.isEmpty) {
                  return query.isEmpty
                      ? const EmptyHint(
                          '还没有角色，去「角色」页刷新看看',
                          icon: Icons.people_outline,
                        )
                      : const EmptyHint('没有匹配的对话');
                }
                return RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(charactersProvider);
                    ref.invalidate(recentReadingProgressProvider);
                    await ref.read(charactersProvider.future);
                  },
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      if (recentItems.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                          child: Row(
                            children: [
                              Icon(
                                Icons.history,
                                size: 18,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '最近阅读',
                                style: Theme.of(context).textTheme.labelLarge,
                              ),
                            ],
                          ),
                        ),
                        for (final item in recentItems) ...[
                          _RecentReadingTile(card: item.card, progress: item.p),
                          const Divider(height: 1),
                        ],
                        if (sorted.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                            child: Text(
                              '全部对话',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                      ],
                      for (var i = 0; i < sorted.length; i++) ...[
                        _ChatTile(
                          card: sorted[i],
                          progress: sorted[i].chat == null
                              ? null
                              : progressByChat['${sorted[i].avatar}\u0000${normalizeChatName(sorted[i].chat!)}'],
                        ),
                        if (i < sorted.length - 1) const Divider(height: 1),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 最近读过的实际聊天：主操作为继续上次位置，次操作为显式最新回复。
class _RecentReadingTile extends StatelessWidget {
  const _RecentReadingTile({required this.card, required this.progress});

  final CharacterCard card;
  final ReadingProgress progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final floor = progress.floorIndex >= 0 ? progress.floorIndex + 1 : 0;
    final total = progress.totalFloors >= 0 ? progress.totalFloors : 0;
    final position = progress.stableIdentity
        ? '读到第 $floor 楼 / 共 $total 楼'
        : '附近位置（原楼层可能已变化）';
    return Padding(
      key: ValueKey('recent-reading-${progress.avatar}-${progress.chat}'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(child: Text(firstChar(card.name))),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      progress.chat,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    Text(
                      '$position · ${formatDateTime(progress.savedAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 52, top: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton.tonal(
                  key: ValueKey(
                    'recent-resume-${progress.avatar}-${progress.chat}',
                  ),
                  onPressed: () => _openChat(
                    context,
                    avatar: progress.avatar,
                    chat: progress.chat,
                  ),
                  child: const Text('继续阅读'),
                ),
                TextButton(
                  key: ValueKey(
                    'recent-latest-${progress.avatar}-${progress.chat}',
                  ),
                  onPressed: () => _openChat(
                    context,
                    avatar: progress.avatar,
                    chat: progress.chat,
                    latest: true,
                  ),
                  child: const Text('最新回复'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.card, this.progress});

  final CharacterCard card;
  final ReadingProgress? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasChat = card.chat != null && card.chat!.isNotEmpty;
    final subtitle = hasChat
        ? '${formatDateTime(card.dateLastChat)} · ${card.chat}'
        : '还没有聊天';
    return ListTile(
      leading: CircleAvatar(child: Text(firstChar(card.name))),
      title: Text(card.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: progress == null
          ? const Icon(Icons.chevron_right)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('chat-latest-${card.avatar}-${progress!.chat}'),
                  tooltip: '打开最新回复',
                  icon: const Icon(Icons.vertical_align_bottom),
                  onPressed: () => _openChat(
                    context,
                    avatar: card.avatar,
                    chat: card.chat!,
                    latest: true,
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
      onTap: () {
        if (hasChat) {
          _openChat(context, avatar: card.avatar, chat: card.chat!);
        } else {
          context.push(
            '/character?avatar=${Uri.encodeQueryComponent(card.avatar)}',
          );
        }
      },
    );
  }
}
