/// 正文标签投影（与 SillyTavern 1.19 reader tags 语义对齐的纯 Dart 实现）。
///
/// 原始消息永远保留；这里只生成用于显示的派生文本。标签解析会跳过代码围栏、
/// 行内代码与 HTML 注释，避免把示例里的 `<content>` 当成真实正文边界。
library;

import 'dart:collection';

const List<String> defaultReaderTags = ['content'];

const Set<String> thoughtTags = {
  'think',
  'thinking',
  'thought',
  'reasoning',
  'analysis',
  'prex',
  'cot',
  'internal',
  'secret_note',
  'bbi_image',
};

const Set<String> droppedTags = {
  ...thoughtTags,
  'script',
  'style',
  'template',
  'iframe',
  'object',
  'embed',
  'textarea',
  'xmp',
};

const Set<String> rawTextTags = {'script', 'style', 'textarea', 'xmp'};

// 正文标签投影每个楼层都会走，正则与按标签展开的模式必须复用；不要在热路径
// 函数体内构造 RegExp（回归见 render_hotpath_hygiene_test.dart）。
final RegExp _tagName = RegExp(r'^[a-z][a-z0-9_:-]*$');
final RegExp _tagSeparatorPattern = RegExp(r'[\s,，、;；]+');
final RegExp _tagAngleWrapperPattern = RegExp(r'^<|>$');
final RegExp _tagCleanPattern = RegExp(r'[^a-z0-9_:-]');
final RegExp _flushVisibleMarkupPattern = RegExp(
  r'<(?:img|hr)\b',
  caseSensitive: false,
);
final RegExp _rawTextOpenPattern = RegExp(
  r'<(script|style|textarea|xmp)(?=[\s/>])',
  caseSensitive: false,
);
final Map<String, RegExp> _rawTextClosePatterns = {
  for (final name in rawTextTags)
    name: RegExp('</$name\\s*>', caseSensitive: false),
};
final RegExp _closingTagPattern = RegExp(r'</\s*([A-Za-z][A-Za-z0-9:_-]*)\s*>');
final RegExp _openingTagPattern = RegExp(
  r'''<([A-Za-z][A-Za-z0-9:_-]*)((?:[^<>"']|"[^"]*"|'[^']*')*)>''',
);

class _UnwrapPatterns {
  const _UnwrapPatterns(this.adjacent, this.marker);

  final List<RegExp> adjacent;
  final RegExp marker;
}

final LinkedHashMap<String, _UnwrapPatterns> _unwrapPatternCache =
    LinkedHashMap();
const int _maxUnwrapPatternEntries = 32;

/// 按清理后的标签列表复用 unwrap 所需的动态正则；命中时不创建 RegExp。
_UnwrapPatterns _unwrapPatternsFor(List<String> selected) {
  final key = selected.join('\u0001');
  final hit = _unwrapPatternCache.remove(key);
  if (hit != null) {
    _unwrapPatternCache[key] = hit;
    return hit;
  }
  final names = <String>{...selected, ...thoughtTags}.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final escaped = names.map(RegExp.escape).join('|');
  final patterns = _UnwrapPatterns([
    for (final tag in selected)
      RegExp(
        '</$tag(?:\\s[^>]*)?>\\s*(?=<$tag(?:\\s|>))',
        caseSensitive: false,
      ),
  ], RegExp('</?(?:$escaped)(?=[\\s/>])[^>]*>', caseSensitive: false));
  if (_unwrapPatternCache.length >= _maxUnwrapPatternEntries) {
    _unwrapPatternCache.remove(_unwrapPatternCache.keys.first);
  }
  _unwrapPatternCache[key] = patterns;
  return patterns;
}

