/// 消息显示投影管线（M1.5）。
///
/// 顺序与 st-remote / SillyTavern 1.19 对齐：
/// 正文标签投影 → 隐藏配图提示标签 → 显示正则 → 移除正文标签标记
/// → 文档隔离 → HTML 白名单清洗 → 输出渲染模式。
library;

import 'html_sanitizer.dart';
import 'reader_tags.dart';
import 'display_regex.dart';

/// 渲染器版本进入缓存 key；规则语义变化时必须递增。
const String rendererVersion = 'm1.6.2';

const String missingBodyHint = '这楼没有完整的 <content> 标签。点顶部「正文」可更换标签。';

enum DisplayRenderMode { markdown, html }

class DisplayRequest {
  const DisplayRequest({
    required this.rawText,
    required this.name,
    required this.characterName,
    this.userName = '你',
    this.isUser = false,
    this.isSystem = false,
    this.extraType = '',
    this.depth,
    this.placement,
    this.readerTags = defaultReaderTags,
    this.regex = const DisplayRegexConfig(),
    this.swipeIndex = 0,
    this.chatKey = '',
  });

  final String rawText;
  final String name;
  final String characterName;
  final String userName;
  final bool isUser;
  final bool isSystem;
  final String extraType;

  /// 楼层深度：0 是最新非系统消息；null 表示系统消息/不参与深度过滤。
  final int? depth;

  /// 显式覆盖正文投影阶段使用的 placement；为空时由 [resolvedPlacement] 推导。
  final int? placement;
  final List<String> readerTags;
  final DisplayRegexConfig regex;
  final int swipeIndex;
  final String chatKey;

  int get resolvedPlacement {
    if (placement != null) return placement!;
    if (isUser) return regexPlacementUserInput;
    if (extraType == 'narrator') return regexPlacementSlashCommand;
    return regexPlacementAiOutput;
  }
}

class DisplayResult {
  const DisplayResult({
    required this.text,
    required this.mode,
    required this.cacheKey,
    this.missingBody = false,
  });

  final String text;
  final DisplayRenderMode mode;

  /// 只依赖输入内容、渲染规则和渲染器版本，可用于按楼层缓存。
  final String cacheKey;
  final bool missingBody;

  bool get isEmpty => text.trim().isEmpty;
}

/// 将成对的 `<bbi_image ...>...</bbi_image>` 替换为配图槽位；未配对的标签
/// 只移除标签本身，保留其间文本（防止残缺标签把正文吞掉）。
final RegExp _bbiPairedPattern = RegExp(
  r'<bbi_image\b[^>]*>[\s\S]*?</bbi_image\s*>',
  caseSensitive: false,
);
final RegExp _bbiTagPattern = RegExp(
  r'</?bbi_image\b[^>]*>',
  caseSensitive: false,
);
final RegExp _htmlDocumentStartPattern = RegExp(
  r'^<(?:!doctype|html|body|div|table|section|article|main)\b',
  caseSensitive: false,
);
final RegExp _htmlBlockPattern = RegExp(
  r'<(?:div|p|table|ul|ol|blockquote|details|section|article|main|h[1-6])\b',
  caseSensitive: false,
);

String hideImageTagPrompt(String text) {
  // 标签正则忽略大小写；快速路径也必须识别大小写变体，否则用户/系统楼
  // 或正则注入的大写 <BBI_IMAGE> 会绕过槽位替换并把 prompt 文本显示出来。
  if (!_bbiTagPattern.hasMatch(text)) return text;
  var out = text.replaceAll(_bbiPairedPattern, '<div data-bbi-slot=""></div>');
  out = out.replaceAll(_bbiTagPattern, '');
  return out;
}

bool _looksLikeHtml(String text) {
  final trimmed = text.trimLeft();
  if (_htmlDocumentStartPattern.hasMatch(trimmed)) {
    return true;
  }
  return _htmlBlockPattern.hasMatch(text);
}

