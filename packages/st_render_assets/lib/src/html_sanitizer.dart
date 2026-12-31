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
final RegExp _cssNthOfPattern = RegExp(r'^(.+?)\s+of\s+(.+)$', dotAll: true);
final RegExp _cssHexColorPattern = RegExp(
  r'^#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$',
);
final RegExp _cssNamedColorPattern = RegExp(r'^[a-z]{3,20}$');
final RegExp _cssFunctionColorPattern = RegExp(
  r'^(?:rgb|rgba|hsl|hsla)\([0-9.,%+\-\s/]+\)$',
);
final RegExp _cssGradientPattern = RegExp(
  r'^(?:linear|radial)-gradient\([a-z0-9#%.,()+\-/\s]+\)$',
);
final RegExp _cssLengthPattern = RegExp(
  r'^(0|[1-9][0-9]{0,3}(?:\.[0-9]{1,3})?|[0-9]\.[0-9]{1,3})'
  r'(px|em|rem|%|pt)?$',
);
final RegExp _cssLineHeightNumberPattern = RegExp(
  r'^(?:0|[0-9](?:\.[0-9]{1,3})?)$',
);
final RegExp _cssFontWeightPattern = RegExp(
  r'^(?:[1-9]|[1-9][0-9]{1,2}|1000)$',
);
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
  return _sanitizeHtmlWithSheet(input, _extractCssSheet(input));
}

