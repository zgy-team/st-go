import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/providers.dart';
import 'format.dart';

/// 角色头像：拉到缩略图就圆形显示，拉不到/加载中退回首字占位。
class CharacterAvatar extends ConsumerWidget {
  const CharacterAvatar({
    super.key,
    required this.avatar,
    required this.name,
    this.radius = 20,
  });

  final String avatar;
  final String name;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cache = ref.watch(avatarCacheProvider);
    return FutureBuilder<Uint8List?>(
      future: cache.load(avatar),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes != null && bytes.isNotEmpty) {
          return ClipOval(
            child: Image.memory(
              bytes,
              width: radius * 2,
              height: radius * 2,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  CircleAvatar(radius: radius, child: Text(firstChar(name))),
            ),
          );
        }
        return CircleAvatar(radius: radius, child: Text(firstChar(name)));
      },
    );
  }
}
