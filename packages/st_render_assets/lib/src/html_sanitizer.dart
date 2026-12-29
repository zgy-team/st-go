/// HTML 白名单清洗与文档隔离（M1.5）。
///
/// 显示层只允许静态排版标签；脚本、样式、内嵌框架、表单、SVG、外链资源全部
/// 移除。整页 HTML/交互网页围栏替换为占位说明，不交给 WebView，也不执行脚本。
library;

const String omittedDocument = '此楼含交互网页，手机未运行其脚本。';
const String blockedDisplayText = '这条消息暂时无法安全显示。';

const Set<String> _voidTags = {'br', 'hr'};
const Set<String> _htmlVoidTags = {
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

// HTML 解析器把这些元素的内容当作原文/RCDATA，内部的同名开始标签只是文本，
// 第一个匹配的结束标签即可关闭整个元素。
const Set<String> _rawTextTags = {
  'script',
  'style',
  'xmp',
  'iframe',
  'noembed',
  'noframes',
  'noscript',
  'textarea',
  'title',
};

const Set<String> _foreignContentTags = {'svg', 'math'};

// content-visibility:hidden 只对可建立布局包含的元素生效；浏览器对纯 inline
// 元素会忽略该声明（Chrome 探针见 docs/performance/raw/v1131-browser-hidden-probe）。
const Set<String> _contentVisibilityBlockTags = {
  'address',
  'article',
  'aside',
  'blockquote',
  'body',
  'caption',
  'center',
  'dd',
  'details',
  'dialog',
  'dir',
  'div',
  'dl',
  'dt',
  'fieldset',
  'figcaption',
  'figure',
  'footer',
  'form',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'head',
  'header',
  'hgroup',
  'html',
  'li',
  'legend',
  'main',
  'menu',
  'nav',
  'ol',
  'p',
  'pre',
  'section',
  'search',
  'summary',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'tr',
  'ul',
};

const Set<String> _contentVisibilityLayoutDisplays = {
  'block',
  'flow-root',
  'flex',
  'grid',
  'inline-block',
  'inline-flex',
  'inline-grid',
  'inline-table',
  'list-item',
  'table',
  'table-caption',
  'table-cell',
  'table-column',
  'table-column-group',
  'table-footer-group',
  'table-header-group',
  'table-row',
  'table-row-group',
};

const Set<String> _allowedTags = {
  'p',
  'br',
  'div',
  'span',
  'b',
  'strong',
  'i',
  'em',
  'u',
  's',
  'del',
  'ins',
  'mark',
  'small',
  'sub',
  'sup',
  'blockquote',
  'ul',
  'ol',
  'li',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'code',
  'pre',
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'th',
  'td',
  'caption',
  'details',
  'summary',
  'a',
};

const Set<String> _removeWithContent = {
  'script',
  'style',
  'iframe',
  'object',
  'embed',
  'noscript',
  'noembed',
  'noframes',
  'template',
  'svg',
  'math',
  'form',
  'textarea',
  'select',
  'button',
  'video',
  'audio',
  'canvas',
  'head',
  'title',
  'meta',
  'link',
  'base',
  'frameset',
  'frame',
  'xmp',
  // 浏览器默认不展示这些元素的正文：datalist 仅作数据候选，
  // progress/meter 用原生控件替代 fallback，fencedframe 是隔离文档，
  // rp 是旧浏览器不支持 ruby 时才显示的括号回退文本。
  'datalist',
  'progress',
  'meter',
  'fencedframe',
  'rp',
};

const Set<String> _allowedAttrs = {
  'class',
  'title',
  'colspan',
  'rowspan',
  'open',
  'start',
  'data-bbi-slot',
};

// 清洗热路径会逐标签调用，正则只编译一次；不要移回函数体内。
final RegExp _closeTagPattern = RegExp(r'^</\s*([A-Za-z][A-Za-z0-9:-]*)\s*>$');
final RegExp _openTagPattern = RegExp(
  r'^<\s*([A-Za-z][A-Za-z0-9:-]*)([\s\S]*?)>$',
);
final RegExp _attrPattern = RegExp(
  r'''([A-Za-z_:][A-Za-z0-9_.:-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?''',
);
final RegExp _spanValuePattern = RegExp(r'^\d{1,3}$');
final RegExp _fullHtmlDoctypePattern = RegExp(
  r'^<!doctype\s+html\b',
  caseSensitive: false,
);
final RegExp _fullHtmlTagPattern = RegExp(
  r'^<html(?:\s|>)',
  caseSensitive: false,
);
final RegExp _interactiveFragmentPattern = RegExp(
  r'<(?:div|section|article|main|svg|style|details|body)\b',
  caseSensitive: false,
);
final RegExp _scriptTagPattern = RegExp(
  r'<script(?:\s|>)',
  caseSensitive: false,
);
final RegExp _htmlCommentPattern = RegExp(r'<!--[\s\S]*?(?:-->|$)');
final RegExp _htmlBodyPattern = RegExp(
  r'<body\b[^>]*>([\s\S]*?)</body\s*>',
  caseSensitive: false,
);
// 与关闭围栏一致，允许行尾的 `\r`，避免 CRLF 文本漏判整页/交互文档。
final RegExp _fenceOpenPattern = RegExp(
  r'^( {0,3})(`{3,}|~{3,})([^\r\n]*)\r?$',
);
final RegExp _plainDocumentPattern = RegExp(
  r'(^|\n)[ \t]*((?:<!doctype\s+html\b[^>]*>\s*)?<html(?:\s|>)[\s\S]*?</html\s*>|<!doctype\s+html\b[^>]*>[\s\S]*?</body\s*>)',
  caseSensitive: false,
);
final RegExp _cssCommentPattern = RegExp(r'/\*[\s\S]*?\*/');
final RegExp _importantSuffixPattern = RegExp(r'!\s*important\s*$');
final RegExp _cssWhitespacePattern = RegExp(r'\s+');
final List<RegExp> _passiveBlockPatterns = [
  for (final tag in const [
    'script',
    'style',
    'iframe',
    'object',
    'noscript',
    'template',
  ])
    RegExp('<$tag\\b[^>]*>[\\s\\S]*?(?:</$tag\\s*>|\$)', caseSensitive: false),
];

/// 将原始 HTML 片段清洗为可安全交给原生 HTML 渲染器的静态标记。
///
/// - 不在白名单的标签默认去掉标签保留文字；
/// - 危险容器（script/style/iframe/svg/form 等）连同内容一起移除；
/// - `a` 只保留文字，不保留可点击链接，避免手机端误跳转或泄露来源；
/// - 所有属性值重新转义，事件处理器、style、src 全部丢弃；
/// - 标签未闭合时自动补齐闭合，避免污染后续楼层。
String sanitizeHtml(String input) {
  if (input.isEmpty) return '';
  final out = StringBuffer();
  final stack = <String>[];
  var i = 0;
  final n = input.length;
  while (i < n) {
    final lt = input.indexOf('<', i);
    if (lt < 0) {
      out.write(_escapeText(input.substring(i)));
      break;
    }
    if (lt > i) out.write(_escapeText(input.substring(i, lt)));
    if (lt + 1 >= n) {
      out.write('&lt;');
      break;
    }
    final afterLt = input[lt + 1];
    final startsTag =
        afterLt == '/' ||
        afterLt == '!' ||
        afterLt == '?' ||
        (afterLt.codeUnitAt(0) >= 65 && afterLt.codeUnitAt(0) <= 90) ||
        (afterLt.codeUnitAt(0) >= 97 && afterLt.codeUnitAt(0) <= 122);
    if (!startsTag) {
      out.write('&lt;');
      i = lt + 1;
      continue;
    }

    // 注释/doctype/CDATA：整体丢弃。
    if (input.startsWith('<!--', lt)) {
      final end = input.indexOf('-->', lt + 4);
      i = end < 0 ? n : end + 3;
      continue;
    }
    if (input.startsWith('<![CDATA[', lt)) {
      final end = input.indexOf(']]>', lt + 9);
      i = end < 0 ? n : end + 3;
      continue;
    }
    if (input.startsWith('<!', lt) || input.startsWith('<?', lt)) {
      final end = input.indexOf('>', lt + 2);
      i = end < 0 ? n : end + 1;
      continue;
    }

    final gt = _findTagEnd(input, lt);
    if (gt < 0) {
      out.write(_escapeText(input.substring(lt)));
      break;
    }
    final raw = input.substring(lt, gt + 1);
    i = gt + 1;

    String? name;
    if (raw.startsWith('</')) {
      final m = _closeTagPattern.firstMatch(raw);
      if (m == null) continue;
      name = m.group(1)!.toLowerCase();
      if (_removeWithContent.contains(name) || !_allowedTags.contains(name)) {
        continue;
      }
      if (_voidTags.contains(name)) continue;
      final idx = stack.lastIndexWhere((e) => e == name);
      if (idx < 0) continue;
      while (stack.length > idx) {
        out.write('</${stack.removeLast()}>');
      }
      continue;
    }

    final open = _openTagPattern.firstMatch(raw);
    if (open == null) {
      out.write('&lt;');
      i = lt + 1;
      continue;
    }
    name = open.group(1)!.toLowerCase();
    final attrsRaw = open.group(2) ?? '';
    // HTML5 忽略非 void/外来元素上的自闭合斜杠；不能据此把
    // `<div hidden/>正文</div>`、`<script/>正文</script>` 或未展开的
    // `<dialog/>正文</dialog>` 后代降级成可见正文。
    final selfClosing =
        _htmlVoidTags.contains(name) && attrsRaw.trimRight().endsWith('/');
    final hidden = _hidesContent(name, attrsRaw);

    if (hidden && !_voidTags.contains(name)) {
      if (!selfClosing && !_htmlVoidTags.contains(name)) {
        if (_visibilityOnlyHidden(name, attrsRaw)) {
          final bounds = _elementBounds(input, i, name);
          final bodyEnd = bounds.closeStart >= 0 ? bounds.closeStart : n;
          out.write(_visibleDescendants(input.substring(i, bodyEnd)));
          i = bounds.end;
        } else {
          i = _skipElement(input, i, name);
        }
      }
      continue;
    }
    if (_removeWithContent.contains(name) && !selfClosing) {
      // 跳过整个危险容器（含嵌套同名），直到对应闭合标签或结尾。
      i = _skipElement(input, i, name);
      continue;
    }
    if (name == 'dialog' && !selfClosing && !_hasOpenAttribute(attrsRaw)) {
      // 浏览器不显示未展开的 dialog；不能把它的后代降级成可见正文。
      i = _skipElement(input, i, 'dialog');
      continue;
    }
    if (!_allowedTags.contains(name)) {
      continue;
    }
    if (name == 'details' && !selfClosing && !_hasOpenAttribute(attrsRaw)) {
      // Flutter 的静态 HTML 渲染器不会折叠 details；未展开时仅保留首个
      // summary，隐藏其余正文，避免把折叠区里的元信息直接展示出来。
      final bounds = _elementBounds(input, i, 'details');
      final bodyEnd = bounds.closeStart >= 0 ? bounds.closeStart : n;
      final summary = _leadingSummary(input, i, bodyEnd);
      if (summary.found) {
        out.write(
          '<details${_sanitizeAttrs('details', attrsRaw)}>'
          '<summary${_sanitizeAttrs('summary', summary.attrsRaw)}>'
          '${sanitizeHtml(summary.inner)}</summary></details>',
        );
      }
      i = bounds.end;
      continue;
    }
    if (_voidTags.contains(name)) {
      if (!hidden) out.write('<$name>');
      continue;
    }

    final attrs = _sanitizeAttrs(name, attrsRaw);
    out.write('<$name$attrs>');
    if (!selfClosing) {
      stack.add(name);
    } else if (!_voidTags.contains(name)) {
      out.write('</$name>');
    }
  }
  while (stack.isNotEmpty) {
    out.write('</${stack.removeLast()}>');
  }
  return out.toString();
}

int _findTagEnd(String input, int start) {
  var quote = 0;
  for (var i = start + 1; i < input.length; i++) {
    final c = input.codeUnitAt(i);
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

({int closeStart, int end}) _elementBounds(
  String input,
  int from,
  String name,
) {
  final lowerName = name.toLowerCase();
  if (_rawTextTags.contains(lowerName)) {
    return _rawTextBounds(input, from, lowerName);
  }
  var depth = 1;
  var i = from;
  final n = input.length;
  while (i < n) {
    final lt = input.indexOf('<', i);
    if (lt < 0) return (closeStart: -1, end: n);
    if (input.startsWith('<!--', lt)) {
      final end = input.indexOf('-->', lt + 4);
      if (end < 0) return (closeStart: -1, end: n);
      i = end + 3;
      continue;
    }
    if (input.startsWith('<![CDATA[', lt)) {
      final end = input.indexOf(']]>', lt + 9);
      if (end < 0) return (closeStart: -1, end: n);
      i = end + 3;
      continue;
    }
    if (lt + 1 >= n) return (closeStart: -1, end: n);
    final next = input.codeUnitAt(lt + 1);
    if (next != 47 && next != 33 && next != 63 && !_isTagNameCodeUnit(next)) {
      i = lt + 1;
      continue;
    }
    final gt = _findTagEnd(input, lt);
    if (gt < 0) return (closeStart: -1, end: n);
    var j = lt + 1;
    var closing = false;
    if (input.codeUnitAt(j) == 47) {
      closing = true;
      j++;
    } else if (input.codeUnitAt(j) == 33 || input.codeUnitAt(j) == 63) {
      i = gt + 1;
      continue;
    }
    while (j < gt && _isTagWhitespace(input.codeUnitAt(j))) {
      j++;
    }
    final start = j;
    while (j < gt && _isTagNameCodeUnit(input.codeUnitAt(j))) {
      j++;
    }
    final tag = input.substring(start, j).toLowerCase();
    if (!closing && _rawTextTags.contains(tag)) {
      // 隐藏容器里的原始文本子元素会吞掉内部的同名/外层闭合标签文本，
      // 不能让其中的字面 `</div>` 提前结束外层隐藏。
      i = _rawTextBounds(input, gt + 1, tag).end;
      continue;
    }
    if (tag == lowerName) {
      if (closing) {
        depth--;
        if (depth <= 0) return (closeStart: lt, end: gt + 1);
      } else if (!_htmlVoidTags.contains(tag) &&
          !(_foreignContentTags.contains(tag) &&
              input.substring(lt, gt + 1).trimRight().endsWith('/>'))) {
        depth++;
      }
    }
    i = gt + 1;
  }
  return (closeStart: -1, end: n);
}

({int closeStart, int end}) _rawTextBounds(
  String input,
  int from,
  String lowerName,
) {
  var i = from;
  final n = input.length;
  while (i < n) {
    final lt = input.indexOf('<', i);
    if (lt < 0 || lt + 2 >= n) {
      return (closeStart: -1, end: n);
    }
    i = lt + 1;
    if (input.codeUnitAt(i) != 47) continue;
    i++;
    while (i < n && _isTagWhitespace(input.codeUnitAt(i))) {
      i++;
    }
    final start = i;
    while (i < n && _isTagNameCodeUnit(input.codeUnitAt(i))) {
      i++;
    }
    if (input.substring(start, i).toLowerCase() != lowerName) continue;
    if (i < n) {
      final next = input.codeUnitAt(i);
      if (next != 62 && next != 47 && !_isTagWhitespace(next)) continue;
    }
    final gt = _findTagEnd(input, lt);
    if (gt < 0) return (closeStart: -1, end: n);
    return (closeStart: lt, end: gt + 1);
  }
  return (closeStart: -1, end: n);
}

int _skipElement(String input, int from, String name) =>
    _elementBounds(input, from, name).end;

bool _hasOpenAttribute(String attrsRaw) {
  for (final m in _attrPattern.allMatches(attrsRaw)) {
    if (m.group(1)!.toLowerCase() == 'open') return true;
  }
  return false;
}

({bool found, String attrsRaw, String inner}) _leadingSummary(
  String input,
  int start,
  int end,
) {
  var pos = start;
  while (pos < end) {
    final lt = input.indexOf('<', pos);
    if (lt < 0 || lt >= end) break;
    if (input.startsWith('<!--', lt)) {
      final close = input.indexOf('-->', lt + 4);
      if (close < 0 || close + 3 > end) break;
      pos = close + 3;
      continue;
    }
    if (input.startsWith('<!', lt) || input.startsWith('<?', lt)) {
      final gt = _findTagEnd(input, lt);
      if (gt < 0 || gt >= end) break;
      pos = gt + 1;
      continue;
    }
    final gt = _findTagEnd(input, lt);
    if (gt < 0 || gt >= end) break;
    final raw = input.substring(lt, gt + 1);
    if (raw.startsWith('</')) break;
    final open = _openTagPattern.firstMatch(raw);
    if (open == null) break;
    final name = open.group(1)!.toLowerCase();
    if (name != 'summary') break;
    final attrsRaw = open.group(2) ?? '';
    if (attrsRaw.trimRight().endsWith('/') || _htmlVoidTags.contains(name)) {
      return (found: true, attrsRaw: attrsRaw, inner: '');
    }
    final bounds = _elementBounds(input, gt + 1, 'summary');
    final innerEnd = bounds.closeStart < 0 || bounds.closeStart > end
        ? end
        : bounds.closeStart;
    return (
      found: true,
      attrsRaw: attrsRaw,
      inner: input.substring(gt + 1, innerEnd),
    );
  }
  return (found: false, attrsRaw: '', inner: '');
}

bool _isTagWhitespace(int c) => c == 32 || c == 9 || c == 10 || c == 13;

bool _isTagNameCodeUnit(int c) =>
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    (c >= 48 && c <= 57) ||
    c == 45 ||
    c == 58 ||
    c == 95;

bool _hidesContent(String tag, String attrsRaw) {
  if (attrsRaw.isEmpty) return false;
  String? hiddenValue;
  for (final m in _attrPattern.allMatches(attrsRaw)) {
    final key = m.group(1)!.toLowerCase();
    final value = m.group(2) ?? m.group(3) ?? m.group(4);
    if (key == 'hidden') {
      hiddenValue = value ?? '';
    } else if (key == 'style' &&
        value != null &&
        _styleHidesContent(value, tag)) {
      return true;
    }
  }
  return hiddenValue != null && _hiddenValueHides(tag, attrsRaw, hiddenValue);
}

/// 只识别可直接判断的隐藏声明；样式表中的复杂 class/继承规则保持可见。
bool _styleHidesContent(String style, String tag) {
  final cleaned = style.replaceAll(_cssCommentPattern, '').toLowerCase();
  String? display;
  var displayImportant = false;
  String? visibility;
  var visibilityImportant = false;
  String? contentVisibility;
  var contentVisibilityImportant = false;
  String? opacity;
  var opacityImportant = false;
  for (final part in cleaned.split(';')) {
    final colon = part.indexOf(':');
    if (colon < 0) continue;
    final property = part.substring(0, colon).trim();
    var value = part.substring(colon + 1).trim();
    final importantMatch = _importantSuffixPattern.firstMatch(value);
    final important = importantMatch != null;
    if (importantMatch != null) {
      value = value.substring(0, importantMatch.start).trim();
    }
    if (property == 'display') {
      if (displayImportant && !important) continue;
      display = value;
      displayImportant = important;
    } else if (property == 'visibility') {
      if (visibilityImportant && !important) continue;
      visibility = value;
      visibilityImportant = important;
    } else if (property == 'content-visibility') {
      if (contentVisibilityImportant && !important) continue;
      contentVisibility = value;
      contentVisibilityImportant = important;
    } else if (property == 'opacity') {
      if (opacityImportant && !important) continue;
      opacity = value;
      opacityImportant = important;
    }
  }
  if (display == 'none' ||
      visibility == 'hidden' ||
      visibility == 'collapse' ||
      (opacity != null && _opacityHides(opacity))) {
    return true;
  }
  if (contentVisibility != 'hidden') return false;
  // 显式 display 决定是否可应用布局包含；纯 inline/contents 上浏览器忽略
  // content-visibility，保持与浏览器一致的可见性。
  if (display != null) {
    return _contentVisibilityLayoutDisplays.contains(display);
  }
  return _contentVisibilityBlockTags.contains(tag);
}

class _CssQuantity {
  const _CssQuantity(this.value, {required this.percent});

  final double value;
  final bool percent;
}

bool _opacityHides(String value) {
  final parsed = _CssMathParser(value).parse();
  if (parsed == null) return false;
  final numeric = parsed.percent ? parsed.value / 100 : parsed.value;
  // Chrome computes calc(NaN) opacity to 0 and clamps negative/overflowing
  // values into [0, 1]；NaN 需要与浏览器探针一致地按隐藏处理。
  return numeric.isNaN || numeric <= 0;
}

/// 仅解析常量 CSS number/percentage 与 calc/min/max/clamp 四则运算；动态
/// var()、未知函数、非法单位或 number+percentage 混合运算保持可见。
class _CssMathParser {
  _CssMathParser(this.source);

  final String source;
  int pos = 0;

  _CssQuantity? parse() {
    _skipWhitespace();
    if (pos >= source.length) return null;
    final first = source.codeUnitAt(pos);
    _CssQuantity? result;
    if (first == 43 || first == 45) {
      pos++;
      if (pos >= source.length) return null;
      final next = source.codeUnitAt(pos);
      if (!_isDigit(next) && next != 46) return null;
      final number = _parseNumber();
      if (number == null) return null;
      result = _CssQuantity(
        first == 45 ? -number.value : number.value,
        percent: number.percent,
      );
    } else if (_isDigit(first) || first == 46) {
      result = _parseNumber();
    } else if ((first >= 65 && first <= 90) || (first >= 97 && first <= 122)) {
      result = _parsePrimary();
    } else {
      return null;
    }
    _skipWhitespace();
    if (result == null || pos != source.length) return null;
    return result;
  }

  _CssQuantity? _parseSum() {
    var left = _parseProduct();
    if (left == null) return null;
    while (true) {
      _skipWhitespace();
      if (pos >= source.length) break;
      final operator = source.codeUnitAt(pos);
      if (operator != 43 && operator != 45) break;
      pos++;
      final right = _parseProduct();
      final lhs = left;
      if (right == null || lhs == null || right.percent != lhs.percent) {
        return null;
      }
      left = _CssQuantity(
        operator == 43 ? lhs.value + right.value : lhs.value - right.value,
        percent: lhs.percent,
      );
    }
    return left;
  }

  _CssQuantity? _parseProduct() {
    var left = _parseUnary();
    if (left == null) return null;
    while (true) {
      _skipWhitespace();
      if (pos >= source.length) break;
      final operator = source.codeUnitAt(pos);
      if (operator != 42 && operator != 47) break;
      pos++;
      final right = _parseUnary();
      if (right == null) return null;
      final lhs = left;
      if (lhs == null) return null;
      if (operator == 42) {
        if (lhs.percent && right.percent) return null;
        left = _CssQuantity(
          lhs.value * right.value,
          percent: lhs.percent || right.percent,
        );
      } else {
        if (right.percent) return null;
        left = _CssQuantity(lhs.value / right.value, percent: lhs.percent);
      }
    }
    return left;
  }

  _CssQuantity? _parseUnary() {
    _skipWhitespace();
    if (pos >= source.length) return null;
    final code = source.codeUnitAt(pos);
    if (code == 43 || code == 45) {
      pos++;
      final value = _parseUnary();
      if (value == null) return null;
      return _CssQuantity(
        code == 45 ? -value.value : value.value,
        percent: value.percent,
      );
    }
    return _parsePrimary();
  }

  _CssQuantity? _parsePrimary() {
    _skipWhitespace();
    if (pos >= source.length) return null;
    final code = source.codeUnitAt(pos);
    if (code == 40) {
      pos++;
      final value = _parseSum();
      _skipWhitespace();
      if (value == null ||
          pos >= source.length ||
          source.codeUnitAt(pos) != 41) {
        return null;
      }
      pos++;
      return value;
    }
    if (_isDigit(code) || code == 46) return _parseNumber();
    if (code < 65 || (code > 90 && code < 97) || code > 122) return null;
    final start = pos;
    while (pos < source.length) {
      final next = source.codeUnitAt(pos);
      if (next < 65 || (next > 90 && next < 97) || next > 122) break;
      pos++;
    }
    final name = source.substring(start, pos);
    if (name != 'calc' && name != 'min' && name != 'max' && name != 'clamp') {
      return null;
    }
    if (pos >= source.length || source.codeUnitAt(pos) != 40) return null;
    pos++;
    final args = <_CssQuantity>[];
    _skipWhitespace();
    if (pos < source.length && source.codeUnitAt(pos) == 41) return null;
    while (true) {
      final argument = _parseSum();
      if (argument == null) return null;
      args.add(argument);
      _skipWhitespace();
      if (pos >= source.length) return null;
      final separator = source.codeUnitAt(pos);
      if (separator == 44) {
        pos++;
        continue;
      }
      if (separator != 41) return null;
      pos++;
      break;
    }
    if (name == 'calc') return args.length == 1 ? args.single : null;
    if (name == 'clamp' && args.length != 3) return null;
    final percent = args.first.percent;
    if (args.any((a) => a.percent != percent)) return null;
    if (name == 'min') {
      var value = args.first.value;
      if (value.isNaN) return _CssQuantity(double.nan, percent: percent);
      for (final a in args.skip(1)) {
        if (a.value.isNaN) return _CssQuantity(double.nan, percent: percent);
        if (a.value < value) value = a.value;
      }
      return _CssQuantity(value, percent: percent);
    }
    if (name == 'max') {
      var value = args.first.value;
      if (value.isNaN) return _CssQuantity(double.nan, percent: percent);
      for (final a in args.skip(1)) {
        if (a.value.isNaN) return _CssQuantity(double.nan, percent: percent);
        if (a.value > value) value = a.value;
      }
      return _CssQuantity(value, percent: percent);
    }
    final low = args[0].value;
    final middle = args[1].value;
    final high = args[2].value;
    if (low.isNaN || middle.isNaN || high.isNaN) {
      return _CssQuantity(double.nan, percent: percent);
    }
    final capped = middle < high ? middle : high;
    final clamped = capped > low ? capped : low;
    return _CssQuantity(clamped, percent: percent);
  }

  _CssQuantity? _parseNumber() {
    final start = pos;
    while (pos < source.length && _isDigit(source.codeUnitAt(pos))) {
      pos++;
    }
    if (pos < source.length && source.codeUnitAt(pos) == 46) {
      pos++;
      while (pos < source.length && _isDigit(source.codeUnitAt(pos))) {
        pos++;
      }
    }
    if (pos == start || (pos == start + 1 && source.codeUnitAt(start) == 46)) {
      return null;
    }
    if (pos < source.length &&
        (source.codeUnitAt(pos) == 101 || source.codeUnitAt(pos) == 69)) {
      var exponentPos = pos + 1;
      if (exponentPos < source.length &&
          (source.codeUnitAt(exponentPos) == 43 ||
              source.codeUnitAt(exponentPos) == 45)) {
        exponentPos++;
      }
      final exponentStart = exponentPos;
      while (exponentPos < source.length &&
          _isDigit(source.codeUnitAt(exponentPos))) {
        exponentPos++;
      }
      if (exponentPos > exponentStart) pos = exponentPos;
    }
    var literal = source.substring(start, pos);
    if (literal.endsWith('.')) literal = '${literal}0';
    final value = double.tryParse(literal);
    if (value == null) return null;
    var percent = false;
    if (pos < source.length && source.codeUnitAt(pos) == 37) {
      percent = true;
      pos++;
    }
    return _CssQuantity(value, percent: percent);
  }

  void _skipWhitespace() {
    while (pos < source.length && _isCssWhitespace(source.codeUnitAt(pos))) {
      pos++;
    }
  }

  static bool _isDigit(int c) => c >= 48 && c <= 57;
  static bool _isCssWhitespace(int c) =>
      c == 32 || c == 9 || c == 10 || c == 13;
}

String? _effectiveStyleValue(String attrsRaw, String wanted) {
  String? value;
  var important = false;
  for (final m in _attrPattern.allMatches(attrsRaw)) {
    if (m.group(1)!.toLowerCase() != 'style') continue;
    final raw = m.group(2) ?? m.group(3) ?? m.group(4);
    if (raw == null) continue;
    final cleaned = raw.replaceAll(_cssCommentPattern, '').toLowerCase();
    for (final part in cleaned.split(';')) {
      final colon = part.indexOf(':');
      if (colon < 0) continue;
      if (part.substring(0, colon).trim() != wanted) continue;
      var next = part.substring(colon + 1).trim();
      final importantMatch = _importantSuffixPattern.firstMatch(next);
      final nextImportant = importantMatch != null;
      if (nextImportant) next = next.substring(0, importantMatch.start).trim();
      if (important && !nextImportant) continue;
      value = next;
      important = nextImportant;
    }
  }
  return value;
}

String? _hiddenAttributeValue(String attrsRaw) {
  var found = false;
  var value = '';
  for (final m in _attrPattern.allMatches(attrsRaw)) {
    if (m.group(1)!.toLowerCase() != 'hidden') continue;
    found = true;
    value = m.group(2) ?? m.group(3) ?? m.group(4) ?? '';
  }
  return found ? value : null;
}

bool _displayOverridesHidden(String? display) {
  if (display == null || display == 'none' || display == 'revert-layer') {
    return false;
  }
  const single = {
    'block',
    'inline',
    'inline-block',
    'flex',
    'inline-flex',
    'grid',
    'inline-grid',
    'table',
    'inline-table',
    'table-row',
    'table-cell',
    'table-caption',
    'table-column',
    'table-column-group',
    'table-header-group',
    'table-footer-group',
    'table-row-group',
    'list-item',
    'flow-root',
    'contents',
    'ruby',
    'ruby-base',
    'ruby-text',
    'ruby-base-container',
    'ruby-text-container',
    'run-in',
    'math',
    'inline-list-item',
    'initial',
    'inherit',
    'unset',
    'revert',
  };
  if (single.contains(display)) return true;
  const tokens = {
    'block',
    'inline',
    'run-in',
    'flow',
    'flow-root',
    'table',
    'flex',
    'grid',
    'ruby',
    'math',
    'list-item',
  };
  final parts = display.split(_cssWhitespacePattern);
  return parts.length >= 2 && parts.every(tokens.contains);
}

/// hidden 属性对应 UA 的 display:none，但作者显式 display 可覆盖它。
/// hidden="until-found" 则通过 content-visibility:hidden 隐藏，需显式可见
/// content-visibility 才能恢复；语义以 Chrome 探针为准。
bool _hiddenAttributeHides(String tag, String attrsRaw) {
  final hidden = _hiddenAttributeValue(attrsRaw);
  if (hidden == null) return false;
  return _hiddenValueHides(tag, attrsRaw, hidden);
}

bool _hiddenValueHides(String tag, String attrsRaw, String hidden) {
  final display = _effectiveStyleValue(attrsRaw, 'display');
  if (display == 'none') return true;
  if (hidden.trim().toLowerCase() == 'until-found') {
    if (display != null && !_displayOverridesHidden(display)) return true;
    final contentVisibility = _effectiveStyleValue(
      attrsRaw,
      'content-visibility',
    );
    return contentVisibility == null ||
        !const {
          'visible',
          'auto',
          'initial',
          'unset',
        }.contains(contentVisibility);
  }
  return !_displayOverridesHidden(display);
}

bool _contentVisibilityHides(String tag, String attrsRaw, String? display) {
  if (_effectiveStyleValue(attrsRaw, 'content-visibility') != 'hidden') {
    return false;
  }
  return display != null
      ? _contentVisibilityLayoutDisplays.contains(display)
      : _contentVisibilityBlockTags.contains(tag);
}

bool _visibilityOnlyHidden(String tag, String attrsRaw) {
  if (_hiddenAttributeHides(tag, attrsRaw)) return false;
  final display = _effectiveStyleValue(attrsRaw, 'display');
  if (display == 'none') return false;
  if (_contentVisibilityHides(tag, attrsRaw, display)) return false;
  final opacity = _effectiveStyleValue(attrsRaw, 'opacity');
  if (opacity != null && _opacityHides(opacity)) return false;
  final visibility = _effectiveStyleValue(attrsRaw, 'visibility');
  return visibility == 'hidden' || visibility == 'collapse';
}

bool _explicitlyVisible(String tag, String attrsRaw) {
  if (_hiddenAttributeHides(tag, attrsRaw)) return false;
  final display = _effectiveStyleValue(attrsRaw, 'display');
  if (display == 'none') return false;
  if (_contentVisibilityHides(tag, attrsRaw, display)) return false;
  final opacity = _effectiveStyleValue(attrsRaw, 'opacity');
  if (opacity != null && _opacityHides(opacity)) return false;
  return _effectiveStyleValue(attrsRaw, 'visibility') == 'visible';
}

/// visibility:hidden 只隐藏继承该值的后代；显式 visibility:visible 的子树
/// 在浏览器中会重新可见。按文档顺序找出这些可见根，再交给正常清洗。
String _visibleDescendants(String input) {
  final out = StringBuffer();
  var i = 0;
  final n = input.length;
  while (i < n) {
    final lt = input.indexOf('<', i);
    if (lt < 0) break;
    if (input.startsWith('<!--', lt)) {
      final end = input.indexOf('-->', lt + 4);
      i = end < 0 ? n : end + 3;
      continue;
    }
    if (input.startsWith('<!', lt) || input.startsWith('<?', lt)) {
      final end = input.indexOf('>', lt + 2);
      i = end < 0 ? n : end + 1;
      continue;
    }
    final gt = _findTagEnd(input, lt);
    if (gt < 0) break;
    final raw = input.substring(lt, gt + 1);
    if (raw.startsWith('</')) {
      i = gt + 1;
      continue;
    }
    final open = _openTagPattern.firstMatch(raw);
    if (open == null) {
      i = gt + 1;
      continue;
    }
    final name = open.group(1)!.toLowerCase();
    final attrs = open.group(2) ?? '';
    if (_explicitlyVisible(name, attrs)) {
      if (_htmlVoidTags.contains(name)) {
        out.write(sanitizeHtml(raw));
        i = gt + 1;
        continue;
      }
      final bounds = _elementBounds(input, gt + 1, name);
      out.write(sanitizeHtml(input.substring(lt, bounds.end)));
      i = bounds.end;
      continue;
    }
    i = gt + 1;
  }
  return out.toString();
}

String _sanitizeAttrs(String tag, String raw) {
  if (raw.isEmpty) return '';
  final result = StringBuffer();
  for (final m in _attrPattern.allMatches(raw)) {
    final key = m.group(1)!.toLowerCase();
    if (!_allowedAttrs.contains(key)) continue;
    if (tag == 'a' && key != 'title' && key != 'class') continue;
    final value = m.group(2) ?? m.group(3) ?? m.group(4);
    if (key == 'data-bbi-slot') {
      // 只保留内部配图槽位标记，且必须是空的 div。
      if (tag == 'div' && (value == null || value.isEmpty)) {
        result.write(' data-bbi-slot=""');
      }
      continue;
    }
    if (key == 'open') {
      if (tag == 'details') result.write(' open');
      continue;
    }
    if (value == null) continue;
    if (key == 'colspan' || key == 'rowspan' || key == 'start') {
      if (!_spanValuePattern.hasMatch(value)) continue;
    }
    if (key == 'class' || key == 'title') {
      if (value.length > 120) continue;
    }
    result.write(' $key="${_escapeAttr(value)}"');
  }
  return result.toString();
}

String _escapeText(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _escapeAttr(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// 是否整页 HTML 文档（doctype 或 `<html>` 开头）。
bool isFullHtmlDocument(String source) {
  final s = source.trimLeft();
  return _fullHtmlDoctypePattern.hasMatch(s) || _fullHtmlTagPattern.hasMatch(s);
}

/// 是否带脚本的交互 HTML 片段。
bool isInteractiveHtmlFragment(String source, String info) {
  final lang = info.trim().toLowerCase();
  if (!(lang == 'html' ||
      lang == 'htm' ||
      lang.startsWith('html ') ||
      lang.startsWith('htm '))) {
    return false;
  }
  return _interactiveFragmentPattern.hasMatch(source) &&
      _scriptTagPattern.hasMatch(source);
}

/// 静态 HTML 展示内容：移除脚本/样式/框架/注释，整页文档只取 body。
String passiveDocumentBody(String source) {
  var s = source;
  s = s.replaceAll(_htmlCommentPattern, '');
  for (final pattern in _passiveBlockPatterns) {
    s = s.replaceAll(pattern, '');
  }
  if (isFullHtmlDocument(source)) {
    final body = _htmlBodyPattern.firstMatch(s);
    return body == null ? '' : body.group(1)!.trim();
  }
  return s.trim();
}

/// 正文中的整页/交互文档围栏与裸 HTML 块替换为占位文本。
///
/// [emit] 返回占位标记（通常是以特殊字符包裹的唯一编号）；纯静态 HTML 围栏
/// 保持原样，交给 Markdown 渲染器作为安全文本/清洗 HTML 处理。
String projectDocuments(String text, String Function(String source) emit) {
  if (!text.contains('<') && !text.contains('&lt;')) return text;
  final out = StringBuffer();
  final lines = text.split('\n');
  var i = 0;
  var plainStart = 0;

  void flushPlain(int end) {
    if (end <= plainStart) return;
    final keepNewline = end < lines.length || text.endsWith('\n');
    final plain =
        '${lines.sublist(plainStart, end).join('\n')}${keepNewline ? '\n' : ''}';
    out.write(_projectPlainBlocks(plain, emit));
    plainStart = end;
  }

  while (i < lines.length) {
    final line = lines[i];
    final fence = _fenceOpenPattern.firstMatch(line);
    if (fence == null) {
      i++;
      continue;
    }
    final indent = fence.group(1)!;
    final marker = fence.group(2)!;
    final info = fence.group(3)!.trim();
    var end = i + 1;
    while (end < lines.length && !_isClosingFence(lines[end], marker)) {
      end++;
    }
    if (end >= lines.length) {
      i++;
      continue;
    }
    flushPlain(i);
    final bodyLines = lines.sublist(i + 1, end);
    var body = bodyLines.join('\n');
    if (body.trimLeft().startsWith('&lt;')) {
      body = body.replaceAll('&lt;', '<').replaceAll('&gt;', '>');
    }
    if (isFullHtmlDocument(body) || isInteractiveHtmlFragment(body, info)) {
      out.write('$indent$marker$info\n${emit(body)}\n\n');
    } else {
      out.write('${[line, ...bodyLines, lines[end]].join('\n')}\n');
    }
    plainStart = end + 1;
    i = end + 1;
  }
  flushPlain(lines.length);
  return out.toString();
}

/// 与 `^ {0,3}<fence>{min,}[ \t]*\r?$` 等价，但不为每个围栏新建 RegExp。
bool _isClosingFence(String line, String marker) {
  var i = 0;
  while (i < line.length && i < 3 && line.codeUnitAt(i) == 0x20) {
    i++;
  }
  final fence = marker.codeUnitAt(0);
  var count = 0;
  while (i < line.length && line.codeUnitAt(i) == fence) {
    i++;
    count++;
  }
  if (count < marker.length) return false;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c != 0x20 && c != 0x09) break;
    i++;
  }
  if (i < line.length && line.codeUnitAt(i) == 0x0D) i++;
  return i == line.length;
}

String _projectPlainBlocks(String plain, String Function(String source) emit) {
  // 裸整页文档：<!doctype html>... 或 <html>...</html>。
  return plain.replaceAllMapped(_plainDocumentPattern, (m) {
    final leading = m.group(1) ?? '';
    final source = m.group(2)!;
    return '$leading${emit(source)}\n\n';
  });
}