String _sanitizeHtmlWithSheet(
  String input,
  _CssSheet sheet, {
  List<_CssElement> ancestors = const <_CssElement>[],
  List<_CssElement>? rootSiblings,
}) {
  if (input.isEmpty) return '';
  final out = StringBuffer();
  final stack = <String>[];
  final elementStack = <_CssElement>[];
  final childLists = <List<_CssElement>>[rootSiblings ?? <_CssElement>[]];
  List<_CssElement> ancestry() => sheet.rules.isEmpty
      ? const <_CssElement>[]
      : <_CssElement>[...ancestors, ...elementStack];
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
      final elementIndex = elementStack.lastIndexWhere((e) => e.tag == name);
      if (elementIndex >= 0) {
        elementStack.removeRange(elementIndex, elementStack.length);
        childLists.removeRange(elementIndex + 1, childLists.length);
      }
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
    final parentChildren = childLists.last;
    final siblingIndex = parentChildren.length;
    final style = _resolveElementStyle(
      name,
      attrsRaw,
      sheet,
      ancestry(),
      siblings: parentChildren,
      siblingIndex: siblingIndex,
    );
    final elementIdentity = _cssElementIdentity(
      name,
      attrsRaw,
      parentChildren,
      siblingIndex,
    );
    // 浏览器 DOM 中该元素已占据一个兄弟位置；即使随后被清洗或隐藏，
    // 后续兄弟选择器仍必须把它算作元素节点。
    parentChildren.add(elementIdentity);
    final hidden = _isHiddenWithStyle(name, style);

    if (hidden && !_voidTags.contains(name)) {
      if (!selfClosing && !_htmlVoidTags.contains(name)) {
        if (_isVisibilityOnlyHidden(name, style)) {
          final bounds = _elementBounds(input, i, name);
          final bodyEnd = bounds.closeStart >= 0 ? bounds.closeStart : n;
          out.write(
            _visibleDescendants(
              input.substring(i, bodyEnd),
              sheet,
              ancestors: <_CssElement>[...ancestry(), elementIdentity],
            ),
          );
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
      if (!selfClosing && !_htmlVoidTags.contains(name)) {
        elementStack.add(elementIdentity);
        childLists.add(<_CssElement>[]);
      }
      continue;
    }
    if (name == 'details' && !selfClosing && !_hasOpenAttribute(attrsRaw)) {
      // Flutter 的静态 HTML 渲染器不会折叠 details；未展开时仅保留首个
      // summary，隐藏其余正文，避免把折叠区里的元信息直接展示出来。
      final bounds = _elementBounds(input, i, 'details');
      final bodyEnd = bounds.closeStart >= 0 ? bounds.closeStart : n;
      final summary = _leadingSummary(input, i, bodyEnd);
      if (summary.found) {
        final detailsStyle = style;
        final detailsIdentity = elementIdentity;
        final summaryChildren = <_CssElement>[];
        final summaryIndex = summaryChildren.length;
        final summaryIdentity = _cssElementIdentity(
          'summary',
          summary.attrsRaw,
          summaryChildren,
          summaryIndex,
        );
        final summaryStyle = _resolveElementStyle(
          'summary',
          summary.attrsRaw,
          sheet,
          <_CssElement>[...ancestry(), detailsIdentity],
          siblings: summaryChildren,
          siblingIndex: summaryIndex,
        );
        summaryChildren.add(summaryIdentity);
        out.write(
          '<details${_sanitizeAttrs('details', attrsRaw, presentationStyle: detailsStyle.presentationStyle)}>'
          '<summary${_sanitizeAttrs('summary', summary.attrsRaw, presentationStyle: summaryStyle.presentationStyle)}>'
          '${_sanitizeHtmlWithSheet(summary.inner, sheet, ancestors: <_CssElement>[...ancestry(), detailsIdentity, summaryIdentity])}</summary></details>',
        );
      }
      i = bounds.end;
      continue;
    }
    if (_voidTags.contains(name)) {
      if (!hidden) out.write('<$name>');
      continue;
    }

    final attrs = _sanitizeAttrs(
      name,
      attrsRaw,
      presentationStyle: style.presentationStyle,
    );
    out.write('<$name$attrs>');
    if (!selfClosing) {
      stack.add(name);
      elementStack.add(elementIdentity);
      childLists.add(<_CssElement>[]);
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

const List<String> _cssPresentationOrder = [
  'color',
  'background-color',
  'background',
  'border',
  'border-top',
  'border-right',
  'border-bottom',
  'border-left',
  'border-width',
  'border-style',
  'border-color',
  'border-radius',
  'border-top-left-radius',
  'border-top-right-radius',
  'border-bottom-right-radius',
  'border-bottom-left-radius',
  'border-collapse',
  'font-weight',
  'font-style',
  'font-size',
  'line-height',
  'letter-spacing',
  'text-align',
  'text-decoration',
  'padding',
  'padding-top',
  'padding-right',
  'padding-bottom',
  'padding-left',
  'margin',
  'margin-top',
  'margin-right',
  'margin-bottom',
  'margin-left',
  'width',
  'max-width',
];

const Set<String> _cssTrackedProperties = {
  'display',
  'visibility',
  'content-visibility',
  'opacity',
  ..._cssPresentationOrder,
};

class _CssDeclaration {
  const _CssDeclaration(this.property, this.value, this.important);

  final String property;
  final String value;
  final bool important;
}

class _CssAttributeSelector {
  const _CssAttributeSelector(
    this.name, [
    this.operator,
    this.value,
    this.ignoreCase = false,
  ]);

  final String name;
  final String? operator;
  final String? value;
  final bool ignoreCase;
}

enum _CssPseudoKind { isKind, whereKind, notKind, structuralKind, openKind }

enum _CssStructuralPseudo { firstChild, firstOfType, nthChild, nthOfType }

class _CssPseudoClass {
  const _CssPseudoClass(
    this.kind,
    this.selectors, {
    this.structural,
    this.filter = const [],
    this.step = 0,
    this.offset = 0,
  });

  final _CssPseudoKind kind;
  final List<_CssComplexSelector> selectors;
  final _CssStructuralPseudo? structural;
  final List<_CssComplexSelector> filter;
  final int step;
  final int offset;

  int get specificity {
    if (kind == _CssPseudoKind.whereKind) return 0;
    if (kind == _CssPseudoKind.openKind) return 10;
    if (kind == _CssPseudoKind.structuralKind) {
      var maxArgument = 0;
      for (final selector in filter) {
        final argument = selector.specificity;
        if (argument > maxArgument) maxArgument = argument;
      }
      return 10 + maxArgument;
    }
    var max = 0;
    for (final selector in selectors) {
      final value = selector.specificity;
      if (value > max) max = value;
    }
    return max;
  }
}

class _CssSelector {
  const _CssSelector({
    this.tag,
    this.id,
    this.classes = const [],
    this.attributes = const [],
    this.pseudos = const [],
  });

  final String? tag;
  final String? id;
  final List<String> classes;
  final List<_CssAttributeSelector> attributes;
  final List<_CssPseudoClass> pseudos;

  int get specificity =>
      (id == null ? 0 : 100) +
      (classes.length + attributes.length) * 10 +
      (tag == null ? 0 : 1) +
      pseudos.fold<int>(0, (total, pseudo) => total + pseudo.specificity);
}

enum _CssCombinator { descendant, child, adjacentSibling, generalSibling }

class _CssComplexSelector {
  const _CssComplexSelector(this.parts, this.combinators);

  final List<_CssSelector> parts;
  final List<_CssCombinator> combinators;

  int get specificity {
    var total = 0;
    for (final part in parts) {
      total += part.specificity;
    }
    return total;
  }
}

class _CssElement {
  const _CssElement(
    this.tag,
    this.id,
    this.classes, [
    this.attributes = const {},
    this.siblings = const [],
    this.siblingIndex = 0,
  ]);

  final String tag;
  final String? id;
  final List<String> classes;
  final Map<String, String> attributes;

  // 同一父元素下的子元素顺序列表（与解析器共享引用）与当前元素下标；
  // 兄弟组合符只比较元素节点，文本与注释不计入。
  final List<_CssElement> siblings;
  final int siblingIndex;
}

class _CssRule {
  const _CssRule(this.selector, this.declarations, this.order);

  final _CssComplexSelector selector;
  final List<_CssDeclaration> declarations;
  final int order;
}

class _CssSheet {
  const _CssSheet(this.rules);

  static const empty = _CssSheet([]);

  final List<_CssRule> rules;
}

class _CssWinner {
  const _CssWinner(
    this.value,
    this.important,
    this.specificity,
    this.ruleOrder,
    this.declarationIndex,
  );

  final String value;
  final bool important;
  final int specificity;
  final int ruleOrder;
  final int declarationIndex;
}

class _ElementStyle {
  const _ElementStyle({
    this.display,
    this.visibility,
    this.contentVisibility,
    this.opacity,
    this.hidden,
    this.presentationStyle,
  });

  static const empty = _ElementStyle();

  final String? display;
  final String? visibility;
  final String? contentVisibility;
  final String? opacity;
  final String? hidden;
  final String? presentationStyle;
}

/// 只解析同消息 `<style>` 中的简单单段选择器；后代/子代/兄弟、属性、
/// 伪类与 @ 规则整条忽略，避免把不受支持的规则误套到后代或全局。
_CssSheet _extractCssSheet(String input) {
  if (!_hasStyleTagOpen(input)) {
    return _CssSheet.empty;
  }
  final rules = <_CssRule>[];
  var order = 0;
  final n = input.length;
  var i = 0;
  while (i < n) {
    final lt = input.indexOf('<', i);
    if (lt < 0) break;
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
    if (gt < 0) break;
    final raw = input.substring(lt, gt + 1);
    i = gt + 1;
    final open = _openTagPattern.firstMatch(raw);
    if (open == null) continue;
    final name = open.group(1)!.toLowerCase();
    if (_rawTextTags.contains(name) || _foreignContentTags.contains(name)) {
      final bounds = _elementBounds(input, i, name);
      if (name == 'style') {
        final contentEnd = bounds.closeStart >= 0
            ? bounds.closeStart
            : bounds.end;
        order = _parseCssStyleSheetInto(
          input.substring(i, contentEnd),
          rules,
          order,
        );
      }
      i = bounds.end;
      continue;
    }
    if (name == 'template') {
      i = _elementBounds(input, i, name).end;
    }
  }
  return rules.isEmpty ? _CssSheet.empty : _CssSheet(rules);
}

bool _hasStyleTagOpen(String input) {
  final tag = '<style'.codeUnits;
  var index = input.indexOf('<');
  while (index >= 0) {
    final end = index + tag.length;
    if (end <= input.length) {
      var matches = true;
      for (var offset = 0; offset < tag.length; offset++) {
        var code = input.codeUnitAt(index + offset);
        if (code >= 65 && code <= 90) code += 32;
        if (code != tag[offset]) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    index = input.indexOf('<', index + 1);
  }
  return false;
}

int _parseCssStyleSheetInto(String css, List<_CssRule> rules, int order) {
  final cleaned = css.replaceAll(_cssCommentPattern, '');
  var pos = 0;
  while (pos < cleaned.length) {
    while (pos < cleaned.length) {
      final c = cleaned.codeUnitAt(pos);
      if (c == 59 || c == 32 || c == 9 || c == 10 || c == 13) {
        pos++;
        continue;
      }
      break;
    }
    if (pos >= cleaned.length) break;
    if (cleaned.codeUnitAt(pos) == 64) {
      final boundary = _findCssAtRuleBoundary(cleaned, pos);
      if (boundary < 0) break;
      if (cleaned.codeUnitAt(boundary) == 59) {
        pos = boundary + 1;
        continue;
      }
      final end = _findCssBraceClose(cleaned, boundary);
      if (end < 0) break;
      final prelude = cleaned.substring(pos, boundary).trim();
      if (cleaned.codeUnitAt(boundary) == 123 &&
          _cssMediaBlockApplies(prelude)) {
        order = _parseCssStyleSheetInto(
          cleaned.substring(boundary + 1, end),
          rules,
          order,
        );
      }
      pos = end + 1;
      continue;
    }
    final open = _findCssBraceOpen(cleaned, pos);
    if (open < 0) break;
    final close = _findCssBraceClose(cleaned, open);
    if (close < 0) break;
    final prelude = cleaned.substring(pos, open).trim();
    if (prelude.isNotEmpty) {
      final declarations = _parseCssDeclarations(
        cleaned.substring(open + 1, close),
      );
      if (declarations.isNotEmpty) {
        final selectorParts = _splitCssSelectorList(prelude);
        if (selectorParts != null) {
          for (final part in selectorParts) {
            final selector = _parseCssSelector(part);
            if (selector != null) {
              rules.add(_CssRule(selector, declarations, order++));
            }
          }
        }
      }
    }
    pos = close + 1;
  }
  return order;
}

bool _cssMediaBlockApplies(String prelude) {
  if (prelude.length <= 6) return false;
  const keyword = 'media';
  for (var i = 0; i < keyword.length; i++) {
    var code = prelude.codeUnitAt(i + 1);
    if (code >= 65 && code <= 90) code += 32;
    if (code != keyword.codeUnitAt(i)) return false;
  }
  final after = prelude.codeUnitAt(6);
  if (after != 32 && after != 9 && after != 10 && after != 13) return false;
  final queries = _splitCssSelectorList(prelude.substring(6).trim());
  if (queries == null) return false;
  for (final query in queries) {
    final tokens = <String>[];
    var start = 0;
    var hasFeature = false;
    for (var i = 0; i <= query.length; i++) {
      final atEnd = i == query.length;
      final code = atEnd ? 32 : query.codeUnitAt(i);
      if (code == 40 || code == 41) hasFeature = true;
      if (code == 32 || code == 9 || code == 10 || code == 13) {
        if (i > start) tokens.add(query.substring(start, i));
        start = i + 1;
      }
    }
    if (hasFeature || tokens.isEmpty) continue;
    var negated = false;
    var typeIndex = 0;
    final first = tokens[0].toLowerCase();
    if (tokens.length == 2 && (first == 'only' || first == 'not')) {
      negated = first == 'not';
      typeIndex = 1;
    } else if (tokens.length != 1) {
      continue;
    }
    final type = tokens[typeIndex].toLowerCase();
    bool active;
    if (type == 'screen' || type == 'all') {
      active = true;
    } else if (type == 'print' || type == 'speech') {
      active = false;
    } else {
      continue;
    }
    if (negated) active = !active;
    if (active) return true;
  }
  return false;
}

int _findCssAtRuleBoundary(String css, int start) {
  var quote = 0;
  for (var i = start; i < css.length; i++) {
    final c = css.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
      } else if (c == quote) {
        quote = 0;
      }
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 59 || c == 123) {
      return i;
    }
  }
  return -1;
}

int _findCssBraceOpen(String css, int start) {
  var quote = 0;
  for (var i = start; i < css.length; i++) {
    final c = css.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
      } else if (c == quote) {
        quote = 0;
      }
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 123) {
      return i;
    }
  }
  return -1;
}

int _findCssBraceClose(String css, int open) {
  var depth = 1;
  var quote = 0;
  for (var i = open + 1; i < css.length; i++) {
    final c = css.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
      } else if (c == quote) {
        quote = 0;
      }
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 123) {
      depth++;
    } else if (c == 125) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 只在顶层逗号处拆分选择器列表；属性引号、转义、方括号和圆括号内的
/// 逗号保持原样。括号不平衡时整条 prelude 保守跳过，不解析可能残缺的规则。
List<String>? _splitCssSelectorList(String prelude) {
  final parts = <String>[];
  var start = 0;
  var quote = 0;
  var bracketDepth = 0;
  var parenDepth = 0;
  for (var i = 0; i < prelude.length; i++) {
    final c = prelude.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
        if (i >= prelude.length) return null;
      } else if (c == quote) {
        quote = 0;
      }
      continue;
    }
    if (c == 92) {
      i++;
      if (i >= prelude.length) return null;
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 91) {
      bracketDepth++;
    } else if (c == 93) {
      if (bracketDepth == 0) return null;
      bracketDepth--;
    } else if (c == 40) {
      parenDepth++;
    } else if (c == 41) {
      if (parenDepth == 0) return null;
      parenDepth--;
    } else if (c == 44 && bracketDepth == 0 && parenDepth == 0) {
      parts.add(prelude.substring(start, i));
      start = i + 1;
    }
  }
  if (quote != 0 || bracketDepth != 0 || parenDepth != 0) return null;
  parts.add(prelude.substring(start));
  return parts;
}