/// 核心纯函数：把一层消息渲染为安全的显示文档。
DisplayResult renderDisplay(DisplayRequest request) {
  final raw = request.rawText;
  final characterName = request.characterName.isEmpty
      ? request.name
      : request.characterName;
  final userName = request.userName.isEmpty ? '你' : request.userName;

  String source;
  var missingBody = false;
  if (request.isUser || request.isSystem) {
    source = raw;
  } else {
    // 成对配图提示在进入正文投影前先替换为槽位，提示正文不会显示。
    final inspection = inspectReaderText(
      hideImageTagPrompt(raw),
      tags: request.readerTags,
    );
    final projected = inspection.text;
    if (projected == null) {
      source = missingBodyHintFor(
        request.readerTags,
        reason: inspection.reason,
      );
      missingBody = true;
    } else {
      source = projected;
    }
  }

  String text;
  if (missingBody) {
    text = source;
  } else {
    text = hideImageTagPrompt(source);
    text = request.regex.apply(
      text,
      placement: request.resolvedPlacement,
      depth: request.isSystem ? null : request.depth,
      characterName: characterName,
      userName: userName,
      isMarkdown: true,
    );
    if (!request.isUser && !request.isSystem) {
      text = unwrapReaderTags(text, request.readerTags);
    }
    text = hideImageTagPrompt(text);
    text = projectDocuments(text, (source) {
      if (isFullHtmlDocument(source)) {
        final body = passiveDocumentBody(source);
        if (body.isEmpty) return '\n\n> $omittedDocument\n\n';
        return '\n\n<div class="st-document">${sanitizeHtml(body)}</div>\n\n';
      }
      if (isInteractiveHtmlFragment(source, 'html')) {
        return '\n\n> $omittedDocument\n\n';
      }
      return '\n\n> $omittedDocument\n\n';
    });
    if (text.trim().isEmpty) {
      text = '';
    }
  }

  final mode = !missingBody && _looksLikeHtml(text)
      ? DisplayRenderMode.html
      : DisplayRenderMode.markdown;
  final safeText = missingBody
      ? text
      : mode == DisplayRenderMode.html
      ? sanitizeHtml(text)
      : _sanitizeMarkdownSources(text);

  final key = computeRenderKey(request, safeText, mode);
  return DisplayResult(
    text: safeText,
    mode: mode,
    cacheKey: key,
    missingBody: missingBody,
  );
}

String _readerTagDisplayLabel(List<String> tags) {
  final cleaned = <String>[];
  for (final raw in tags) {
    var name = raw.trim().toLowerCase();
    if (name.startsWith('<')) name = name.substring(1);
    if (name.endsWith('>')) name = name.substring(0, name.length - 1);
    if (name.isEmpty || cleaned.contains(name)) continue;
    cleaned.add(name);
  }
  if (cleaned.isEmpty) cleaned.add('content');
  return cleaned.map((name) => '<$name>').join('、');
}

/// 按当前生效的正文标签与诊断原因生成缺失提示；不回显任何原始正文。
String missingBodyHintFor(List<String> tags, {ReaderTextReason? reason}) {
  final label = _readerTagDisplayLabel(tags);
  switch (reason) {
    case ReaderTextReason.unclosed:
      return '已识别正文标签 $label，但尚未完整闭合。等待电脑端补全，或点顶部「正文」更换标签。';
    case ReaderTextReason.hidden:
      return '检测到 $label 的字样，但位于隐藏块、代码示例或转义文本内。点顶部「正文」核对外层标签。';
    case ReaderTextReason.empty:
      return '检测到完整的 $label，但过滤后正文为空。点顶部「正文」可更换标签。';
    case ReaderTextReason.absent:
    case null:
      return '这楼没有完整的 $label 标签。点顶部「正文」可更换标签。';
  }
}

/// Markdown 模式仍可能夹带原始 HTML：清洗危险标签/属性，再交给 GptMarkdown。
String _sanitizeMarkdownSources(String text) {
  if (!text.contains('<')) return text;
  // 安全展示已清洗的 HTML 标签，同时保留 Markdown 语法。
  return sanitizeHtml(text);
}

/// 稳定缓存 key：聊天 + 楼层内容 + swipe + 深度 + 标签 + 正则/渲染器版本。
String computeRenderKey(
  DisplayRequest request,
  String rendered,
  DisplayRenderMode mode,
) {
  final buffer = StringBuffer(_inputFingerprint(request))
    ..write('|')
    ..write(mode.name)
    ..write('|')
    ..write(rendered);
  final h = fnv1a64(buffer.toString());
  return h;
}

/// 只依赖渲染输入（不含输出）的 key，用于渲染前命中窗口缓存。
String computeRequestKey(DisplayRequest request) =>
    fnv1a64(_inputFingerprint(request));

/// 当前请求的 depth 是否会改变显示结果（并因此必须进入缓存 key）。
///
/// 非系统楼层 depth 始终为 0..n-1；minDepth 0/-1 对它们不构成过滤，
/// 只有大于 0 的下界或有效的 maxDepth 才真正依赖 depth。
bool depthAffectsRequestKey(DisplayRequest request) =>
    !request.isSystem &&
    request.depth != null &&
    _hasEffectiveDepthFilter(request.regex, request.resolvedPlacement);

