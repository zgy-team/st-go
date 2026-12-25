import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../state/providers.dart';

/// 角色列表：全部角色，点进详情看角色卡与它的聊天记录。
class CharactersPage extends ConsumerWidget {
  const CharactersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chars = ref.watch(charactersProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('角色'),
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
          final sorted = [...list]..sort((a, b) => a.name.compareTo(b.name));
          if (sorted.isEmpty) {
            return const EmptyHint('服务器上还没有角色卡');
          }
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(charactersProvider);
              await ref.read(charactersProvider.future);
            },
            child: ListView.separated(
              itemCount: sorted.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final c = sorted[i];
                final subtitle = c.tags.isNotEmpty
                    ? c.tags.join(' · ')
                    : (c.creator.isNotEmpty ? 'by ${c.creator}' : '');
                return ListTile(
                  leading: CircleAvatar(child: Text(firstChar(c.name))),
                  title: Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: subtitle.isEmpty
                      ? null
                      : Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(
                    '/character?avatar=${Uri.encodeQueryComponent(c.avatar)}',
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