List<_CssDeclaration> _parseCssDeclarations(String raw) {
  final cleaned = raw.replaceAll(_cssCommentPattern, '').toLowerCase();
  final result = <_CssDeclaration>[];
  for (final part in cleaned.split(';')) {
    final colon = part.indexOf(':');
    if (colon < 0) continue;
    final property = part.substring(0, colon).trim();
    if (!_cssTrackedProperties.contains(property)) continue;
    var value = part.substring(colon + 1).trim();
    final importantMatch = _importantSuffixPattern.firstMatch(value);
    final important = importantMatch != null;
    if (importantMatch != null) {
      value = value.substring(0, importantMatch.start).trim();
    }
    if (value.isEmpty) continue;
    result.add(_CssDeclaration(property, value, important));
  }
  return result;
}

bool _isCssNameStart(int c) =>
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 45;

bool _isCssNameCode(int c) => _isCssNameStart(c) || (c >= 48 && c <= 57);

bool _isCssWhitespace(int c) => c == 32 || c == 9 || c == 10 || c == 13;

// CSS 标识符允许反斜杠转义（例如 Tailwind 的 `.hover\:bg-\[red\]`、`.w-1\/2`）。
// 浏览器会先解码再匹配；若这里不解码，整条声明会被保守跳过，隐藏正文就会泄漏。
(String, int)? _parseCssIdentifier(String s, int start) {
  if (start >= s.length) return null;
  final buffer = StringBuffer();
  var i = start;
  var hasCodePoint = false;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 92) {
      final escaped = _parseCssEscape(s, i);
      if (escaped == null) return null;
      buffer.write(escaped.$1);
      i = escaped.$2;
      hasCodePoint = true;
      continue;
    }
    final valid = hasCodePoint ? _isCssNameCode(c) : _isCssNameStart(c);
    if (!valid) break;
    buffer.writeCharCode(c);
    i++;
    hasCodePoint = true;
  }
  if (!hasCodePoint) return null;
  return (buffer.toString(), i);
}

