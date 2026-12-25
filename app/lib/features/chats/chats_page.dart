import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

/// 对话列表：按最近聊天时间排角色，点进去直接开最近一次聊天。
class ChatsPage extends ConsumerWidget {
  const ChatsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chars = ref.watch(charactersProvider);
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
      body: chars.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetry(
          message: e is StException ? e.userMessage : '$e',
          onRetry: () => ref.invalidate(charactersProvider),
        ),
        data: (list) {
          final sorted = [...list]
            ..sort((a, b) => b.dateLastChat.compareTo(a.dateLastChat));
          if (sorted.isEmpty) {
            return const EmptyHint('还没有角色，去「角色」页刷新看看', icon: Icons.people_outline);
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
