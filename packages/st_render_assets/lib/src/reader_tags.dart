/// 正文标签投影（与 SillyTavern 1.19 / st-remote 0.1.23 reader tags 语义对齐）。
///
/// 原始消息永远保留；这里只生成用于显示的派生文本。词法扫描会跳过代码围栏、
/// 行内代码、转义标记与 HTML 注释，避免把示例里的 `<content>` 当成真实正文边界。
/// 投影只输出完整的选中标签块（加最外层空思考脚手架）；未完整闭合的正文返回
/// null 与可诊断原因，绝不回退原始消息。
library;

const List<String> defaultReaderTags = ['content'];

/// 完整配图提示块在显示文档中的安全占位；不携带 prompt 或任意原始属性。
const String bbiImageSlotHtml = '<div data-bbi-slot=""></div>';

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

// 正文标签投影每个楼层都会走，按标签展开与清洗的静态正则必须复用；热路径函数
// 体内不要构造 RegExp（回归见 render_hotpath_hygiene_test.dart）。
final RegExp _tagName = RegExp(r'^[a-z][a-z0-9_:-]*$');
final RegExp _tagSeparatorPattern = RegExp(r'[\s,，、;；]+');
final RegExp _tagAngleWrapperPattern = RegExp(r'^<|>$');
final RegExp _tagCleanPattern = RegExp(r'[^a-z0-9_:-]');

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

/// 解析用户额外排除的标签（Issue #9 R0）。
///
/// 空输入表示清除额外隐藏；合法名称与 [parseReaderTags] 一致，但默认正文标签
/// 与默认已隐藏标签不需要也不允许重复填写，避免把正文本身隐藏成缺失提示。
/// 非法名称返回 null，由调用方保留当前设置。
List<String>? parseReaderExcludedTags(String value) {
  final parts = value
      .split(_tagSeparatorPattern)
      .map(
        (e) => e.trim().replaceAll(_tagAngleWrapperPattern, '').toLowerCase(),
      )
      .where((e) => e.isNotEmpty)
      .toList();
  if (parts.isEmpty) return const <String>[];
  final seen = <String>{};
  final result = <String>[];
  for (final part in parts) {
    if (part.length > 24 || !_tagName.hasMatch(part)) return null;
    if (droppedTags.contains(part) || defaultReaderTags.contains(part)) {
      return null;
    }
    if (seen.add(part)) result.add(part);
  }
  return result;
}

String _cleanTagName(String name) =>
    name.toLowerCase().replaceAll(_tagCleanPattern, '');

/// 正文标签的投影状态。`ready` 才带 [ReaderTextInspection.text]。
enum ReaderTextState { ready, incomplete, missing }

/// 没有可显示正文时的原因（诊断只包含计数与原因，不包含原始正文）。
enum ReaderTextReason { unclosed, empty, hidden, absent }

class ReaderTextInspection {
  const ReaderTextInspection({
    required this.text,
    required this.state,
    required this.reason,
    required this.openings,
    required this.closings,
  });

  final String? text;
  final ReaderTextState state;
  final ReaderTextReason? reason;
  final int openings;
  final int closings;
}

enum _ReaderTokenKind { tag, comment, hidden, style, literal }

class _ReaderToken {
  const _ReaderToken({
    required this.kind,
    required this.start,
    required this.end,
    this.name,
    this.closing = false,
    this.selfClosing = false,
  });

  final _ReaderTokenKind kind;
  final int start;
  final int end;
  final String? name;
  final bool closing;
  final bool selfClosing;
}

class _ReaderFrame {
  const _ReaderFrame({
    required this.name,
    required this.partLength,
    required this.visibleLength,
  });

  final String? name;
  final int partLength;
  final int visibleLength;
}

bool _isAsciiLetter(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

bool _isAsciiDigit(int c) => c >= 48 && c <= 57;

bool _isNameChar(int c) =>
    _isAsciiLetter(c) ||
    _isAsciiDigit(c) ||
    c == 95 || // _
    c == 58 || // :
    c == 45; // -

bool _isJsWhitespace(int c) =>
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

bool _isWordChar(int c) => _isAsciiLetter(c) || _isAsciiDigit(c) || c == 95;

bool _isEscaped(String source, int index) {
  var n = 0;
  var i = index;
  while (i > 0 && source.codeUnitAt(--i) == 92) {
    n++;
  }
  return n % 2 == 1;
}

/// 找匹配的闭合原始文本标签 `</name\s*>`，返回其后的位置；找不到返回 null。
int? _findRawTextCloseEnd(String source, int from, String name) {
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
        while (q < n && _isJsWhitespace(source.codeUnitAt(q))) {
          q++;
        }
        if (q < n && source.codeUnitAt(q) == 62) return q + 1;
      }
    }
    p = lt + 1;
  }
  return null;
}