// 解码一个 CSS 转义序列（start 指向反斜杠）。支持最多 6 位十六进制与单字符转义；
// 无效码点按 CSS Syntax 变为 U+FFFD。字符串里的反斜杠换行按规范删除。
(String, int)? _parseCssEscape(String s, int start, {bool inString = false}) {
  if (start + 1 >= s.length) return null;
  final next = s.codeUnitAt(start + 1);
  if (next == 10 || next == 12 || next == 13) {
    if (!inString) return null;
    if (next == 13 && start + 2 < s.length && s.codeUnitAt(start + 2) == 10) {
      return ('', start + 3);
    }
    return ('', start + 2);
  }
  int? hexValue;
  var i = start + 1;
  while (i < s.length && i < start + 7) {
    final c = s.codeUnitAt(i);
    final digit = c >= 48 && c <= 57
        ? c - 48
        : c >= 65 && c <= 70
        ? c - 65 + 10
        : c >= 97 && c <= 102
        ? c - 97 + 10
        : -1;
    if (digit < 0) break;
    hexValue = (hexValue ?? 0) * 16 + digit;
    i++;
  }
  if (hexValue != null) {
    if (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
      if (s.codeUnitAt(i) == 13 &&
          i + 1 < s.length &&
          s.codeUnitAt(i + 1) == 10) {
        i++;
      }
      i++;
    }
    var codePoint = hexValue;
    if (codePoint == 0 ||
        codePoint > 0x10FFFF ||
        (codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
      codePoint = 0xFFFD;
    }
    return (String.fromCharCode(codePoint), i);
  }
  final first = s.codeUnitAt(start + 1);
  if (first >= 0xD800 && first <= 0xDBFF && start + 2 < s.length) {
    final second = s.codeUnitAt(start + 2);
    if (second >= 0xDC00 && second <= 0xDFFF) {
      return (s.substring(start + 1, start + 3), start + 3);
    }
  }
  return (s.substring(start + 1, start + 2), start + 2);
}

_CssSelector? _parseCssCompoundSelector(String s, [int depth = 0]) {
  if (s.isEmpty || depth > 8) return null;
  var i = 0;
  String? tag;
  String? id;
  var classes = const <String>[];
  final attributes = <_CssAttributeSelector>[];
  final pseudos = <_CssPseudoClass>[];
  if (s.codeUnitAt(i) == 42) {
    i++;
  } else if (_isCssNameStart(s.codeUnitAt(i)) || s.codeUnitAt(i) == 92) {
    final parsed = _parseCssIdentifier(s, i);
    if (parsed == null) return null;
    tag = parsed.$1.toLowerCase();
    i = parsed.$2;
  } else if (s.codeUnitAt(i) != 46 &&
      s.codeUnitAt(i) != 35 &&
      s.codeUnitAt(i) != 91 &&
      s.codeUnitAt(i) != 58) {
    return null;
  }
  while (i < s.length) {
    final marker = s.codeUnitAt(i);
    if (marker == 58) {
      final parsed = _parseCssPseudo(s, i + 1, depth);
      if (parsed == null) return null;
      pseudos.add(parsed.$1);
      i = parsed.$2;
      continue;
    }
    if (marker == 91) {
      final parsed = _parseCssAttributeSelector(s, i + 1);
      if (parsed == null) return null;
      attributes.add(parsed.$1);
      i = parsed.$2;
      continue;
    }
    if (marker != 46 && marker != 35) return null;
    i++;
    final parsed = _parseCssIdentifier(s, i);
    if (parsed == null) return null;
    final name = parsed.$1;
    i = parsed.$2;
    if (marker == 35) {
      if (id != null) return null;
      id = name;
    } else {
      if (classes.isEmpty) classes = <String>[];
      classes.add(name);
    }
  }
  if (tag == null &&
      id == null &&
      classes.isEmpty &&
      attributes.isEmpty &&
      pseudos.isEmpty &&
      s != '*') {
    return null;
  }
  return _CssSelector(
    tag: tag,
    id: id,
    classes: classes,
    attributes: attributes,
    pseudos: pseudos,
  );
}

(_CssPseudoClass, int)? _parseCssPseudo(String s, int start, int depth) {
  if (start >= s.length || s.codeUnitAt(start) == 58) return null;
  if (!_isCssNameStart(s.codeUnitAt(start))) return null;
  var i = start + 1;
  while (i < s.length && _isCssNameCode(s.codeUnitAt(i))) {
    i++;
  }
  final name = s.substring(start, i).toLowerCase();
  final structural = switch (name) {
    'first-child' => _CssStructuralPseudo.firstChild,
    'first-of-type' => _CssStructuralPseudo.firstOfType,
    'nth-child' => _CssStructuralPseudo.nthChild,
    'nth-of-type' => _CssStructuralPseudo.nthOfType,
    _ => null,
  };
  if (structural != null) {
    if (structural == _CssStructuralPseudo.firstChild ||
        structural == _CssStructuralPseudo.firstOfType) {
      if (i < s.length && s.codeUnitAt(i) == 40) return null;
      return (
        _CssPseudoClass(
          _CssPseudoKind.structuralKind,
          const [],
          structural: structural,
        ),
        i,
      );
    }
    if (i >= s.length || s.codeUnitAt(i) != 40) return null;
    final close = _findCssParenClose(s, i);
    if (close < 0) return null;
    final rawFormula = s.substring(i + 1, close);
    if (structural == _CssStructuralPseudo.nthChild) {
      final parsed = _parseCssNthChildFormula(rawFormula, depth + 1);
      if (parsed == null) return null;
      return (
        _CssPseudoClass(
          _CssPseudoKind.structuralKind,
          const [],
          structural: structural,
          filter: parsed.$3,
          step: parsed.$1,
          offset: parsed.$2,
        ),
        close + 1,
      );
    }
    final formula = _parseCssAnPlusB(rawFormula);
    if (formula == null) return null;
    return (
      _CssPseudoClass(
        _CssPseudoKind.structuralKind,
        const [],
        structural: structural,
        step: formula.$1,
        offset: formula.$2,
      ),
      close + 1,
    );
  }
  if (name == 'open') {
    // `:open` 是静态的展开状态：只匹配带 open 布尔属性的 details/dialog。
    // 它不接受函数参数；`details:open()` 整条 selector 无效，保守跳过。
    if (i < s.length && s.codeUnitAt(i) == 40) return null;
    return (const _CssPseudoClass(_CssPseudoKind.openKind, []), i);
  }
  final kind = switch (name) {
    'is' => _CssPseudoKind.isKind,
    'where' => _CssPseudoKind.whereKind,
    'not' => _CssPseudoKind.notKind,
    _ => null,
  };
  if (kind == null || i >= s.length || s.codeUnitAt(i) != 40) return null;
  final close = _findCssParenClose(s, i);
  if (close < 0) return null;
  final inner = s.substring(i + 1, close);
  if (inner.trim().isEmpty) return null;
  if (!_cssSelectorListStructureBalanced(inner)) return null;
  final parts = _splitCssSelectorList(inner);
  if (parts == null || parts.isEmpty) return null;
  // Selectors 4：:is()/:where() 是 forgiving-selector-list，未知伪类等
  // 不可解析的独立参数应被丢弃；:not() 仍不宽容。残缺括号/引号等
  // 结构错误不能在这里忽略，否则会把浏览器整体丢弃的规则误当成命中。
  final forgiving = kind != _CssPseudoKind.notKind;
  final selectors = <_CssComplexSelector>[];
  for (final part in parts) {
    if (part.trim().isEmpty) {
      if (!forgiving) return null;
      continue;
    }
    final selector = _parseCssSelector(part, depth + 1);
    if (selector == null) {
      if (!forgiving) return null;
      continue;
    }
    selectors.add(selector);
  }
  return (_CssPseudoClass(kind, selectors), close + 1);
}

bool _cssSelectorListStructureBalanced(String s) {
  var quote = 0;
  var brackets = 0;
  var parens = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 92) {
      i++;
      if (i >= s.length) return false;
      continue;
    }
    if (quote != 0) {
      if (c == quote) quote = 0;
      continue;
    }
    if (c == 39 || c == 34) {
      quote = c;
      continue;
    }
    if (c == 91) {
      brackets++;
    } else if (c == 93) {
      brackets--;
      if (brackets < 0) return false;
    } else if (c == 40) {
      parens++;
    } else if (c == 41) {
      parens--;
      if (parens < 0) return false;
    } else if (c == 123 || c == 125) {
      return false;
    }
  }
  return quote == 0 && brackets == 0 && parens == 0;
}

// 解析 nth-child(An+B of S) 的过滤子句；S 为复杂选择器列表，按同级元素
// 中匹配 S 的兄弟计数（当前元素也必须匹配 S）。逆向结构伪类仍需后续兄弟，
// 流式清洗保守跳过。
(int, int, List<_CssComplexSelector>)? _parseCssNthChildFormula(
  String raw,
  int depth,
) {
  final s = raw.trim();
  final match = _cssNthOfPattern.firstMatch(s);
  final formula = _parseCssAnPlusB(match == null ? s : match.group(1)!);
  if (formula == null) return null;
  if (match == null) return (formula.$1, formula.$2, const []);
  final filterRaw = match.group(2)!.trim();
  if (filterRaw.isEmpty) return null;
  final parts = _splitCssSelectorList(filterRaw);
  if (parts == null || parts.isEmpty) return null;
  final filter = <_CssComplexSelector>[];
  for (final part in parts) {
    if (part.trim().isEmpty) return null;
    final selector = _parseCssSelector(part, depth);
    if (selector == null) return null;
    filter.add(selector);
  }
  return (formula.$1, formula.$2, filter);
}

// 解析 An+B（odd/even/纯整数/An+B）；拒绝畸形符号或空白。
// 正向结构伪类只需已处理的兄弟，流式清洗无需回扫未来元素。
(int, int)? _parseCssAnPlusB(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return null;
  if (s == 'odd') return (2, 1);
  if (s == 'even') return (2, 0);
  var i = 0;
  var sign = 1;
  final first = s.codeUnitAt(0);
  if (first == 43 || first == 45) {
    if (first == 45) sign = -1;
    i++;
  }
  final digitsStart = i;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c < 48 || c > 57) break;
    i++;
  }
  final hasDigits = i > digitsStart;
  if (i >= s.length) {
    if (!hasDigits) return null;
    final value = int.tryParse(s.substring(0, i));
    return value == null ? null : (0, value);
  }
  if (s.codeUnitAt(i) != 110) return null;
  var a = sign;
  if (hasDigits) {
    final coefficient = int.tryParse(s.substring(digitsStart, i));
    if (coefficient == null) return null;
    a = sign * coefficient;
  }
  i++;
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  if (i == s.length) return (a, 0);
  final signCode = s.codeUnitAt(i);
  if (signCode != 43 && signCode != 45) return null;
  final bSign = signCode == 45 ? -1 : 1;
  i++;
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  final bStart = i;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c < 48 || c > 57) break;
    i++;
  }
  if (i == bStart || i != s.length) return null;
  final magnitude = int.tryParse(s.substring(bStart, i));
  return magnitude == null ? null : (a, bSign * magnitude);
}

bool _matchesCssAnPlusB(int a, int b, int position) {
  if (position < 1) return false;
  if (a == 0) return position == b;
  if (a > 0) {
    return position >= b && (position - b) % a == 0;
  }
  return position <= b && (b - position) % (-a) == 0;
}

