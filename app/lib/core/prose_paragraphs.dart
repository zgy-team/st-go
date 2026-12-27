/// 把正文里的单换行整理成可见段落，同时不改动原始消息与派生缓存文本。
///
/// 许多 SillyTavern 预设和模型输出用单个换行表示自然段，Markdown 却把
/// 单换行渲染成同一段内的软换行，没有段间距。这里只在连续、完整、顶层的
/// 普通正文行之间补一个空行；代码围栏、缩进代码、HTML、标题、列表、引用、
/// 表格、数学块、硬换行以及跨行未闭合的行内标记保持原样。输出只用于显示。
String formatProseParagraphs(String source) {
  if (!source.contains('\n')) return source;
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final out = <String>[];
  var inFence = false;
  var fenceChar = '';
  var fenceLength = 0;
  var inDollarMath = false;
  var inBracketMath = false;
  var inHtmlBlock = false;
  var inContainer = false;
  var previousEligible = false;

  for (final line in lines) {
    final left = line.trimLeft();
    final trimmed = line.trim();
    final blank = trimmed.isEmpty;
    var special = false;
    var eligible = false;

    if (inFence) {
      special = true;
      if (_fenceClose.hasMatch(line) &&
          line.trimLeft().startsWith(fenceChar * fenceLength)) {
        final run = RegExp(
          '^ {0,3}${RegExp.escape(fenceChar)}{$fenceLength,}\\s*\$',
        );
        if (run.hasMatch(line)) inFence = false;
      }
    } else if (!blank) {
      final fence = _fenceOpen.firstMatch(line);
      if (fence != null) {
        inFence = true;
        final marker = fence.group(1)!;
        fenceChar = marker[0];
        fenceLength = marker.length;
        special = true;
      }
    }

    if (!special) {
      if (inHtmlBlock) {
        special = true;
        if (blank || _oneLineHtmlClosed(line)) inHtmlBlock = false;
      } else if (!blank && _htmlBlockStart.hasMatch(left)) {
        special = true;
        inHtmlBlock = !_oneLineHtmlClosed(line);
      } else if (inDollarMath) {
        special = true;
        if (line.contains(r'$$')) inDollarMath = false;
      } else if (!blank && left.startsWith(r'$$')) {
        special = true;
        if (r'$$'.allMatches(trimmed).length < 2) inDollarMath = true;
      } else if (inBracketMath) {
        special = true;
        if (left.contains(r'\]')) inBracketMath = false;
      } else if (!blank && left.startsWith(r'\[')) {
        special = true;
        if (!trimmed.contains(r'\]')) inBracketMath = true;
      } else if (blank) {
        special = true;
        inContainer = false;
      } else if (inContainer) {
        special = true;
      } else if (_startsSpecialLine(line)) {
        special = true;
        if (_startsContainer(left)) inContainer = true;
      } else if (line.startsWith('    ') || line.startsWith('\t')) {
        special = true;
      } else if (!_endsWithHardBreak(line) && !_hasOpenInline(line)) {
        eligible = true;
      } else {
        special = true;
      }
    }

    if (eligible && previousEligible) out.add('');
    out.add(line);
    previousEligible = eligible;
  }
  return out.join('\n');
}

final _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final _fenceClose = RegExp(r'^ {0,3}(?:`{3,}|~{3,})\s*$');
final _heading = RegExp(r'^#{1,6}(?:\s|$)');
final _listItem = RegExp(r'^(?:[-+*]|\d{1,9}[.)])\s+');
final _thematicBreak = RegExp(r'^(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})$');
final _setext = RegExp(r'^(?:=+|-+)\s*$');
final _linkReference = RegExp(r'^\[[^\]]+\]:\s*\S');
final _footnoteDefinition = RegExp(r'^\[\^[^\]]+\]:');
final _tableDelimiter = RegExp(
  r'^\s*\|?\s*:?-{1,}:?\s*(?:\|\s*:?-{1,}:?\s*)+\|?\s*$',
);
final _htmlBlockStart = RegExp(
  r'^(?:<!--|<![A-Za-z]|<\?|</?(?:address|article|aside|base|basefont|'
  r'blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|'
  r'dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|'
  r'header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|'
  r'optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|'
  r'thead|title|tr|track|ul)(?:[\s/>]|$)|<(?:pre|script|style|textarea)'
  r'(?:[\s>]|$))',
  caseSensitive: false,
);

bool _oneLineHtmlClosed(String line) {
  final t = line.trim();
  if (t.startsWith('<!--')) return t.contains('-->');
  final closed = RegExp(
    r'^<(?<tag>pre|script|style|textarea)(?:[\s>].*)?</\k<tag>\s*>$',
    caseSensitive: false,
  );
  return closed.hasMatch(t);
}

bool _startsContainer(String left) {
  if (left.startsWith('>') || _listItem.hasMatch(left)) return true;
  return _isTableLine(left);
}

bool _isTableLine(String left) {
  if (left.startsWith('|') || left.endsWith('|')) return true;
  if (RegExp(r'\S\s*\|\s*\S').hasMatch(left)) return true;
  return _tableDelimiter.hasMatch(left);
}

bool _startsSpecialLine(String line) {
  final left = line.trimLeft();
  if (left.startsWith('<') ||
      left.startsWith('>') ||
      left.startsWith(r'$$') ||
      left.startsWith(r'\[')) {
    return true;
  }
  if (_isTableLine(left) ||
      _heading.hasMatch(left) ||
      _listItem.hasMatch(left) ||
      _thematicBreak.hasMatch(left) ||
      _setext.hasMatch(left) ||
      _linkReference.hasMatch(left) ||
      _footnoteDefinition.hasMatch(left)) {
    return true;
  }
  return false;
}

bool _endsWithHardBreak(String line) => RegExp(r'(?: {2,}|\\)$').hasMatch(line);

bool _hasOpenInline(String line) {
  var plain = line.replaceAllMapped(RegExp(r'\\.'), (_) => ' ');
  // 成对的行内代码先从强调符号统计中移除；剩余的零散反引号表示跨行代码。
  plain = plain.replaceAll(RegExp(r'`[^`]*`'), ' ');
  if ('`'.allMatches(plain).length.isOdd) return true;
  for (final token in const ['**', '__', '~~']) {
    if (token.allMatches(plain).length.isOdd) return true;
    plain = plain.replaceAll(token, ' ');
  }
  if ('*'.allMatches(plain).length.isOdd ||
      '_'.allMatches(plain).length.isOdd) {
    return true;
  }
  for (final pair in const [
    ['[', ']'],
    ['(', ')'],
    ['<', '>'],
  ]) {
    if (pair[0].allMatches(line).length != pair[1].allMatches(line).length) {
      return true;
    }
  }
  return false;
}