/// 匹配 Markdown 段落分隔 `\r?\n[ \t]*\r?\n`，返回起点或 null。
int? _findParagraphBreak(String source, int from) {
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

/// 找行内代码闭合反引号串（长度必须与开始串相同），或遇到段落分隔返回 null。
int? _findInlineCloseEnd(String source, int from, int runLength) {
  final n = source.length;
  var p = from;
  while (p < n) {
    final tick = source.indexOf('`', p);
    final paragraph = _findParagraphBreak(source, p);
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

/// 找围栏闭合行（同字符、长度不少于开始围栏、行首 0–3 空格、仅空白尾随）。
/// 返回值与 JS 参考实现一致：闭合行尾随空白之后、`\r?\n` 之前的位置。
///
/// JS 参考的 `^ … (?=\r?$) gm` 把孤立 `\r`、U+2028、U+2029 也视为行终止符，
/// 既允许这些字符结束闭合行，也允许它们开启下一条闭合候选行。这里保持与参考
/// 相同；开始围栏的 info/行首判断仍与参考一致，只按 `\n` 定位。
int? _findFenceCloseEnd(String source, int from, int marker, int minCount) {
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

/// Markdown 代码字面类型（Issue #9 R0）。
enum ReaderCodeKind { fenced, indented }

/// 原始消息中的 Markdown 块级代码字面范围 `[start, end)`。
///
/// 只描述词法边界，不包含 raw 内容；诊断、Dart/JS 金样和测试共用。
class ReaderCodeRange {
  const ReaderCodeRange({
    required this.start,
    required this.end,
    required this.kind,
  });

  final int start;
  final int end;
  final ReaderCodeKind kind;
}

enum _ReaderContainerKind { quote, list }

class _ReaderContainerSegment {
  const _ReaderContainerSegment.quote()
    : kind = _ReaderContainerKind.quote,
      contentIndent = 0;

  const _ReaderContainerSegment.list(this.contentIndent)
    : kind = _ReaderContainerKind.list;

  final _ReaderContainerKind kind;
  final int contentIndent;
}

class _ReaderListMarker {
  const _ReaderListMarker({required this.markerCol, required this.contentCol});

  final int markerCol;
  final int contentCol;
}

class _ReaderContainerPrefix {
  const _ReaderContainerPrefix({
    required this.segments,
    required this.contentStart,
    required this.listMarkers,
  });

  final List<_ReaderContainerSegment> segments;
  final int contentStart;
  final List<_ReaderListMarker> listMarkers;
}

class _ReaderOpenFence {
  const _ReaderOpenFence({
    required this.marker,
    required this.minCount,
    required this.segments,
    required this.markerStart,
    required this.lastContentEnd,
  });

  final int marker;
  final int minCount;
  final List<_ReaderContainerSegment> segments;
  final int markerStart;
  final int lastContentEnd;
}

int _lineContentEnd(String source, int lineStart) {
  final n = source.length;
  var i = lineStart;
  while (i < n) {
    final c = source.codeUnitAt(i);
    if (c == 10 || c == 13) break;
    i++;
  }
  return i;
}

int _nextLineStart(String source, int contentEnd) {
  final n = source.length;
  if (contentEnd >= n) return n;
  final c = source.codeUnitAt(contentEnd);
  if (c == 13 &&
      contentEnd + 1 < n &&
      source.codeUnitAt(contentEnd + 1) == 10) {
    return contentEnd + 2;
  }
  return contentEnd + 1;
}

int _columnAt(String source, int lineStart, int index) {
  var col = 0;
  for (var i = lineStart; i < index; i++) {
    final c = source.codeUnitAt(i);
    if (c == 9) {
      col += 4 - (col % 4);
    } else {
      col++;
    }
  }
  return col;
}

int _leadingIndentColumns(String source, int start, int end) {
  var col = 0;
  var i = start;
  while (i < end) {
    final c = source.codeUnitAt(i);
    if (c == 32) {
      col++;
      i++;
    } else if (c == 9) {
      col += 4 - (col % 4);
      i++;
    } else {
      break;
    }
  }
  return col;
}

bool _isWhitespaceRange(String source, int start, int end) {
  for (var i = start; i < end; i++) {
    final c = source.codeUnitAt(i);
    if (c != 32 && c != 9) return false;
  }
  return true;
}

int _advanceColumns(
  String source,
  int start,
  int end,
  int columns, {
  int lineStart = -1,
}) {
  final base = lineStart < 0 ? start : lineStart;
  final startCol = base == start ? 0 : _columnAt(source, base, start);
  final target = startCol + columns;
  var col = startCol;
  var p = start;
  while (p < end && col < target) {
    final c = source.codeUnitAt(p);
    if (c == 32) {
      col++;
      p++;
    } else if (c == 9) {
      final next = col + 4 - (col % 4);
      if (next > target) return p;
      col = next;
      p++;
    } else {
      return p;
    }
  }
  return p;
}

int _listMarkerEnd(String source, int p, int lineEnd) {
  if (p >= lineEnd) return -1;
  final c = source.codeUnitAt(p);
  if (c == 45 || c == 43 || c == 42) {
    if (p + 1 < lineEnd) {
      final after = source.codeUnitAt(p + 1);
      if (after == 32 || after == 9) return p + 1;
    }
    return -1;
  }
  if (_isAsciiDigit(c)) {
    var q = p;
    while (q < lineEnd && q - p < 9 && _isAsciiDigit(source.codeUnitAt(q))) {
      q++;
    }
    if (q > p && q < lineEnd) {
      final delim = source.codeUnitAt(q);
      if (delim == 46 || delim == 41) {
        if (q + 1 < lineEnd) {
          final after = source.codeUnitAt(q + 1);
          if (after == 32 || after == 9) return q + 1;
        }
      }
    }
  }
  return -1;
}

_ReaderContainerPrefix _parseContainerPrefix(
  String source,
  int lineStart,
  int lineEnd,
) {
  final segments = <_ReaderContainerSegment>[];
  final markers = <_ReaderListMarker>[];
  var pos = lineStart;
  while (pos < lineEnd) {
    var p = pos;
    var spaces = 0;
    while (p < lineEnd && spaces < 4) {
      final c = source.codeUnitAt(p);
      if (c == 32) {
        p++;
        spaces++;
      } else if (c == 9) {
        final col = _columnAt(source, lineStart, p);
        final adv = 4 - (col % 4);
        p++;
        spaces += adv;
      } else {
        break;
      }
    }
    if (spaces > 3 || p >= lineEnd) break;
    final c = source.codeUnitAt(p);
    if (c == 62) {
      segments.add(const _ReaderContainerSegment.quote());
      p++;
      if (p < lineEnd) {
        final next = source.codeUnitAt(p);
        if (next == 32 || next == 9) p++;
      }
      pos = p;
      continue;
    }
    final markerEnd = _listMarkerEnd(source, p, lineEnd);
    if (markerEnd < 0) break;
    var q = markerEnd;
    var wsCols = 0;
    while (q < lineEnd) {
      final w = source.codeUnitAt(q);
      if (w == 32) {
        wsCols++;
        q++;
      } else if (w == 9) {
        wsCols += 4 - (wsCols % 4);
        q++;
      } else {
        break;
      }
    }
    if (wsCols < 1) break;
    final consume = wsCols <= 4 ? wsCols : 1;
    var contentStart = markerEnd;
    var got = 0;
    while (contentStart < lineEnd && got < consume) {
      final w = source.codeUnitAt(contentStart);
      if (w == 32) {
        got++;
        contentStart++;
      } else if (w == 9) {
        final adv = 4 - (got % 4);
        if (got + adv > consume) break;
        got += adv;
        contentStart++;
      } else {
        break;
      }
    }
    final markerCol = _columnAt(source, lineStart, p);
    final markerWidth = _columnAt(source, lineStart, markerEnd) - markerCol;
    final indent = markerWidth + consume;
    markers.add(
      _ReaderListMarker(markerCol: markerCol, contentCol: markerCol + indent),
    );
    segments.add(_ReaderContainerSegment.list(indent));
    pos = contentStart;
  }
  return _ReaderContainerPrefix(
    segments: segments,
    contentStart: pos,
    listMarkers: markers,
  );
}

int? _matchContainerSegments(
  String source,
  int lineStart,
  int lineEnd,
  List<_ReaderContainerSegment> segments,
) {
  var pos = lineStart;
  for (final segment in segments) {
    if (segment.kind == _ReaderContainerKind.quote) {
      var p = pos;
      var spaces = 0;
      while (p < lineEnd && source.codeUnitAt(p) == 32 && spaces < 4) {
        p++;
        spaces++;
      }
      if (spaces > 3 || p >= lineEnd || source.codeUnitAt(p) != 62) {
        return null;
      }
      p++;
      if (p < lineEnd) {
        final next = source.codeUnitAt(p);
        if (next == 32 || next == 9) p++;
      }
      pos = p;
    } else {
      final next = _advanceColumns(
        source,
        pos,
        lineEnd,
        segment.contentIndent,
        lineStart: lineStart,
      );
      if (_columnAt(source, lineStart, next) -
              _columnAt(source, lineStart, pos) <
          segment.contentIndent) {
        return null;
      }
      pos = next;
    }
  }
  return pos;
}

int? _closingFenceMarkerEnd(
  String source,
  int from,
  int lineEnd,
  int marker,
  int minCount,
) {
  var p = from;
  var spaces = 0;
  while (p < lineEnd && source.codeUnitAt(p) == 32 && spaces < 4) {
    p++;
    spaces++;
  }
  if (spaces > 3 || p >= lineEnd || source.codeUnitAt(p) != marker) {
    return null;
  }
  final runStart = p;
  while (p < lineEnd && source.codeUnitAt(p) == marker) {
    p++;
  }
  if (p - runStart < minCount) return null;
  final markerEnd = p;
  while (p < lineEnd) {
    final c = source.codeUnitAt(p);
    if (c != 32 && c != 9) return null;
    p++;
  }
  return markerEnd;
}

List<_ReaderContainerSegment> _listStackSegments(
  List<_ReaderListMarker> lists,
) {
  final segments = <_ReaderContainerSegment>[];
  var prev = 0;
  for (final list in lists) {
    segments.add(_ReaderContainerSegment.list(list.contentCol - prev));
    prev = list.contentCol;
  }
  return segments;
}

/// 先扫描 Markdown 块级代码字面（围栏可在引用/列表中，含缩进代码），
/// 再交给正文标签词法器；真正正文内的代码示例范围不会被当作业务标签。
List<ReaderCodeRange> readerCodeRanges(String source) {
  final n = source.length;
  final ranges = <ReaderCodeRange>[];
  final activeLists = <_ReaderListMarker>[];
  _ReaderOpenFence? openFence;
  var paragraphOpen = false;
  var pos = 0;
  while (pos < n) {
    final lineEnd = _lineContentEnd(source, pos);
    final nextStart = _nextLineStart(source, lineEnd);
    final fence = openFence;
    if (fence != null) {
      final after = _matchContainerSegments(
        source,
        pos,
        lineEnd,
        fence.segments,
      );
      if (after == null) {
        ranges.add(
          ReaderCodeRange(
            start: fence.markerStart,
            end: fence.lastContentEnd,
            kind: ReaderCodeKind.fenced,
          ),
        );
        openFence = null;
        paragraphOpen = false;
        continue;
      }
      final closeEnd = _closingFenceMarkerEnd(
        source,
        after,
        lineEnd,
        fence.marker,
        fence.minCount,
      );
      if (closeEnd != null) {
        ranges.add(
          ReaderCodeRange(
            start: fence.markerStart,
            end: closeEnd,
            kind: ReaderCodeKind.fenced,
          ),
        );
        openFence = null;
        paragraphOpen = false;
        pos = nextStart;
        continue;
      }
      openFence = _ReaderOpenFence(
        marker: fence.marker,
        minCount: fence.minCount,
        segments: fence.segments,
        markerStart: fence.markerStart,
        lastContentEnd: lineEnd,
      );
      pos = nextStart;
      continue;
    }

    if (_isWhitespaceRange(source, pos, lineEnd)) {
      paragraphOpen = false;
      pos = nextStart;
      continue;
    }

    final leading = _leadingIndentColumns(source, pos, lineEnd);
    final info = _parseContainerPrefix(source, pos, lineEnd);
    final hasQuote = info.segments.any(
      (segment) => segment.kind == _ReaderContainerKind.quote,
    );
    if (hasQuote) activeLists.clear();
    if (info.listMarkers.isNotEmpty) {
      for (final marker in info.listMarkers) {
        while (activeLists.isNotEmpty &&
            activeLists.last.markerCol >= marker.markerCol) {
          activeLists.removeLast();
        }
        activeLists.add(marker);
      }
    }

    var segments = info.segments;
    var contentStart = info.contentStart;
    var residualIndent = _leadingIndentColumns(source, contentStart, lineEnd);
    var baseCols = 0;
    if (segments.isEmpty && activeLists.isNotEmpty) {
      while (activeLists.isNotEmpty && leading < activeLists.last.contentCol) {
        activeLists.removeLast();
      }
      if (activeLists.isNotEmpty) {
        baseCols = activeLists.last.contentCol;
        segments = _listStackSegments(activeLists);
        contentStart = _advanceColumns(
          source,
          pos,
          lineEnd,
          baseCols,
          lineStart: pos,
        );
        residualIndent = leading - baseCols;
      }
    }

    if (_isWhitespaceRange(source, contentStart, lineEnd)) {
      paragraphOpen = false;
      pos = nextStart;
      continue;
    }

    var markerProbe = contentStart;
    var fenceIndent = 0;
    while (markerProbe < lineEnd &&
        source.codeUnitAt(markerProbe) == 32 &&
        fenceIndent < 4) {
      markerProbe++;
      fenceIndent++;
    }
    if (fenceIndent <= 3 &&
        markerProbe < lineEnd &&
        (source.codeUnitAt(markerProbe) == 96 ||
            source.codeUnitAt(markerProbe) == 126)) {
      final marker = source.codeUnitAt(markerProbe);
      var runEnd = markerProbe + 1;
      while (runEnd < lineEnd && source.codeUnitAt(runEnd) == marker) {
        runEnd++;
      }
      final runLength = runEnd - markerProbe;
      final infoText = source.substring(runEnd, lineEnd);
      if (runLength >= 3 && (marker != 96 || !infoText.contains('`'))) {
        if (segments.isEmpty && baseCols == 0) {
          final token = _expandFenceOrInline(
            source,
            markerProbe,
            runEnd,
            marker,
          );
          if (token != null) {
            ranges.add(
              ReaderCodeRange(
                start: token.start,
                end: token.end,
                kind: ReaderCodeKind.fenced,
              ),
            );
            pos = token.end;
            paragraphOpen = false;
            continue;
          }
        } else {
          openFence = _ReaderOpenFence(
            marker: marker,
            minCount: runLength,
            segments: segments,
            markerStart: markerProbe,
            lastContentEnd: lineEnd,
          );
          paragraphOpen = false;
          pos = nextStart;
          continue;
        }
      }
    }

    if (!paragraphOpen && residualIndent >= 4) {
      final codeStart = pos;
      var lastEnd = lineEnd;
      var cursor = nextStart;
      while (cursor < n) {
        final candidateEnd = _lineContentEnd(source, cursor);
        final candidateNext = _nextLineStart(source, candidateEnd);
        if (_isWhitespaceRange(source, cursor, candidateEnd)) {
          cursor = candidateNext;
          continue;
        }
        var candidateContent = cursor;
        if (segments.isNotEmpty) {
          final matched = _matchContainerSegments(
            source,
            cursor,
            candidateEnd,
            segments,
          );
          if (matched == null) break;
          candidateContent = matched;
        }
        final candidateIndent = _leadingIndentColumns(
          source,
          candidateContent,
          candidateEnd,
        );
        if (candidateIndent < 4) break;
        lastEnd = candidateEnd;
        cursor = candidateNext;
      }
      ranges.add(
        ReaderCodeRange(
          start: codeStart,
          end: lastEnd,
          kind: ReaderCodeKind.indented,
        ),
      );
      pos = cursor;
      paragraphOpen = false;
      continue;
    }

    paragraphOpen = true;
    pos = nextStart;
  }
  if (openFence != null) {
    ranges.add(
      ReaderCodeRange(
        start: openFence.markerStart,
        end: n,
        kind: ReaderCodeKind.fenced,
      ),
    );
  }
  return ranges;
}

/// 用于显示清洗保护的 Markdown 代码字面范围。
///
/// 与块级 [readerCodeRanges] 不同，这里还包含围栏/行内代码等全部 literal
/// token；仅用于 HTML/Markdown 选择与清洗时保护字面内容，不改变 R0 的
/// 块级金样。范围按源文本顺序、互不重叠，`[start, end)`。
class ReaderLiteralRange {
  const ReaderLiteralRange({required this.start, required this.end});

  final int start;
  final int end;
}

List<ReaderLiteralRange> readerLiteralRanges(String source) {
  final ranges = <ReaderLiteralRange>[];
  for (final token in _readerTokens(source)) {
    if (token.kind == _ReaderTokenKind.literal) {
      ranges.add(ReaderLiteralRange(start: token.start, end: token.end));
    }
  }
  return ranges;
}

/// 尝试在 [start] 处匹配注释或 HTML 标签（与参考 tokenPattern 的标签分支一致）。
_ReaderToken? _matchTagToken(String source, int start) {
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
  if (!(_isJsWhitespace(lookahead) || lookahead == 47 || lookahead == 62)) {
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
      while (p >= nameStart && _isJsWhitespace(source.codeUnitAt(p))) {
        p--;
      }
      final selfClosing = p >= nameStart && source.codeUnitAt(p) == 47;
      return _ReaderToken(
        kind: _ReaderTokenKind.tag,
        start: start,
        end: end,
        name: source.substring(nameStart, nameStart + nameLength).toLowerCase(),
        closing: closing,
        selfClosing: selfClosing,
      );
    }
    k++;
  }
  return null;
}

/// 展开反引号/波浪线 token：围栏为整块 literal；成对行内代码为 literal；
/// 未配对的行内反引号不产生 token（不吞掉后续真实正文）。
_ReaderToken? _expandFenceOrInline(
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
    final closeEnd = _findFenceCloseEnd(source, searchFrom, marker, runLength);
    return _ReaderToken(
      kind: _ReaderTokenKind.literal,
      start: start,
      end: closeEnd ?? n,
    );
  }
  if (marker == 96) {
    final inlineEnd = _findInlineCloseEnd(source, runEnd, runLength);
    if (inlineEnd == null) return null;
    return _ReaderToken(
      kind: _ReaderTokenKind.literal,
      start: start,
      end: inlineEnd,
    );
  }
  return null;
}

/// 顺序扫描与参考 JS `tokens(source)` 同语义的 token 流。
Iterable<_ReaderToken> _readerTokens(String source) sync* {
  final n = source.length;
  final codeRanges = readerCodeRanges(source);
  var codeIndex = 0;
  var i = 0;
  while (i < n) {
    while (codeIndex < codeRanges.length && codeRanges[codeIndex].start < i) {
      codeIndex++;
    }
    if (codeIndex < codeRanges.length && codeRanges[codeIndex].start == i) {
      final code = codeRanges[codeIndex++];
      yield _ReaderToken(
        kind: _ReaderTokenKind.literal,
        start: code.start,
        end: code.end,
      );
      i = code.end;
      continue;
    }
    final c = source.codeUnitAt(i);
    if (c == 60) {
      if (source.startsWith('<!--', i)) {
        final close = source.indexOf('-->', i + 4);
        final end = close < 0 ? n : close + 3;
        if (_isEscaped(source, i)) {
          i = end;
          continue;
        }
        yield _ReaderToken(kind: _ReaderTokenKind.comment, start: i, end: end);
        i = end;
        continue;
      }
      final tag = _matchTagToken(source, i);
      if (tag != null) {
        if (_isEscaped(source, i)) {
          i = tag.end;
          continue;
        }
        final name = tag.name!;
        if (!tag.closing && !tag.selfClosing && rawTextTags.contains(name)) {
          final closeEnd = _findRawTextCloseEnd(source, tag.end, name);
          final hasClose = closeEnd != null;
          final end = hasClose ? closeEnd : n;
          yield _ReaderToken(
            kind: name == 'style' && hasClose
                ? _ReaderTokenKind.style
                : _ReaderTokenKind.hidden,
            start: i,
            end: end,
          );
          i = end;
          continue;
        }
        yield tag;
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
      final marker = c;
      if (marker == 126 && runEnd - i < 3) {
        i = runEnd;
        continue;
      }
      if (_isEscaped(source, i)) {
        i = runEnd;
        continue;
      }
      final token = _expandFenceOrInline(source, i, runEnd, marker);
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

bool _containsVisibleMarkup(String body) {
  final lower = body.toLowerCase();
  var from = 0;
  while (true) {
    final at = lower.indexOf('<', from);
    if (at < 0) return false;
    final isImg = lower.startsWith('img', at + 1);
    final isHr = lower.startsWith('hr', at + 1);
    if (isImg || isHr) {
      final next = at + (isImg ? 4 : 3);
      if (next >= lower.length || !_isWordChar(lower.codeUnitAt(next))) {
        return true;
      }
    }
    from = at + 1;
  }
}

bool _containsBuriedTag(String source, List<String> candidates) {
  if (candidates.isEmpty) return false;
  final lower = source.toLowerCase();
  const prefixes = ['<', '&lt;', '＜'];
  for (final name in candidates) {
    for (final prefix in prefixes) {
      var from = 0;
      while (true) {
        final at = lower.indexOf(prefix, from);
        if (at < 0) break;
        final nameStart = at + prefix.length;
        if (lower.startsWith(name, nameStart)) {
          final after = nameStart + name.length;
          if (after < lower.length) {
            final c = lower.codeUnitAt(after);
            if (_isJsWhitespace(c) ||
                c == 47 ||
                c == 62 ||
                lower.startsWith('&gt;', after) ||
                lower.startsWith('＞', after)) {
              return true;
            }
          }
        }
        from = at + 1;
      }
    }
  }
  return false;
}

/// 检查原始消息中的正文标签并返回投影结果与脱敏诊断（没有正文时不返回原文）。
ReaderTextInspection inspectReaderText(
  String raw, {
  List<String> tags = defaultReaderTags,
  List<String> excludedTags = const <String>[],
  bool preserveStyles = false,
}) {
  final source = raw;
  final excluded = excludedTags.map((e) => e.toLowerCase()).toSet();
  final allowed = tags.map((e) => e.toLowerCase()).toSet()..removeAll(excluded);
  bool hiddenByConfig(String name) =>
      droppedTags.contains(name) || excluded.contains(name);
  var openings = 0;
  var closings = 0;
  final selected = <_ReaderFrame>[];
  final hidden = <({String name, bool scaffold})>[];
  final output = StringBuffer();
  var part = StringBuffer();
  var visible = StringBuffer();
  var partLength = 0;
  var visibleLength = 0;
  var cursor = 0;
  var hasContent = false;
  var complete = false;
  var malformed = false;

  void appendPart(String value) {
    part.write(value);
    partLength += value.length;
  }

  void appendSelectedText(String value) {
    part.write(value);
    visible.write(value);
    partLength += value.length;
    visibleLength += value.length;
  }

  void resetPart() {
    part = StringBuffer();
    visible = StringBuffer();
    partLength = 0;
    visibleLength = 0;
  }

  for (final token in _readerTokens(source)) {
    if (token.start > cursor) {
      final text = source.substring(cursor, token.start);
      if (hidden.isEmpty) {
        if (selected.isNotEmpty) {
          appendSelectedText(text);
        } else if (text.trim().isEmpty) {
          output.write(text);
        }
      }
    }
    cursor = token.end;

    if (token.kind != _ReaderTokenKind.tag) {
      if (hidden.isEmpty &&
          selected.isNotEmpty &&
          token.kind != _ReaderTokenKind.comment &&
          token.kind != _ReaderTokenKind.hidden &&
          (token.kind != _ReaderTokenKind.style || preserveStyles)) {
        final rawToken = source.substring(token.start, token.end);
        appendPart(rawToken);
        visible.write(rawToken);
        visibleLength += rawToken.length;
      }
      continue;
    }

    final name = token.name!;
    final closing = token.closing;
    final self = token.selfClosing;
    if (hidden.isNotEmpty) {
      if (closing && name == hidden.last.name) {
        final node = hidden.removeLast();
        if (hidden.isEmpty && node.scaffold) output.write('</$name>');
        if (hidden.isEmpty && name == 'bbi_image' && selected.isNotEmpty) {
          appendSelectedText(bbiImageSlotHtml);
        }
      } else if (!rawTextTags.contains(hidden.last.name) &&
          !closing &&
          !self &&
          hiddenByConfig(name)) {
        hidden.add((name: name, scaffold: false));
      }
      continue;
    }

    // 隐藏块在顶层保留空思考外壳，兼容整楼显示正则；选区内部的思考内容直接丢弃。
    if (hiddenByConfig(name)) {
      if (!closing && !self) {
        final scaffold =
            selected.isEmpty &&
            thoughtTags.contains(name) &&
            !excluded.contains(name);
        if (scaffold) output.write('<$name>');
        hidden.add((name: name, scaffold: scaffold));
      }
      continue;
    }

    if (allowed.contains(name)) {
      if (closing) {
        closings++;
      } else if (!self) {
        openings++;
      }
      if (!closing && !self) {
        selected.add(
          _ReaderFrame(
            name: name,
            partLength: partLength,
            visibleLength: visibleLength,
          ),
        );
        appendPart('<$name>');
      } else if (closing && selected.isNotEmpty) {
        var index = selected.length - 1;
        while (index >= 0 && selected[index].name != name) {
          index--;
        }
        if (index < 0) continue;
        if (index != selected.length - 1) {
          // 完整父标签关闭时丢弃未闭合的子正文及其所有文本，保留父与后续兄弟。
          final child = selected[index + 1];
          part = StringBuffer(part.toString().substring(0, child.partLength));
          visible = StringBuffer(
            visible.toString().substring(0, child.visibleLength),
          );
          partLength = child.partLength;
          visibleLength = child.visibleLength;
          malformed = true;
        }
        selected.removeRange(index, selected.length);
        appendPart('</$name>');
        if (selected.isEmpty) {
          complete = true;
          final body = part.toString();
          if (visible.toString().trim().isNotEmpty ||
              _containsVisibleMarkup(body)) {
            output.write(body);
            hasContent = true;
          }
          resetPart();
        }
      }
      continue;
    }
    if (selected.isNotEmpty) {
      appendPart(source.substring(token.start, token.end));
    }
  }

  if (hasContent) {
    return ReaderTextInspection(
      text: output.toString(),
      state: ReaderTextState.ready,
      reason: null,
      openings: openings,
      closings: closings,
    );
  }
  if (selected.isNotEmpty || malformed) {
    return ReaderTextInspection(
      text: null,
      state: ReaderTextState.incomplete,
      reason: ReaderTextReason.unclosed,
      openings: openings,
      closings: closings,
    );
  }
  if (complete) {
    return ReaderTextInspection(
      text: null,
      state: ReaderTextState.missing,
      reason: ReaderTextReason.empty,
      openings: openings,
      closings: closings,
    );
  }
  final candidates = allowed.where(_tagName.hasMatch).toList();
  return ReaderTextInspection(
    text: null,
    state: ReaderTextState.missing,
    reason: _containsBuriedTag(source, candidates)
        ? ReaderTextReason.hidden
        : ReaderTextReason.absent,
    openings: openings,
    closings: closings,
  );
}

/// 把正文标签相关的标记从文本里移除，保留其它正则产出的 markup。
String unwrapReaderTags(String text, List<String> tags) {
  if (tags.isEmpty || text.isEmpty) return text;
  final source = text;
  final selected = tags.map(_cleanTagName).where((e) => e.isNotEmpty).toSet();
  if (selected.isEmpty) return text;
  final result = StringBuffer();
  var cursor = 0;
  var prevSelectedClose = false;
  for (final token in _readerTokens(source)) {
    if (token.kind != _ReaderTokenKind.tag) continue;
    final name = token.name!;
    if (!selected.contains(name) && !thoughtTags.contains(name)) continue;
    final gap = source.substring(cursor, token.start);
    final opening = !token.closing;
    if (prevSelectedClose &&
        opening &&
        selected.contains(name) &&
        gap.trim().isEmpty) {
      result.write('\n\n');
    } else {
      result.write(gap);
    }
    prevSelectedClose = selected.contains(name) && !opening;
    cursor = token.end;
  }
  result.write(source.substring(cursor));
  return result.toString();
}

/// 在词法 token 层把完整的 `<bbi_image>` 块替换为安全槽位，并隐藏未闭合块。
///
/// 代码围栏、行内代码、HTML 注释、raw-text 块与转义标签由 [_readerTokens]
/// 整体跳过，因此不会被当成真实配图，也不会收走其后的示例正文。
/// 找不到匹配闭合标签的真实块必然隐藏到文本末尾，避免 prompt 泄漏。
String projectBbiImagePrompts(String text) {
  if (text.isEmpty) return text;
  final tokens = _readerTokens(text)
      .where(
        (token) =>
            token.kind == _ReaderTokenKind.tag && token.name == 'bbi_image',
      )
      .toList(growable: false);
  if (tokens.isEmpty) return text;
  final out = StringBuffer();
  var cursor = 0;
  var i = 0;
  while (i < tokens.length) {
    final token = tokens[i];
    if (token.selfClosing || token.closing) {
      // 空标签与孤立闭合标签只隐藏标签本身，不凭空生成槽位。
      out.write(text.substring(cursor, token.start));
      cursor = token.end;
      i++;
      continue;
    }
    out.write(text.substring(cursor, token.start));
    var depth = 1;
    int? closeIndex;
    for (var j = i + 1; j < tokens.length; j++) {
      final candidate = tokens[j];
      if (candidate.closing) {
        depth--;
        if (depth == 0) {
          closeIndex = j;
          break;
        }
      } else if (!candidate.selfClosing) {
        depth++;
      }
    }
    if (closeIndex == null) {
      // 未闭合真实块：隐藏到文本末尾，不泄漏块内 prompt 或后续混合内容。
      cursor = text.length;
      i = tokens.length;
      break;
    }
    out.write(bbiImageSlotHtml);
    cursor = tokens[closeIndex].end;
    i = closeIndex + 1;
  }
  if (cursor < text.length) out.write(text.substring(cursor));
  return out.toString();
}

/// 隐藏用户额外排除标签的完整块，语义与 [projectBbiImagePrompts] 一致：
/// 完整块连同内容移除，未闭合真实块隐藏到末尾；代码围栏/行内代码/注释/转义
/// 由 [_readerTokens] 整体跳过，不会被误删。
String hideExcludedTags(String text, List<String> excludedTags) {
  if (text.isEmpty || excludedTags.isEmpty) return text;
  final excluded = excludedTags
      .map(_cleanTagName)
      .where((e) => e.isNotEmpty)
      .toSet();
  if (excluded.isEmpty) return text;
  final tokens = _readerTokens(text)
      .where(
        (token) =>
            token.kind == _ReaderTokenKind.tag && excluded.contains(token.name),
      )
      .toList(growable: false);
  if (tokens.isEmpty) return text;
  final out = StringBuffer();
  var cursor = 0;
  var i = 0;
  while (i < tokens.length) {
    final token = tokens[i];
    if (token.selfClosing || token.closing) {
      out.write(text.substring(cursor, token.start));
      cursor = token.end;
      i++;
      continue;
    }
    out.write(text.substring(cursor, token.start));
    var depth = 1;
    int? closeIndex;
    for (var j = i + 1; j < tokens.length; j++) {
      final candidate = tokens[j];
      if (candidate.name != token.name) continue;
      if (candidate.closing) {
        depth--;
        if (depth == 0) {
          closeIndex = j;
          break;
        }
      } else if (!candidate.selfClosing) {
        depth++;
      }
    }
    if (closeIndex == null) {
      cursor = text.length;
      i = tokens.length;
      break;
    }
    cursor = tokens[closeIndex].end;
    i = closeIndex + 1;
  }
  if (cursor < text.length) out.write(text.substring(cursor));
  return out.toString();
}

/// 从原始消息投影显示正文；找不到任何选中标签内内容时返回 null。
String? projectReaderText(
  String raw, {
  List<String> tags = defaultReaderTags,
  List<String> excludedTags = const <String>[],
}) {
  return inspectReaderText(raw, tags: tags, excludedTags: excludedTags).text;
}

// Kept as the manual scanner's boundary marker for the hot-path hygiene gate;
// the old RegExp-era helper is no longer called.
// ignore: unused_element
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