int _cssTypePosition(_CssElement element) {
  final siblings = element.siblings;
  final end = element.siblingIndex < siblings.length
      ? element.siblingIndex
      : siblings.length;
  var position = 1;
  for (var i = 0; i < end; i++) {
    if (siblings[i].tag == element.tag) position++;
  }
  return position;
}

bool _cssFilterMatches(
  List<_CssComplexSelector> filter,
  _CssElement element,
  List<_CssElement> ancestors,
  int ancestorIndex,
) {
  for (final argument in filter) {
    if (_complexSelectorMatches(
      argument,
      element,
      ancestors,
      argument.parts.length - 1,
      ancestorIndex,
    )) {
      return true;
    }
  }
  return false;
}

bool _cssNthChildMatches(
  _CssPseudoClass pseudo,
  _CssElement element,
  List<_CssElement> ancestors,
  int ancestorIndex,
) {
  var position = element.siblingIndex + 1;
  if (pseudo.filter.isNotEmpty) {
    if (!_cssFilterMatches(pseudo.filter, element, ancestors, ancestorIndex)) {
      return false;
    }
    var matchedBefore = 0;
    final siblings = element.siblings;
    final limit = element.siblingIndex < siblings.length
        ? element.siblingIndex
        : siblings.length;
    for (var i = 0; i < limit; i++) {
      if (_cssFilterMatches(
        pseudo.filter,
        siblings[i],
        ancestors,
        ancestorIndex,
      )) {
        matchedBefore++;
      }
    }
    position = matchedBefore + 1;
  }
  return _matchesCssAnPlusB(pseudo.step, pseudo.offset, position);
}

int _findCssParenClose(String s, int openIndex) {
  var depth = 0;
  var quote = 0;
  for (var i = openIndex; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
        if (i >= s.length) return -1;
      } else if (c == quote) {
        quote = 0;
      }
      continue;
    }
    if (c == 92) {
      i++;
      if (i >= s.length) return -1;
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 40) {
      depth++;
    } else if (c == 41) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

(_CssAttributeSelector, int)? _parseCssAttributeSelector(String s, int start) {
  var i = start;
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  final parsedName = _parseCssIdentifier(s, i);
  if (parsedName == null) return null;
  final name = parsedName.$1.toLowerCase();
  i = parsedName.$2;
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  if (i >= s.length) return null;
  if (s.codeUnitAt(i) == 93) {
    return (_CssAttributeSelector(name), i + 1);
  }
  String? operator;
  final marker = s.codeUnitAt(i);
  if (marker == 61) {
    operator = '=';
    i++;
  } else if ((marker == 126 ||
          marker == 124 ||
          marker == 94 ||
          marker == 36 ||
          marker == 42) &&
      i + 1 < s.length &&
      s.codeUnitAt(i + 1) == 61) {
    operator = s.substring(i, i + 2);
    i += 2;
  } else {
    return null;
  }
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  if (i >= s.length) return null;
  String value;
  final quote = s.codeUnitAt(i);
  if (quote == 34 || quote == 39) {
    i++;
    final buffer = StringBuffer();
    var closed = false;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 92) {
        final escaped = _parseCssEscape(s, i, inString: true);
        if (escaped == null) return null;
        buffer.write(escaped.$1);
        i = escaped.$2;
      } else if (c == quote) {
        closed = true;
        i++;
        break;
      } else {
        buffer.writeCharCode(c);
        i++;
      }
    }
    if (!closed) return null;
    value = buffer.toString();
  } else {
    final buffer = StringBuffer();
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (_isCssWhitespace(c) || c == 93) break;
      if (c == 34 || c == 39 || c == 91 || c == 61) return null;
      if (c == 92) {
        final escaped = _parseCssEscape(s, i);
        if (escaped == null) return null;
        buffer.write(escaped.$1);
        i = escaped.$2;
        continue;
      }
      buffer.writeCharCode(c);
      i++;
    }
    if (buffer.isEmpty) return null;
    value = buffer.toString();
  }
  while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  var ignoreCase = false;
  if (i < s.length && s.codeUnitAt(i) != 93) {
    final flag = s.codeUnitAt(i);
    if (flag == 105 || flag == 73) {
      ignoreCase = true;
      i++;
    } else if (flag == 115 || flag == 83) {
      i++;
    } else {
      return null;
    }
    while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
      i++;
    }
  }
  if (i >= s.length || s.codeUnitAt(i) != 93) return null;
  return (_CssAttributeSelector(name, operator, value, ignoreCase), i + 1);
}

/// 接受后代（空白）、直接子代（`>`）、相邻兄弟（`+`）与通用兄弟（`~`）
/// 组合的 compound 选择器。属性选择器支持存在、精确、空白词、连字符、
/// 前后缀和包含匹配及可选 `i`/`s` 大小写标志；支持 :is()/:where()/:not()
/// 逻辑伪类，其他动态伪类、列组合符、命名空间等保守跳过整条规则。
_CssComplexSelector? _parseCssSelector(String raw, [int depth = 0]) {
  if (depth > 8) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  final parts = <_CssSelector>[];
  final combinators = <_CssCombinator>[];
  var i = 0;
  while (i < s.length) {
    final start = i;
    var bracketDepth = 0;
    var parenDepth = 0;
    var quote = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 92) {
        // 十六进制转义后的终止空白属于转义本身，不能当成后代组合符拆分。
        final escaped = _parseCssEscape(s, i);
        if (escaped == null) return null;
        i = escaped.$2;
        continue;
      }
      if (quote != 0) {
        i++;
        if (c == quote) quote = 0;
        continue;
      }
      if (c == 34 || c == 39) {
        quote = c;
        i++;
        continue;
      }
      if (c == 91) {
        bracketDepth++;
        i++;
        continue;
      }
      if (c == 93) {
        if (bracketDepth > 0) bracketDepth--;
        i++;
        continue;
      }
      if (c == 40) {
        parenDepth++;
        i++;
        continue;
      }
      if (c == 41) {
        if (parenDepth == 0) return null;
        parenDepth--;
        i++;
        continue;
      }
      if (bracketDepth == 0 &&
          parenDepth == 0 &&
          (_isCssWhitespace(c) || c == 62 || c == 43 || c == 126)) {
        break;
      }
      i++;
    }
    if (i > s.length || quote != 0 || bracketDepth != 0 || parenDepth != 0) {
      return null;
    }
    if (i == start) return null;
    final compound = _parseCssCompoundSelector(s.substring(start, i), depth);
    if (compound == null) return null;
    parts.add(compound);
    var sawWhitespace = false;
    while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
      sawWhitespace = true;
      i++;
    }
    if (i >= s.length) break;
    final combinatorCode = s.codeUnitAt(i);
    if (combinatorCode == 62 || combinatorCode == 43 || combinatorCode == 126) {
      combinators.add(switch (combinatorCode) {
        62 => _CssCombinator.child,
        43 => _CssCombinator.adjacentSibling,
        _ => _CssCombinator.generalSibling,
      });
      i++;
      while (i < s.length && _isCssWhitespace(s.codeUnitAt(i))) {
        i++;
      }
      if (i >= s.length) return null;
    } else if (sawWhitespace) {
      combinators.add(_CssCombinator.descendant);
    } else {
      return null;
    }
  }
  if (parts.isEmpty) return null;
  return _CssComplexSelector(parts, combinators);
}