String _inputFingerprint(DisplayRequest request) {
  // 只有存在对该请求生效、且带有效深度范围的显示正则时，depth 才影响输出。
  // 普通正则下电脑追加新楼会让所有旧楼 depth 顺移；归一化后旧楼请求 key
  // 不变，RenderCache 命中，不必整屏重算投影/正则。
  final depthRelevant = depthAffectsRequestKey(request);
  final buffer = StringBuffer();
  _writeField(buffer, rendererVersion);
  _writeField(buffer, request.chatKey);
  _writeField(buffer, '${request.swipeIndex}');
  _writeField(
    buffer,
    request.isUser
        ? 'u'
        : request.isSystem
        ? 's'
        : 'a',
  );
  _writeField(buffer, '${request.placement ?? request.resolvedPlacement}');
  _writeField(buffer, depthRelevant ? '${request.depth}' : '-');
  _writeField(buffer, request.extraType);
  _writeField(buffer, '${request.readerTags.length}');
  for (final tag in request.readerTags) {
    _writeField(buffer, tag);
  }
  _writeField(buffer, request.characterName);
  _writeField(buffer, request.userName);
  _writeField(buffer, _regexFingerprint(request.regex));
  _writeField(buffer, request.rawText);
  _writeField(buffer, request.name);
  return buffer.toString();
}

/// 长度前缀编码一个字段，避免用户正文、名字、正则替换文本或 trim 中的
/// `|`/`:`/`\u0001` 等分隔符让两个不同输入拼出相同缓存 key。
void _writeField(StringBuffer buffer, String value) {
  buffer
    ..write(value.length)
    ..write('|')
    ..write(value);
}

bool _hasEffectiveDepthFilter(DisplayRegexConfig regex, int placement) {
  if (regex.disabled) return false;
  for (final s in regex.scripts) {
    if (s.disabled || s.promptOnly || !s.markdownOnly) continue;
    if (!s.placement.contains(placement)) continue;
    // depth>=0 时 minDepth<=0 永不拦截任何楼层（applies 中 depth < min 不成立）。
    if ((s.minDepth != null && s.minDepth! > 0) ||
        (s.maxDepth != null && s.maxDepth! >= 0)) {
      return true;
    }
  }
  return false;
}

String _regexFingerprint(DisplayRegexConfig regex) {
  final b = StringBuffer();
  _writeField(b, regex.disabled ? 'd' : 'e');
  _writeField(b, '${regex.scripts.length}');
  for (final s in regex.scripts) {
    _writeField(b, s.id);
    _writeField(b, s.disabled ? '1' : '0');
    _writeField(b, s.promptOnly ? '1' : '0');
    _writeField(b, s.markdownOnly ? '1' : '0');
    _writeField(b, '${s.placement.length}');
    for (final placement in s.placement) {
      _writeField(b, '$placement');
    }
    _writeField(b, s.minDepth == null ? 'n' : 'i${s.minDepth}');
    _writeField(b, s.maxDepth == null ? 'n' : 'i${s.maxDepth}');
    _writeField(b, '${s.substituteRegex}');
    _writeField(b, s.findRegex);
    _writeField(b, s.replaceString);
    _writeField(b, '${s.trimStrings.length}');
    for (final trim in s.trimStrings) {
      _writeField(b, trim);
    }
  }
  return fnv1a64(b.toString());
}

/// 64-bit FNV-1a（十六进制），用于稳定缓存 key；不是安全哈希。
///
/// Dart VM 的 `int` 是 64 位有符号整数，乘法和位运算按 64 位补码回绕，
/// 因此可以直接做原生 64 位 FNV-1a，输出与无符号 64 位参考实现一致。
/// 不要改回逐字符 `BigInt`：10k 字正文的缓存 key 计算会慢约 60 倍，
/// 滚动/重建时每次缓存命中都会落在 UI isolate 上。
String fnv1a64(String input) {
  var hash = 0xcbf29ce484222325;
  const prime = 0x100000001b3;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash *= prime;
  }
  final hi = (hash >> 32) & 0xFFFFFFFF;
  final lo = hash & 0xFFFFFFFF;
  return hi.toRadixString(16).padLeft(8, '0') +
      lo.toRadixString(16).padLeft(8, '0');
}

/// 依据整份快照计算非系统楼层 depth（0 是最新）。
///
/// 返回值与 `messages` 等长，系统消息对应 null。
List<int?> computeDepths(List<({bool isSystem})> messages) {
  final nonSystem = <int>[];
  for (var i = 0; i < messages.length; i++) {
    if (!messages[i].isSystem) nonSystem.add(i);
  }
  final result = List<int?>.filled(messages.length, null);
  for (var j = 0; j < nonSystem.length; j++) {
    result[nonSystem[j]] = nonSystem.length - j - 1;
  }
  return result;
}