/// 解析用户填写的正文标签列表；保留顺序与去重。
///
/// 空白、逗号、顿号、分号都可作为分隔符；允许 `content` 或 `<content>`。
/// 空列表、危险标签（script/think 等）或非法名称返回 null，由调用方回退默认值。
List<String>? parseReaderTags(String value) {
  final parts = value
      .split(_tagSeparatorPattern)
      .map(
        (e) => e.trim().replaceAll(_tagAngleWrapperPattern, '').toLowerCase(),
      )
      .where((e) => e.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;
  final seen = <String>{};
  final result = <String>[];
  for (final part in parts) {
    if (part.length > 24 || !_tagName.hasMatch(part)) return null;
    if (droppedTags.contains(part)) return null;
    if (seen.add(part)) result.add(part);
  }
  return result;
}

String _cleanTagName(String name) =>
    name.toLowerCase().replaceAll(_tagCleanPattern, '');

/// 把正文标签相关的标记从文本里移除，保留其它正则产出的 markup。
String unwrapReaderTags(String text, List<String> tags) {
  if (tags.isEmpty || text.isEmpty) return text;
  var out = text;
  // 同一正文标签相邻的闭/开标签之间补空行，避免楼层拼接。
  final selected = tags.map(_cleanTagName).where((e) => e.isNotEmpty).toList();
  final patterns = _unwrapPatternsFor(selected);
  for (final pattern in patterns.adjacent) {
    out = out.replaceAllMapped(
      pattern,
      (m) => '${m.group(0)!.trimRight()}\n\n',
    );
  }
  return out.replaceAll(patterns.marker, '');
}

/// 从原始消息投影显示正文；找不到任何选中标签内内容时返回 null。
String? projectReaderText(String raw, {List<String> tags = defaultReaderTags}) {
  final selectedNames = tags.map((e) => e.toLowerCase()).toSet();
  final out = StringBuffer();
  final part = StringBuffer();
  final selected = <String>[];
  final hidden = <({String name, bool scaffold})>[];
  var hasContent = false;
  var visibleBuffer = '';
  var i = 0;
  final n = raw.length;

  bool isTagStart(int at) {
    if (at >= n) return false;
    if (raw[at] != '<') return false;
    if (raw.startsWith('<!--', at)) return true;
    if (at + 1 >= n) return false;
    final c = raw[at + 1];
    return (c.codeUnitAt(0) >= 65 && c.codeUnitAt(0) <= 90) ||
        (c.codeUnitAt(0) >= 97 && c.codeUnitAt(0) <= 122) ||
        c == '/' ||
        c == '!';
  }

  void flushSelected() {
    if (selected.isNotEmpty) return;
    final body = part.toString();
    if (visibleBuffer.trim().isNotEmpty ||
        _flushVisibleMarkupPattern.hasMatch(body)) {
      out.write(body);
      hasContent = true;
    }
    part.clear();
    visibleBuffer = '';
  }

  while (i < n) {
    // 代码围栏 / 行内代码：整体视为普通文本，不解析其中标签。
    if (raw.startsWith('```', i) || raw.startsWith('~~~', i)) {
      final fence = raw.substring(i, i + 3);
      final lineEnd = raw.indexOf('\n', i);
      var close = raw.indexOf('\n$fence', lineEnd < 0 ? i + 3 : lineEnd);
      int end;
      if (close < 0) {
        end = n;
      } else {
        final after = raw.indexOf('\n', close + 1);
        end = after < 0 ? n : after + 1;
      }
      final chunk = raw.substring(i, end);
      i = end;
      if (hidden.isNotEmpty) continue;
      if (selected.isNotEmpty) {
        part.write(chunk);
        visibleBuffer += chunk;
      }
      continue;
    }
    if (raw[i] == '`') {
      var tickEnd = i;
      while (tickEnd < n && raw[tickEnd] == '`') {
        tickEnd++;
      }
      final run = raw.substring(i, tickEnd);
      final close = raw.indexOf(run, tickEnd);
      final end = close < 0 ? tickEnd : close + run.length;
      final chunk = raw.substring(i, end);
      i = end;
      if (hidden.isNotEmpty) continue;
      if (selected.isNotEmpty) {
        part.write(chunk);
        visibleBuffer += chunk;
      }
      continue;
    }

    if (!isTagStart(i)) {
      final next = raw.indexOf('<', i + 1);
      // 标点/文本块到下一个可能的标签起点。
      var end = i + 1;
      while (end < n) {
        if (raw[end] == '<' && isTagStart(end)) break;
        end++;
      }
      final chunk = raw.substring(i, end);
      i = next < 0 ? n : end;
      if (hidden.isNotEmpty) continue;
      if (selected.isNotEmpty) {
        part.write(chunk);
        visibleBuffer += chunk;
      }
      continue;
    }

    // 注释：整体丢弃。
    if (raw.startsWith('<!--', i)) {
      final close = raw.indexOf('-->', i + 4);
      i = close < 0 ? n : close + 3;
      if (hidden.isNotEmpty) continue;
      continue;
    }

    // 原始文本容器：整个元素作为一个不可见的块（若在选区内也不保留脚本内容）。
    final rawMatch = _rawTextOpenPattern.matchAsPrefix(raw, i);
    if (rawMatch != null) {
      final name = rawMatch.group(1)!.toLowerCase();
      final openEnd = _findTagEnd(raw, i);
      if (openEnd < 0) {
        i = n;
        continue;
      }
      final closePattern = _rawTextClosePatterns[name]!.firstMatch(
        raw.substring(openEnd + 1),
      );
      i = closePattern == null ? n : openEnd + 1 + closePattern.end;
      if (selected.isNotEmpty && !droppedTags.contains(name)) {
        part.write(raw.substring(rawMatch.start, i));
      }
      continue;
    }

    if (raw.startsWith('</', i)) {
      final m = _closingTagPattern.matchAsPrefix(raw, i);
      if (m == null) {
        i++;
        if (hidden.isEmpty && selected.isNotEmpty) {
          part.write('<');
          visibleBuffer += '<';
        }
        continue;
      }
      final name = m.group(1)!.toLowerCase();
      final token = m.group(0)!;
      i = m.end;
      if (hidden.isNotEmpty) {
        if (hidden.last.name == name) {
          final popped = hidden.removeLast();
          if (popped.scaffold && hidden.isEmpty) out.write('</$name>');
        } else if (droppedTags.contains(name)) {
          final idx = hidden.lastIndexWhere((e) => e.name == name);
          if (idx >= 0) {
            hidden.removeRange(idx, hidden.length);
          }
        }
        continue;
      }
      if (selected.isNotEmpty) {
        if (selected.last == name) {
          selected.removeLast();
          part.write(token);
          if (selected.isEmpty) flushSelected();
        } else {
          // 非当前选区的闭标签原样保留在正文内。
          part.write(token);
          visibleBuffer += token;
        }
        continue;
      }
      // 顶层未选中闭合标签：丢弃（THOUGHT 闭合由 hidden scaffold 处理）。
      continue;
    }

    final open = _openingTagPattern.matchAsPrefix(raw, i);
    if (open == null) {
      i++;
      if (hidden.isEmpty && selected.isNotEmpty) {
        part.write('<');
        visibleBuffer += '<';
      }
      continue;
    }
    final name = open.group(1)!.toLowerCase();
    final token = open.group(0)!;
    final attrs = open.group(2) ?? '';
    final selfClosing = attrs.trimRight().endsWith('/');
    i = open.end;

    if (droppedTags.contains(name)) {
      final scaffold =
          hidden.isEmpty &&
          selected.isEmpty &&
          thoughtTags.contains(name) &&
          !rawTextTags.contains(name);
      if (!selfClosing) {
        hidden.add((name: name, scaffold: scaffold));
      }
      if (scaffold) out.write('<$name>');
      continue;
    }

    if (hidden.isNotEmpty) continue;

    if (selected.isNotEmpty) {
      part.write(token);
      visibleBuffer += token;
      if (!selfClosing && selectedNames.contains(name)) selected.add(name);
      continue;
    }

    if (selectedNames.contains(name)) {
      if (selfClosing) {
        // 自闭合的正文标签无正文可投影。
        continue;
      }
      selected.add(name);
      part.write(token);
      continue;
    }

    // 未选中的 HTML 标签在顶层丢弃；文本不受影响但只有选区内容才会输出。
    if (name == 'br' || name == 'hr' || name == 'img') {
      continue;
    }
  }
  if (selected.isNotEmpty) flushSelected();
  return hasContent ? out.toString() : null;
}

int _findTagEnd(String raw, int start) {
  var quote = 0;
  for (var i = start + 1; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    if (quote != 0) {
      if (c == quote) quote = 0;
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 62) {
      return i;
    }
  }
  return -1;
}
