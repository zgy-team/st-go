import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/filters.dart';
import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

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
    final query = _search.text.trim();
    return Scaffold(
      appBar: AppBar(
        title: const Text('对话'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(charactersProvider),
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
                if (sorted.isEmpty) {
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
                    await ref.read(charactersProvider.future);
                  },
                  child: ListView.separated(
                    itemCount: sorted.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) => _ChatTile(card: sorted[i]),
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

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.card});

  final CharacterCard card;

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
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        if (hasChat) {
          context.push(
            '/chat?avatar=${Uri.encodeQueryComponent(card.avatar)}'
            '&chat=${Uri.encodeQueryComponent(card.chat!)}',
          );
        } else {
          context.push(
            '/character?avatar=${Uri.encodeQueryComponent(card.avatar)}',
          );
        }
      },
    );
  }
}