bool _compoundSelectorMatches(
  _CssSelector selector,
  _CssElement element,
  List<_CssElement> ancestors,
  int ancestorIndex,
) {
  if (selector.tag != null && selector.tag != element.tag) return false;
  if (selector.id != null && selector.id != element.id) return false;
  for (final name in selector.classes) {
    if (!element.classes.contains(name)) return false;
  }
  for (final attribute in selector.attributes) {
    final actual = element.attributes[attribute.name];
    if (actual == null) return false;
    final operator = attribute.operator;
    if (operator == null) continue;
    var expected = attribute.value ?? '';
    var value = actual;
    if (attribute.ignoreCase) {
      expected = expected.toLowerCase();
      value = value.toLowerCase();
    }
    final matches = switch (operator) {
      '=' => value == expected,
      '~=' =>
        expected.isNotEmpty &&
            value.split(_cssWhitespacePattern).contains(expected),
      '|=' => value == expected || value.startsWith('$expected-'),
      '^=' => expected.isNotEmpty && value.startsWith(expected),
      r'$=' => expected.isNotEmpty && value.endsWith(expected),
      '*=' => expected.isNotEmpty && value.contains(expected),
      _ => false,
    };
    if (!matches) return false;
  }
  if (selector.pseudos.isNotEmpty) {
    for (final pseudo in selector.pseudos) {
      if (pseudo.kind == _CssPseudoKind.openKind) {
        if ((element.tag != 'details' && element.tag != 'dialog') ||
            !element.attributes.containsKey('open')) {
          return false;
        }
        continue;
      }
      if (pseudo.kind == _CssPseudoKind.structuralKind) {
        final position = element.siblingIndex + 1;
        final matched = switch (pseudo.structural!) {
          _CssStructuralPseudo.firstChild => position == 1,
          _CssStructuralPseudo.firstOfType => _cssTypePosition(element) == 1,
          _CssStructuralPseudo.nthChild => _cssNthChildMatches(
            pseudo,
            element,
            ancestors,
            ancestorIndex,
          ),
          _CssStructuralPseudo.nthOfType => _matchesCssAnPlusB(
            pseudo.step,
            pseudo.offset,
            _cssTypePosition(element),
          ),
        };
        if (!matched) return false;
        continue;
      }
      var matched = false;
      for (final argument in pseudo.selectors) {
        if (_complexSelectorMatches(
          argument,
          element,
          ancestors,
          argument.parts.length - 1,
          ancestorIndex,
        )) {
          matched = true;
          break;
        }
      }
      if (pseudo.kind == _CssPseudoKind.notKind ? matched : !matched) {
        return false;
      }
    }
  }
  return true;
}

bool _complexSelectorMatches(
  _CssComplexSelector selector,
  _CssElement element,
  List<_CssElement> ancestors, [
  int? partIndex,
  int? ancestorIndex,
]) {
  final part = partIndex ?? selector.parts.length - 1;
  final ancestor = ancestorIndex ?? ancestors.length - 1;
  if (!_compoundSelectorMatches(
    selector.parts[part],
    element,
    ancestors,
    ancestor,
  )) {
    return false;
  }
  if (part == 0) return true;
  final combinator = selector.combinators[part - 1];
  if (combinator == _CssCombinator.child) {
    if (ancestor < 0) return false;
    return _complexSelectorMatches(
      selector,
      ancestors[ancestor],
      ancestors,
      part - 1,
      ancestor - 1,
    );
  }
  if (combinator == _CssCombinator.adjacentSibling) {
    final previous = element.siblingIndex - 1;
    if (previous < 0 || previous >= element.siblings.length) return false;
    return _complexSelectorMatches(
      selector,
      element.siblings[previous],
      ancestors,
      part - 1,
      ancestor,
    );
  }
  if (combinator == _CssCombinator.generalSibling) {
    final start = element.siblingIndex - 1;
    if (start < 0 || start >= element.siblings.length) return false;
    for (var i = start; i >= 0; i--) {
      if (_complexSelectorMatches(
        selector,
        element.siblings[i],
        ancestors,
        part - 1,
        ancestor,
      )) {
        return true;
      }
    }
    return false;
  }
  for (var i = ancestor; i >= 0; i--) {
    if (_complexSelectorMatches(
      selector,
      ancestors[i],
      ancestors,
      part - 1,
      i - 1,
    )) {
      return true;
    }
  }
  return false;
}

_CssElement _cssElementIdentity(
  String tag,
  String attrsRaw, [
  List<_CssElement> siblings = const [],
  int? siblingIndex,
]) {
  final attributes = <String, String>{};
  String? id;
  var classes = const <String>[];
  for (final m in _attrPattern.allMatches(attrsRaw)) {
    final key = m.group(1)!.toLowerCase();
    if (attributes.containsKey(key)) continue;
    final value = _decodeCssAttributeValue(
      m.group(2) ?? m.group(3) ?? m.group(4) ?? '',
    );
    attributes[key] = value;
    if (key == 'class') {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) classes = trimmed.split(_cssWhitespacePattern);
    } else if (key == 'id') {
      id = value;
    }
  }
  return _CssElement(
    tag,
    id,
    classes,
    attributes,
    siblings,
    siblingIndex ?? siblings.length,
  );
}

String _decodeCssAttributeValue(String raw) {
  if (!raw.contains('&')) return raw;
  final out = StringBuffer();
  var i = 0;
  while (i < raw.length) {
    final amp = raw.indexOf('&', i);
    if (amp < 0) {
      out.write(raw.substring(i));
      break;
    }
    out.write(raw.substring(i, amp));
    final semi = raw.indexOf(';', amp + 1);
    if (semi < 0 || semi - amp > 14) {
      out.write('&');
      i = amp + 1;
      continue;
    }
    final entity = raw.substring(amp + 1, semi);
    String? decoded;
    switch (entity) {
      case 'amp':
        decoded = '&';
      case 'lt':
        decoded = '<';
      case 'gt':
        decoded = '>';
      case 'quot':
        decoded = '"';
      case 'apos':
        decoded = "'";
      case 'nbsp':
        decoded = '\u00A0';
    }
    if (decoded == null && entity.startsWith('#')) {
      final hex = entity.startsWith('#x') || entity.startsWith('#X');
      final value = int.tryParse(
        entity.substring(hex ? 2 : 1),
        radix: hex ? 16 : 10,
      );
      if (value != null &&
          value > 0 &&
          value <= 0x10FFFF &&
          !(value >= 0xD800 && value <= 0xDFFF)) {
        decoded = String.fromCharCodes(<int>[value]);
      }
    }
    if (decoded == null) {
      out.write('&');
      i = amp + 1;
    } else {
      out.write(decoded);
      i = semi + 1;
    }
  }
  return out.toString();
}

_ElementStyle _resolveElementStyle(
  String tag,
  String attrsRaw,
  _CssSheet sheet,
  List<_CssElement> ancestors, {
  List<_CssElement> siblings = const [],
  int? siblingIndex,
}) {
  if (attrsRaw.isEmpty && sheet.rules.isEmpty) return _ElementStyle.empty;
  String? id;
  String? hidden;
  var classes = const <String>[];
  var seenClass = false;
  final inlineStyles = <String>[];
  final attributes = <String, String>{};
  if (attrsRaw.isNotEmpty) {
    for (final m in _attrPattern.allMatches(attrsRaw)) {
      final key = m.group(1)!.toLowerCase();
      final rawValue = m.group(2) ?? m.group(3) ?? m.group(4) ?? '';
      final value = _decodeCssAttributeValue(rawValue);
      attributes.putIfAbsent(key, () => value);
      if (key == 'class' && !seenClass) {
        seenClass = true;
        final trimmed = value.trim();
        if (trimmed.isNotEmpty) classes = trimmed.split(_cssWhitespacePattern);
      } else if (key == 'id' && id == null) {
        id = value;
      } else if (key == 'style') {
        if (value.isNotEmpty) inlineStyles.add(value);
      } else if (key == 'hidden') {
        hidden = rawValue;
      }
    }
  }
  if (sheet.rules.isEmpty && inlineStyles.isEmpty) {
    return hidden == null ? _ElementStyle.empty : _ElementStyle(hidden: hidden);
  }
  final winners = <String, _CssWinner>{};
  final element = _CssElement(
    tag,
    id,
    classes,
    attributes,
    siblings,
    siblingIndex ?? siblings.length,
  );
  for (final rule in sheet.rules) {
    if (!_complexSelectorMatches(rule.selector, element, ancestors)) continue;
    final specificity = rule.selector.specificity;
    for (var i = 0; i < rule.declarations.length; i++) {
      _offerCss(winners, rule.declarations[i], specificity, rule.order, i);
    }
  }
  if (inlineStyles.isNotEmpty) {
    final declarations = _parseCssDeclarations(inlineStyles.join(';'));
    for (var i = 0; i < declarations.length; i++) {
      _offerCss(winners, declarations[i], 1000, 1 << 30, i);
    }
  }
  if (winners.isEmpty && hidden == null) return _ElementStyle.empty;
  return _ElementStyle(
    display: winners['display']?.value,
    visibility: winners['visibility']?.value,
    contentVisibility: winners['content-visibility']?.value,
    opacity: winners['opacity']?.value,
    hidden: hidden,
    presentationStyle: _buildPresentationStyle(winners),
  );
}

