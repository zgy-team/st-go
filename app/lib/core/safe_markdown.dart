import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_render_assets/st_render_assets.dart';

import 'prose_paragraphs.dart';

/// 正文中 Markdown/HTML 图片被屏蔽时的替代文字。
///
/// 聊天里的同源配图由 bbi_image 槽位和 `ChatImageCache` 单独加载，不能
/// 通过正文语法绕过它们的同源会话、并发和内存限制。
const String blockedMarkdownImageText = '[图片已屏蔽]';

/// 所有正文与角色开场白共用的 Markdown 渲染入口。
///
/// GptMarkdown 默认会为 Markdown 图片、HTML `img` 与 `svg` 创建网络或
/// data URL 图片，并自行解码缓存。这里显式接管图片与 SVG 渲染，避免不可信
/// 文本触发任意外联请求、绕过图片缓存的内存预算，或渲染内嵌 SVG。
/// 角色详情等未经显示管线的来源传 `sanitizeInput` 为 true，先经过 HTML
/// 白名单清洗；阅读器正文已经由 renderDisplay 清洗过，无需重复清洗。
class SafeMarkdown extends StatelessWidget {
  const SafeMarkdown(
    this.data, {
    super.key,
    this.style,
    this.sanitizeInput = false,
    this.paragraphSpacing,
    this.bbiSlotBuilder,
  });

  final String data;
  final TextStyle? style;
  final bool sanitizeInput;

  /// 相邻段落之间的额外空白（逻辑像素）；为空时按正文字号取 1em。
  final double? paragraphSpacing;

  /// 将阅读管线投影出的 BBI 槽位按原段落顺序渲染为受控图片。
  final Widget Function(BuildContext context, int slot)? bbiSlotBuilder;

  @override
  Widget build(BuildContext context) {
    final source = sanitizeInput ? sanitizeHtml(data) : data;
    final fontSize = style?.fontSize ?? 14;
    final blockSpacing = paragraphSpacing ?? fontSize;
    final slotBuilder = bbiSlotBuilder;
    final htmlTags = slotBuilder == null
        ? _safeHtmlTags
        : <String, HtmlTag?>{
            ..._safeHtmlTags,
            'bbislot': HtmlTag.block((context, element) {
              final slot = int.tryParse(element['data-slot'] ?? '');
              if (slot == null) return const SizedBox.shrink();
              return slotBuilder(context, slot);
            }),
          };
    return GptMarkdown(
      formatProseParagraphs(source),
      style: style,
      styleSheet: GptMarkdownStyleSheet(blockSpacing: blockSpacing),
      imageBuilder: (context, imageUrl, width, height) =>
          const _BlockedMarkdownImage(),
      htmlTags: htmlTags,
    );
  }
}

/// 固定实例，避免每次 build 新建 Map 让 GptMarkdown 重新推导 HTML 规则表。
final Map<String, HtmlTag?> _safeHtmlTags = {
  'img': HtmlTag.inline(
    (context, element) => const WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: _BlockedMarkdownImage(),
    ),
  ),
  'svg': HtmlTag.hidden,
};

class _BlockedMarkdownImage extends StatelessWidget {
  const _BlockedMarkdownImage();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      blockedMarkdownImageText,
      style: TextStyle(
        color: theme.colorScheme.onSurfaceVariant,
        fontStyle: FontStyle.italic,
      ),
    );
  }
}
