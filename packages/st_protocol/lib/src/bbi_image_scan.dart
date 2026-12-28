/// 在词法层识别真实 `<bbi_image>` 完整块，跳过 Markdown 围栏、行内代码、
/// HTML 注释、转义标签与 raw-text 示例，供协议只读配图元数据筛选复用。
library;

enum _BbiTokenKind { tag, comment, hidden, literal }

class _BbiToken {
  const _BbiToken({
    required this.kind,
    required this.start,
    required this.end,
    this.name,
    this.closing = false,
    this.selfClosing = false,
  });

  final _BbiTokenKind kind;
  final int start;
  final int end;
  final String? name;
  final bool closing;
  final bool selfClosing;
}

const Set<String> _rawTextTags = {'script', 'style', 'textarea', 'xmp'};

bool _isAsciiLetter(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

bool _isNameChar(int c) =>
    _isAsciiLetter(c) || (c >= 48 && c <= 57) || c == 95 || c == 58 || c == 45;

bool _isWhitespace(int c) =>
    (c >= 0x09 && c <= 0x0D) ||
    c == 0x20 ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000 ||
    c == 0xFEFF;

bool _isEscaped(String source, int index) {
  var count = 0;
  var i = index;
  while (i > 0 && source.codeUnitAt(--i) == 92) {
    count++;
  }
  return count.isOdd;
}

int? _rawTextCloseEnd(String source, int from, String name) {
  final n = source.length;
  var p = from;
  while (p < n) {
    final lt = source.indexOf('<', p);
    if (lt < 0 || lt + 2 >= n) return null;
    if (source.codeUnitAt(lt + 1) == 47) {
      final nameEnd = lt + 2 + name.length;
      if (nameEnd <= n &&
          source.substring(lt + 2, nameEnd).toLowerCase() == name) {
        var q = nameEnd;
        while (q < n && _isWhitespace(source.codeUnitAt(q))) {
          q++;
        }
        if (q < n && source.codeUnitAt(q) == 62) return q + 1;
      }
    }
    p = lt + 1;
  }
  return null;
}

int? _paragraphBreak(String source, int from) {
  final n = source.length;
  var search = from;
  while (search < n) {
    final nl = source.indexOf('\n', search);
    if (nl < 0) return null;
    var q = nl + 1;
    while (q < n && (source.codeUnitAt(q) == 32 || source.codeUnitAt(q) == 9)) {
      q++;
    }
    var separated = false;
    if (q < n) {
      final c = source.codeUnitAt(q);
      if (c == 10) {
        separated = true;
      } else if (c == 13 && q + 1 < n && source.codeUnitAt(q + 1) == 10) {
        separated = true;
      }
    }
    if (separated) {
      return nl > 0 && source.codeUnitAt(nl - 1) == 13 ? nl - 1 : nl;
    }
    search = nl + 1;
  }
  return null;
}

int? _inlineCloseEnd(String source, int from, int runLength) {
  final n = source.length;
  var p = from;
  while (p < n) {
    final tick = source.indexOf('`', p);
    final paragraph = _paragraphBreak(source, p);
    if (tick < 0) return null;
    if (paragraph != null && paragraph < tick) return null;
    var q = tick + 1;
    while (q < n && source.codeUnitAt(q) == 96) {
      q++;
    }
    if (q - tick == runLength) return q;
    p = q;
  }
  return null;
}

int? _fenceCloseEnd(String source, int from, int marker, int minCount) {
  final n = source.length;
  var lineStart = from;
  while (lineStart < n) {
    var p = lineStart;
    var spaces = 0;
    while (p < n && source.codeUnitAt(p) == 32 && spaces < 4) {
      p++;
      spaces++;
    }
    if (spaces <= 3 && p < n && source.codeUnitAt(p) == marker) {
      var count = 0;
      while (p < n && source.codeUnitAt(p) == marker) {
        p++;
        count++;
      }
      if (count >= minCount) {
        while (p < n &&
            (source.codeUnitAt(p) == 32 || source.codeUnitAt(p) == 9)) {
          p++;
        }
        if (p == n) return p;
        final c = source.codeUnitAt(p);
        if (c == 10 || c == 13 || c == 0x2028 || c == 0x2029) {
          return p;
        }
      }
    }
    var next = lineStart;
    while (next < n) {
      final c = source.codeUnitAt(next);
      if (c == 10 || c == 13 || c == 0x2028 || c == 0x2029) break;
      next++;
    }
    if (next >= n) break;
    final isCrLf =
        source.codeUnitAt(next) == 13 &&
        next + 1 < n &&
        source.codeUnitAt(next + 1) == 10;
    lineStart = next + (isCrLf ? 2 : 1);
  }
  return null;
}

_BbiToken? _matchTag(String source, int start) {
  final n = source.length;
  var j = start + 1;
  var closing = false;
  if (j < n && source.codeUnitAt(j) == 47) {
    closing = true;
    j++;
  }
  if (j >= n || !_isAsciiLetter(source.codeUnitAt(j))) return null;
  final nameStart = j;
  j++;
  while (j < n && _isNameChar(source.codeUnitAt(j))) {
    j++;
  }
  final nameLength = j - nameStart;
  if (nameLength > 32 || j >= n) return null;
  final lookahead = source.codeUnitAt(j);
  if (!(_isWhitespace(lookahead) || lookahead == 47 || lookahead == 62)) {
    return null;
  }
  var k = j;
  var quote = 0;
  while (k < n) {
    final c = source.codeUnitAt(k);
    if (quote != 0) {
      if (c == quote) quote = 0;
      k++;
      continue;
    }
    if (c == 34 || c == 39) {
      quote = c;
      k++;
      continue;
    }
    if (c == 60) return null;
    if (c == 62) {
      final end = k + 1;
      var p = end - 2;
      while (p >= nameStart && _isWhitespace(source.codeUnitAt(p))) {
        p--;
      }
      return _BbiToken(
        kind: _BbiTokenKind.tag,
        start: start,
        end: end,
        name: source.substring(nameStart, nameStart + nameLength).toLowerCase(),
        closing: closing,
        selfClosing: p >= nameStart && source.codeUnitAt(p) == 47,
      );
    }
    k++;
  }
  return null;
}

_BbiToken? _expandFenceOrInline(
  String source,
  int start,
  int runEnd,
  int marker,
) {
  final n = source.length;
  final runLength = runEnd - start;
  final lineStart = start == 0 ? 0 : source.lastIndexOf('\n', start - 1) + 1;
  final restOfLine = source.indexOf('\n', runEnd);
  final lineEnd = restOfLine < 0 ? n : restOfLine;
  final info = source.substring(runEnd, lineEnd);
  var prefixOk = start - lineStart <= 3;
  if (prefixOk) {
    for (var i = lineStart; i < start; i++) {
      if (source.codeUnitAt(i) != 32) {
        prefixOk = false;
        break;
      }
    }
  }
  final fence =
      runLength >= 3 && prefixOk && (marker != 96 || !info.contains('`'));
  if (fence) {
    final searchFrom = restOfLine < 0 ? n : restOfLine + 1;
    final closeEnd = _fenceCloseEnd(source, searchFrom, marker, runLength);
    return _BbiToken(
      kind: _BbiTokenKind.literal,
      start: start,
      end: closeEnd ?? n,
    );
  }
  if (marker == 96) {
    final inlineEnd = _inlineCloseEnd(source, runEnd, runLength);
    if (inlineEnd == null) return null;
    return _BbiToken(kind: _BbiTokenKind.literal, start: start, end: inlineEnd);
  }
  return null;
}

Iterable<_BbiToken> _tokens(String source) sync* {
  final n = source.length;
  var i = 0;
  while (i < n) {
    final c = source.codeUnitAt(i);
    if (c == 60) {
      if (source.startsWith('<!--', i)) {
        final close = source.indexOf('-->', i + 4);
        final end = close < 0 ? n : close + 3;
        if (!_isEscaped(source, i)) {
          yield _BbiToken(kind: _BbiTokenKind.comment, start: i, end: end);
        }
        i = end;
        continue;
      }
      final tag = _matchTag(source, i);
      if (tag != null) {
        if (!_isEscaped(source, i)) {
          final name = tag.name!;
          if (!tag.closing && !tag.selfClosing && _rawTextTags.contains(name)) {
            final end = _rawTextCloseEnd(source, tag.end, name) ?? n;
            yield _BbiToken(kind: _BbiTokenKind.hidden, start: i, end: end);
            i = end;
            continue;
          }
          yield tag;
        }
        i = tag.end;
        continue;
      }
      i++;
      continue;
    }
    if (c == 96 || c == 126) {
      var runEnd = i + 1;
      while (runEnd < n && source.codeUnitAt(runEnd) == c) {
        runEnd++;
      }
      if (c == 126 && runEnd - i < 3) {
        i = runEnd;
        continue;
      }
      if (_isEscaped(source, i)) {
        i = runEnd;
        continue;
      }
      final token = _expandFenceOrInline(source, i, runEnd, c);
      if (token != null) {
        yield token;
        i = token.end;
      } else {
        i = runEnd;
      }
      continue;
    }
    i++;
  }
}

/// 返回原文中完整的真实 `<bbi_image>` 块（含嵌套外层块，忽略未闭合块）。
List<String> bbiImageBlocks(String source) {
  if (source.isEmpty) return const [];
  final tags = _tokens(source)
      .where(
        (token) => token.kind == _BbiTokenKind.tag && token.name == 'bbi_image',
      )
      .toList(growable: false);
  final blocks = <String>[];
  var i = 0;
  while (i < tags.length) {
    final token = tags[i];
    if (token.closing || token.selfClosing) {
      i++;
      continue;
    }
    var depth = 1;
    int? close;
    for (var j = i + 1; j < tags.length; j++) {
      final candidate = tags[j];
      if (candidate.closing) {
        depth--;
        if (depth == 0) {
          close = j;
          break;
        }
      } else if (!candidate.selfClosing) {
        depth++;
      }
    }
    if (close == null) break;
    blocks.add(source.substring(token.start, tags[close].end));
    i = close + 1;
  }
  return blocks;
}