String? _buildPresentationStyle(Map<String, _CssWinner> winners) {
  if (winners.isEmpty) return null;
  final parts = <String>[];
  for (final property in _cssPresentationOrder) {
    final winner = winners[property];
    if (winner == null) continue;
    final safe = _sanitizePresentationValue(property, winner.value);
    if (safe != null) parts.add('$property: $safe');
  }
  return parts.isEmpty ? null : parts.join('; ');
}

bool _unsafeCssValue(String value) {
  if (value.length > 180) return true;
  const bad = [
    'url(',
    'expression(',
    'var(',
    'env(',
    'attr(',
    'image-set(',
    'javascript:',
    '@',
    '\\',
    '<',
    '>',
    '"',
    "'",
    '{',
    '}',
    ';',
    '/*',
    '*/',
  ];
  for (final fragment in bad) {
    if (value.contains(fragment)) return true;
  }
  return false;
}

List<String> _splitCssTokens(String value) {
  final result = <String>[];
  var depth = 0;
  var start = -1;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c == 40) {
      depth++;
    } else if (c == 41 && depth > 0) {
      depth--;
    }
    final space = c == 32 || c == 9 || c == 10 || c == 13;
    if (space && depth == 0) {
      if (start >= 0) {
        result.add(value.substring(start, i));
        start = -1;
      }
    } else if (start < 0) {
      start = i;
    }
  }
  if (start >= 0) result.add(value.substring(start));
  return result;
}

String? _sanitizeCssLength(
  String token, {
  double maxPx = 512,
  double maxEm = 32,
  double maxPercent = 200,
}) {
  final t = token.trim();
  if (t.isEmpty) return null;
  if (t == '0') return '0';
  final m = _cssLengthPattern.firstMatch(t);
  if (m == null) return null;
  final unit = m.group(2);
  if (unit == null) return null;
  final number = double.tryParse(m.group(1)!);
  if (number == null) return null;
  final limit = switch (unit) {
    'px' || 'pt' => maxPx,
    'em' || 'rem' => maxEm,
    '%' => maxPercent,
    _ => -1.0,
  };
  if (limit < 0 || number > limit) return null;
  return t;
}

String? _sanitizeCssColor(String value) {
  final v = value.trim();
  if (v.isEmpty || _unsafeCssValue(v)) return null;
  if (_cssHexColorPattern.hasMatch(v) ||
      _cssNamedColorPattern.hasMatch(v) ||
      _cssFunctionColorPattern.hasMatch(v)) {
    return v;
  }
  return null;
}

String? _sanitizeCssGradient(String value) {
  final v = value.trim();
  if (v.isEmpty || _unsafeCssValue(v)) return null;
  if (_cssGradientPattern.hasMatch(v)) return v;
  return null;
}

String? _sanitizeCssBorderShorthand(String value) {
  final v = value.trim();
  if (v.isEmpty || _unsafeCssValue(v)) return null;
  if (v == 'none' || v == '0') return v;
  final tokens = _splitCssTokens(v);
  if (tokens.isEmpty || tokens.length > 3) return null;
  final out = <String>[];
  for (final token in tokens) {
    if (_cssBorderStyles.contains(token)) {
      out.add(token);
      continue;
    }
    final color = _sanitizeCssColor(token);
    if (color != null) {
      out.add(color);
      continue;
    }
    final width = _sanitizeCssLength(token, maxPx: 32, maxEm: 2, maxPercent: 0);
    if (width != null) {
      out.add(width);
      continue;
    }
    return null;
  }
  return out.join(' ');
}

List<String>? _sanitizeCssTokenList(
  String value,
  String? Function(String token) sanitize, {
  int maxCount = 4,
}) {
  final v = value.trim();
  if (v.isEmpty || _unsafeCssValue(v)) return null;
  final tokens = _splitCssTokens(v);
  if (tokens.isEmpty || tokens.length > maxCount) return null;
  final out = <String>[];
  for (final token in tokens) {
    final safe = sanitize(token);
    if (safe == null) return null;
    out.add(safe);
  }
  return out;
}

String? _sanitizePresentationValue(String property, String value) {
  final v = value.trim();
  if (v.isEmpty || _unsafeCssValue(v)) return null;
  switch (property) {
    case 'color':
    case 'background-color':
      return _sanitizeCssColor(v);
    case 'background':
      if (v == 'none') return v;
      return _sanitizeCssGradient(v) ?? _sanitizeCssColor(v);
    case 'border':
    case 'border-top':
    case 'border-right':
    case 'border-bottom':
    case 'border-left':
      return _sanitizeCssBorderShorthand(v);
    case 'border-width':
      final tokens = _sanitizeCssTokenList(v, (token) {
        if (const {'thin', 'medium', 'thick'}.contains(token)) return token;
        return _sanitizeCssLength(token, maxPx: 32, maxEm: 2, maxPercent: 0);
      });
      return tokens?.join(' ');
    case 'border-style':
      final tokens = _sanitizeCssTokenList(
        v,
        (token) => _cssBorderStyles.contains(token) ? token : null,
      );
      return tokens?.join(' ');
    case 'border-color':
      final tokens = _sanitizeCssTokenList(v, _sanitizeCssColor);
      return tokens?.join(' ');
    case 'border-radius':
    case 'border-top-left-radius':
    case 'border-top-right-radius':
    case 'border-bottom-right-radius':
    case 'border-bottom-left-radius':
      final tokens = _sanitizeCssTokenList(v, (token) {
        return _sanitizeCssLength(token, maxPx: 128, maxEm: 8, maxPercent: 50);
      });
      return tokens?.join(' ');
    case 'border-collapse':
      return v == 'collapse' || v == 'separate' ? v : null;
    case 'font-weight':
      if (const {'normal', 'bold', 'bolder', 'lighter'}.contains(v)) {
        return v;
      }
      return _cssFontWeightPattern.hasMatch(v) ? v : null;
    case 'font-style':
      return const {'normal', 'italic', 'oblique'}.contains(v) ? v : null;
    case 'font-size':
      return _sanitizeCssLength(v, maxPx: 200, maxEm: 12, maxPercent: 400);
    case 'line-height':
      if (v == 'normal') return v;
      if (_cssLineHeightNumberPattern.hasMatch(v)) {
        final number = double.tryParse(v);
        if (number != null && number <= 5) return v;
      }
      return _sanitizeCssLength(v, maxPx: 200, maxEm: 10, maxPercent: 500);
    case 'letter-spacing':
      if (v == 'normal') return v;
      return _sanitizeCssLength(v, maxPx: 20, maxEm: 2, maxPercent: 50);
    case 'text-align':
      return const {
            'left',
            'right',
            'center',
            'justify',
            'start',
            'end',
          }.contains(v)
          ? v
          : null;
    case 'text-decoration':
      return const {'none', 'underline', 'line-through', 'overline'}.contains(v)
          ? v
          : null;
    case 'padding':
    case 'padding-top':
    case 'padding-right':
    case 'padding-bottom':
    case 'padding-left':
      final tokens = _sanitizeCssTokenList(v, (token) {
        return _sanitizeCssLength(token, maxPx: 128, maxEm: 8, maxPercent: 100);
      }, maxCount: property == 'padding' ? 4 : 1);
      return tokens?.join(' ');
    case 'margin':
    case 'margin-top':
    case 'margin-right':
    case 'margin-bottom':
    case 'margin-left':
      final tokens = _sanitizeCssTokenList(v, (token) {
        if (token == 'auto') return token;
        return _sanitizeCssLength(token, maxPx: 128, maxEm: 8, maxPercent: 100);
      }, maxCount: property == 'margin' ? 4 : 1);
      return tokens?.join(' ');
    case 'width':
      if (v == 'auto') return v;
      return _sanitizeCssLength(v, maxPx: 1280, maxEm: 80, maxPercent: 100);
    case 'max-width':
      if (v == 'none' || v == 'auto') return v;
      return _sanitizeCssLength(v, maxPx: 1280, maxEm: 80, maxPercent: 100);
    default:
      return null;
  }
}

const Set<String> _cssBorderStyles = {
  'none',
  'hidden',
  'dotted',
  'dashed',
  'solid',
  'double',
  'groove',
  'ridge',
  'inset',
  'outset',
};

void _offerCss(
  Map<String, _CssWinner> winners,
  _CssDeclaration declaration,
  int specificity,
  int order,
  int declarationIndex,
) {
  final current = winners[declaration.property];
  if (current != null &&
      !_cssWins(
        declaration.important,
        specificity,
        order,
        declarationIndex,
        current,
      )) {
    return;
  }
  winners[declaration.property] = _CssWinner(
    declaration.value,
    declaration.important,
    specificity,
    order,
    declarationIndex,
  );
}

bool _cssWins(
  bool important,
  int specificity,
  int order,
  int declarationIndex,
  _CssWinner current,
) {
  if (important != current.important) return important;
  if (specificity != current.specificity) {
    return specificity > current.specificity;
  }
  if (order != current.ruleOrder) return order > current.ruleOrder;
  return declarationIndex >= current.declarationIndex;
}

bool _isHiddenWithStyle(String tag, _ElementStyle style) {
  final hidden = style.hidden;
  if (hidden != null && _hiddenValueHides(tag, hidden, style)) return true;
  if (style.display == 'none') return true;
  if (_contentVisibilityHides(tag, style)) return true;
  final opacity = style.opacity;
  if (opacity != null && _opacityHides(opacity)) return true;
  return style.visibility == 'hidden' || style.visibility == 'collapse';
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

/// hidden 属性对应 UA 的 display:none，但作者显式 display（内联或样式表）
/// 可覆盖它。hidden="until-found" 则通过 content-visibility:hidden 隐藏，
/// 需显式可见 content-visibility 才能恢复；语义以 Chrome 探针为准。
bool _hiddenValueHides(String tag, String hidden, _ElementStyle style) {
  final display = style.display;
  if (display == 'none') return true;
  if (hidden.trim().toLowerCase() == 'until-found') {
    if (display != null && !_displayOverridesHidden(display)) return true;
    final contentVisibility = style.contentVisibility;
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

bool _contentVisibilityHides(String tag, _ElementStyle style) {
  if (style.contentVisibility != 'hidden') return false;
  final display = style.display;
  return display != null
      ? _contentVisibilityLayoutDisplays.contains(display)
      : _contentVisibilityBlockTags.contains(tag);
}

bool _isVisibilityOnlyHidden(String tag, _ElementStyle style) {
  final hidden = style.hidden;
  if (hidden != null && _hiddenValueHides(tag, hidden, style)) return false;
  final display = style.display;
  if (display == 'none') return false;
  if (_contentVisibilityHides(tag, style)) return false;
  final opacity = style.opacity;
  if (opacity != null && _opacityHides(opacity)) return false;
  final visibility = style.visibility;
  return visibility == 'hidden' || visibility == 'collapse';
}

bool _isExplicitlyVisible(String tag, _ElementStyle style) {
  final hidden = style.hidden;
  if (hidden != null && _hiddenValueHides(tag, hidden, style)) return false;
  final display = style.display;
  if (display == 'none') return false;
  if (_contentVisibilityHides(tag, style)) return false;
  final opacity = style.opacity;
  if (opacity != null && _opacityHides(opacity)) return false;
  return style.visibility == 'visible';
}

/// visibility:hidden 只隐藏继承该值的后代；显式 visibility:visible 的子树
/// 在浏览器中会重新可见。按文档顺序找出这些可见根，再交给正常清洗。
String _visibleDescendants(
  String input,
  _CssSheet sheet, {
  List<_CssElement> ancestors = const <_CssElement>[],
}) {
  final out = StringBuffer();
  final elementStack = <_CssElement>[];
  final childLists = <List<_CssElement>>[<_CssElement>[]];
  List<_CssElement> ancestry() => sheet.rules.isEmpty
      ? const <_CssElement>[]
      : <_CssElement>[...ancestors, ...elementStack];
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
      final close = _closeTagPattern.firstMatch(raw);
      if (close != null) {
        final closeName = close.group(1)!.toLowerCase();
        final index = elementStack.lastIndexWhere((e) => e.tag == closeName);
        if (index >= 0) {
          elementStack.removeRange(index, elementStack.length);
          childLists.removeRange(index + 1, childLists.length);
        }
      }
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
    final parentChildren = childLists.last;
    final siblingIndex = parentChildren.length;
    final style = _resolveElementStyle(
      name,
      attrs,
      sheet,
      ancestry(),
      siblings: parentChildren,
      siblingIndex: siblingIndex,
    );
    final identity = _cssElementIdentity(
      name,
      attrs,
      parentChildren,
      siblingIndex,
    );
    final selfClosing =
        _htmlVoidTags.contains(name) && attrs.trimRight().endsWith('/');
    if (_removeWithContent.contains(name) ||
        _rawTextTags.contains(name) ||
        _foreignContentTags.contains(name)) {
      parentChildren.add(identity);
      if (!selfClosing && !_htmlVoidTags.contains(name)) {
        i = _skipElement(input, gt + 1, name);
      } else {
        i = gt + 1;
      }
      continue;
    }
    if (name == 'dialog' &&
        !selfClosing &&
        !_htmlVoidTags.contains(name) &&
        !_hasOpenAttribute(attrs)) {
      parentChildren.add(identity);
      i = _skipElement(input, gt + 1, name);
      continue;
    }
    if (_isHiddenWithStyle(name, style) &&
        !_isVisibilityOnlyHidden(name, style) &&
        !_htmlVoidTags.contains(name)) {
      parentChildren.add(identity);
      if (!selfClosing) {
        i = _skipElement(input, gt + 1, name);
      } else {
        i = gt + 1;
      }
      continue;
    }
    if (_isExplicitlyVisible(name, style)) {
      // 交给正常清洗路径；它会把可见根加入同一个 parentChildren 列表，
      // 后续兄弟继续看到正确的元素顺序。
      if (_htmlVoidTags.contains(name)) {
        out.write(
          _sanitizeHtmlWithSheet(
            raw,
            sheet,
            ancestors: ancestry(),
            rootSiblings: parentChildren,
          ),
        );
        i = gt + 1;
        continue;
      }
      final bounds = _elementBounds(input, gt + 1, name);
      out.write(
        _sanitizeHtmlWithSheet(
          input.substring(lt, bounds.end),
          sheet,
          ancestors: ancestry(),
          rootSiblings: parentChildren,
        ),
      );
      i = bounds.end;
      continue;
    }
    parentChildren.add(identity);
    if (!selfClosing && !_htmlVoidTags.contains(name)) {
      elementStack.add(identity);
      childLists.add(<_CssElement>[]);
    }
    i = gt + 1;
  }
  return out.toString();
}

String _sanitizeAttrs(String tag, String raw, {String? presentationStyle}) {
  final hasPresentation =
      presentationStyle != null && presentationStyle.isNotEmpty;
  if (raw.isEmpty && !hasPresentation) return '';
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
  if (hasPresentation) {
    result.write(' style="${_escapeAttr(presentationStyle)}"');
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
