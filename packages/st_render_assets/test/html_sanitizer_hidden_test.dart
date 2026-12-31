import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

void main() {
  group('sanitizeHtml 隐藏元素保真', () {
    test('移除内联 display:none 元素及其后代，只保留可见正文', () {
      final html = sanitizeHtml(
        '<p>BEFORE</p><div style="display: none"><span>HIDE_INLINE</span>'
        '<div>HIDE_NESTED</div></div><p>AFTER</p>',
      );
      expect(html, '<p>BEFORE</p><p>AFTER</p>');
      expect(html, isNot(contains('HIDE_')));
    });

    test('处理 visibility:hidden、大小写、注释与 !important', () {
      final html = sanitizeHtml(
        'A<span style="DISPLAY: /* hidden */ NONE !important">HIDE_1</span>'
        'B<span style="visibility : hidden">HIDE_2</span>'
        'C<span style="visibility:collapse">HIDE_3</span>D',
      );
      expect(html, 'ABCD');
      expect(html, isNot(contains('HIDE_')));
    });

    test('hidden 布尔属性隐藏自身与嵌套同名元素的全部内容', () {
      final html = sanitizeHtml(
        'OUT<div hidden><div>HIDE_NESTED</div>HIDE_TAIL</div>'
        '<p>VISIBLE</p><hr hidden><span hidden="false">HIDE_FALSE</span>',
      );
      expect(html, 'OUT<p>VISIBLE</p>');
      expect(html, isNot(contains('HIDE_')));
    });

    test('未闭合或畸形隐藏元素隐藏到结尾，不泄露后续正文', () {
      final html = sanitizeHtml(
        'BEFORE<div style="display:none">HIDE<div>INNER',
      );
      expect(html, 'BEFORE');
      expect(html, isNot(contains('HIDE')));
    });

    test('带 hidden 的未知空元素不会吞掉后续可见正文', () {
      final html = sanitizeHtml(
        '<img hidden alt="HIDE_IMG"><input hidden><p>VISIBLE</p>',
      );
      expect(html, '<p>VISIBLE</p>');
    });

    test('仅隐藏可明确判断的声明，普通样式仍只去属性不丢可见内容', () {
      final html = sanitizeHtml(
        '<p style="display:block;visibility:visible">SHOW</p>'
        '<span title="hidden">TITLE_HIDDEN_TEXT</span>'
        '<div class="hidden">CLASS_HIDDEN_UNKNOWN</div>'
        '<span style="display:inline-block">INLINE_BLOCK</span>',
      );
      expect(html, contains('<p>SHOW</p>'));
      expect(html, contains('<span title="hidden">TITLE_HIDDEN_TEXT</span>'));
      expect(html, contains('<div class="hidden">CLASS_HIDDEN_UNKNOWN</div>'));
      expect(html, contains('<span>INLINE_BLOCK</span>'));
      expect(html, isNot(contains('style=')));
    });

    test('后置或更高优先级的可见声明覆盖先前的隐藏声明', () {
      final html = sanitizeHtml(
        '<p style="display:none;display:block">SHOW_LATER_DISPLAY</p>'
        '<span style="display:block!important;display:none">SHOW_IMPORTANT</span>'
        '<span style="display:none!important;display:block!important">'
        'SHOW_LATER_IMPORTANT</span>'
        '<span style="visibility:hidden;visibility:visible">SHOW_VISIBLE</span>'
        '<span style="visibility:visible!important;visibility:hidden">'
        'SHOW_IMPORTANT_VISIBLE</span>',
      );
      expect(html, contains('SHOW_LATER_DISPLAY'));
      expect(html, contains('SHOW_IMPORTANT'));
      expect(html, contains('SHOW_LATER_IMPORTANT'));
      expect(html, contains('SHOW_VISIBLE'));
      expect(html, contains('SHOW_IMPORTANT_VISIBLE'));
      expect(html, isNot(contains('style=')));
    });

    test('识别 ! important 的空格写法并遵守声明优先级', () {
      final html = sanitizeHtml(
        'A<span style="display:none ! important">HIDE_SPACED</span>B'
        '<span style="visibility:collapse ! important">HIDE_COLLAPSE</span>C'
        '<span style="display:block!important;display:none">VISIBLE_WINS</span>',
      );
      expect(html, contains('ABC'));
      expect(html, isNot(contains('HIDE_')));
      expect(html, contains('VISIBLE_WINS'));
    });

    test('未展开的 details 只保留首个 summary，隐藏其余正文', () {
      final html = sanitizeHtml(
        'BEFORE<details class="card"><summary>SUMMARY_TEXT</summary>'
        '<p>HIDE_DETAILS_BODY</p><details><summary>HIDE_NESTED</summary>'
        '<span>HIDE_NESTED_BODY</span></details></details>AFTER',
      );
      expect(html, contains('BEFORE'));
      expect(html, contains('SUMMARY_TEXT'));
      expect(html, contains('AFTER'));
      expect(html, isNot(contains('HIDE_')));
      expect(html, isNot(contains('open')));
    });

    test('展开的 details 保留 open 与正文；缺失 summary 的未展开详情隐藏正文', () {
      final open = sanitizeHtml(
        '<details open="false"><summary>OPEN_SUMMARY</summary>'
        '<p>OPEN_BODY</p></details>',
      );
      expect(open, contains('<details open>'));
      expect(open, contains('OPEN_SUMMARY'));
      expect(open, contains('OPEN_BODY'));

      final noSummary = sanitizeHtml(
        '<details><p>HIDE_NO_SUMMARY</p></details><p>VISIBLE</p>',
      );
      expect(noSummary, contains('VISIBLE'));
      expect(noSummary, isNot(contains('HIDE_NO_SUMMARY')));
    });

    test('未闭合的未展开 details 隐藏到结尾，不泄漏后续内容', () {
      final html = sanitizeHtml(
        'BEFORE<details><summary>ONLY_SUMMARY</summary>'
        '<p>HIDE_UNCLOSED_BODY</p>TAIL_HIDDEN',
      );
      expect(html, contains('BEFORE'));
      expect(html, contains('ONLY_SUMMARY'));
      expect(html, isNot(contains('HIDE_UNCLOSED_BODY')));
      expect(html, isNot(contains('TAIL_HIDDEN')));
    });

    test('未展开的 dialog 隐藏嵌套内容，展开态只去标签保留正文', () {
      final closed = sanitizeHtml(
        'BEFORE<dialog class="modal"><p>HIDE_DIALOG</p>'
        '<dialog open="false"><p>HIDE_NESTED_OPEN</p></dialog></dialog>AFTER',
      );
      expect(closed, 'BEFOREAFTER');
      expect(closed, isNot(contains('HIDE_')));
      expect(closed, isNot(contains('dialog')));

      final open = sanitizeHtml(
        '<DIALOG open="false"><p>OPEN_DIALOG</p></DIALOG>'
        '<dialog data-open="yes"><p>HIDE_DATA_OPEN</p></dialog>'
        '<dialog open hidden><p>HIDE_HIDDEN</p></dialog>'
        '<dialog open style="display:none"><p>HIDE_STYLE</p></dialog>'
        '<dialog open/>OPEN_SELF_CLOSING</dialog>',
      );
      expect(open, '<p>OPEN_DIALOG</p>OPEN_SELF_CLOSING');
      expect(open, isNot(contains('HIDE_')));
    });

    test('非 void 的自闭合隐藏/危险容器按 HTML 开始标签隐藏后代', () {
      final html = sanitizeHtml(
        'A<div hidden/>HIDE_DIV</div>'
        'B<span style="visibility:hidden"/>HIDE_SPAN</span>'
        'C<dialog/>HIDE_DIALOG</dialog>'
        'D<details/>HIDE_DETAILS</details>'
        'E<script/>HIDE_SCRIPT</script>'
        'F<style/>HIDE_STYLE</style>'
        'G<iframe/>HIDE_IFRAME</iframe>'
        'H<template/>HIDE_TEMPLATE</template>I',
      );
      expect(html, 'ABCDEFGHI');
      expect(html, isNot(contains('HIDE_')));
    });

    test('隐藏容器内同名的 HTML 自闭合写法不提前结束外层隐藏', () {
      final html = sanitizeHtml(
        'A<div hidden><div/>HIDE_DIV_INNER</div>STILL_HIDDEN</div>'
        'B<dialog><dialog/>HIDE_DIALOG_INNER</dialog>'
        'STILL_DIALOG_HIDDEN</dialog>C',
      );
      expect(html, 'ABC');
      expect(html, isNot(contains('HIDE_')));
      expect(html, isNot(contains('STILL_')));
    });

    test('隐藏容器内的原始文本结束标记不会提前结束外层隐藏', () {
      final html = sanitizeHtml(
        'A<div hidden><script>"</div><b>HIDE_SCRIPT_TEXT</b>"</script>'
        '<span>HIDE_DIV_AFTER</span></div>B',
      );
      expect(html, 'AB');
      expect(html, isNot(contains('HIDE_')));
    });

    test('带 open 的非 void 自闭合容器仍保留可见正文', () {
      final html = sanitizeHtml(
        '<details open/>OPEN_DETAILS</details>'
        '<dialog open/>OPEN_DIALOG</dialog>',
      );
      expect(html, '<details open>OPEN_DETAILS</details>OPEN_DIALOG');
    });

    test('原始文本容器与外来内容的嵌套边界不吞掉后续可见正文', () {
      final html = sanitizeHtml(
        'A<script><script/>HIDE_SCRIPT</script>B'
        '<style><style/>HIDE_STYLE</style>C'
        '<svg><svg/></svg>D',
      );
      expect(html, 'ABCD');
      expect(html, isNot(contains('HIDE_')));
    });

    test('未闭合或嵌套同名的未展开 dialog 不泄漏后续正文', () {
      final unclosed = sanitizeHtml(
        'BEFORE<dialog><div>HIDE_UNCLOSED</div><dialog>HIDE_INNER',
      );
      expect(unclosed, 'BEFORE');
      expect(unclosed, isNot(contains('HIDE_')));

      final closedAfterNested = sanitizeHtml(
        'A<dialog><dialog><span>HIDE_NESTED_BODY</span></dialog>'
        '<p>HIDE_AFTER_NESTED</p></dialog>B<p>VISIBLE</p>',
      );
      expect(closedAfterNested, 'AB<p>VISIBLE</p>');
      expect(closedAfterNested, isNot(contains('HIDE_')));
    });

    test('浏览器不显示的 noembed/noframes 原始文本容器不泄漏正文', () {
      final closed = sanitizeHtml(
        'A<noembed>HIDE_NOEMBED<b>RAW_TEXT</b></noembed>'
        'B<noFrames class="legacy">HIDE_NOFRAMES</noframes>C',
      );
      expect(closed, 'ABC');
      expect(closed, isNot(contains('HIDE_')));
      expect(closed, isNot(contains('RAW_TEXT')));
    });

    test('自闭合或未闭合的 noembed/noframes 仍按原始文本容器隐藏', () {
      final selfClosing = sanitizeHtml(
        'A<noembed/>HIDE_NOEMBED</noembed>'
        'B<noframes/>HIDE_NOFRAMES</noframes>C',
      );
      expect(selfClosing, 'ABC');
      expect(selfClosing, isNot(contains('HIDE_')));

      final unclosed = sanitizeHtml(
        'A<noembed>HIDE_UNCLOSED<div>VISIBLE_AFTER</div>',
      );
      expect(unclosed, 'A');
      expect(unclosed, isNot(contains('VISIBLE_AFTER')));
    });

    test('浏览器不显示的 fallback 与数据列表容器不泄漏正文', () {
      final html = sanitizeHtml(
        'A<datalist><option>HIDE_DATALIST</option></datalist>B'
        '<progress value="1">HIDE_PROGRESS</progress>C'
        '<meter value="1">HIDE_METER</meter>D'
        '<fencedframe>HIDE_FENCEDFRAME</fencedframe>E'
        '<ruby>漢<rp>(</rp><rt>kan</rt></ruby>F',
      );
      expect(html, contains('A'));
      expect(html, contains('B'));
      expect(html, contains('C'));
      expect(html, contains('D'));
      expect(html, contains('E'));
      expect(html, contains('漢kan'));
      expect(html, contains('F'));
      expect(html, isNot(contains('HIDE_')));
      expect(html, isNot(contains('(')));
      expect(html, isNot(contains(')')));
    });

    test('未闭合的 datalist/progress fallback 容器隐藏到结尾', () {
      final unclosed = sanitizeHtml(
        'BEFORE<datalist><option>HIDE_DATALIST<div>VISIBLE_AFTER</div>',
      );
      expect(unclosed, 'BEFORE');
      expect(unclosed, isNot(contains('VISIBLE_AFTER')));
    });

    test('content-visibility hidden 只隐藏可建立布局包含的容器', () {
      final html = sanitizeHtml(
        'A<div style="content-visibility:hidden">HIDE_BLOCK'
        '<p>HIDE_NESTED</p></div>B'
        '<p style="content-visibility : HIDDEN !important">HIDE_IMPORTANT</p>'
        'C<span>VISIBLE_INLINE_SPAN</span>'
        '<div style="display:inline;content-visibility:hidden">'
        'VISIBLE_INLINE_DIV</div>'
        '<span style="display:inline-block;content-visibility:hidden">'
        'HIDE_INLINE_BLOCK</span>'
        '<div style="display:contents;content-visibility:hidden">'
        'VISIBLE_CONTENTS</div>'
        '<span style="content-visibility:auto">VISIBLE_AUTO</span>'
        '<div style="content-visibility:hidden;'
        'content-visibility:visible !important">VISIBLE_IMPORTANT</div>'
        '<div style="content-visibility:hidden !important;'
        'content-visibility:visible">HIDE_IMPORTANT_WINS</div>D',
      );
      expect(html, contains('A'));
      expect(html, contains('B'));
      expect(html, contains('C'));
      expect(html, contains('VISIBLE_INLINE_SPAN'));
      expect(html, contains('VISIBLE_INLINE_DIV'));
      expect(html, contains('VISIBLE_CONTENTS'));
      expect(html, contains('VISIBLE_AUTO'));
      expect(html, contains('VISIBLE_IMPORTANT'));
      expect(html, contains('D'));
      expect(html, isNot(contains('HIDE_BLOCK')));
      expect(html, isNot(contains('HIDE_NESTED')));
      expect(html, isNot(contains('HIDE_IMPORTANT')));
      expect(html, isNot(contains('HIDE_INLINE_BLOCK')));
    });

    test('content-visibility hidden 覆盖标准块级标签 menu/dir/center 等', () {
      const tags = ['menu', 'dir', 'center', 'hgroup', 'legend', 'search'];
      final input = StringBuffer('BEFORE');
      for (final tag in tags) {
        input.write('<$tag style="content-visibility:hidden">HIDE_$tag</$tag>');
      }
      input.write('AFTER');
      final html = sanitizeHtml(input.toString());
      expect(html, contains('BEFORE'));
      expect(html, contains('AFTER'));
      for (final tag in tags) {
        expect(html, isNot(contains('HIDE_$tag')), reason: tag);
      }
    });

    test('visibility hidden 祖先下显式 visibility visible 后代保持可见', () {
      final html = sanitizeHtml(
        'A<div style="visibility:hidden">HIDE_PARENT'
        '<span style="visibility:visible">SHOW_CHILD '
        '<b>SHOW_BOLD</b><span style="visibility:hidden">'
        'HIDE_NESTED<span style="visibility:visible">SHOW_NESTED</span>'
        '</span></span>HIDE_TAIL</div>'
        '<div style="display:none;visibility:visible">HIDE_DISPLAY</div>B',
      );
      expect(html, contains('A'));
      expect(html, contains('B'));
      expect(html, contains('SHOW_CHILD'));
      expect(html, contains('<b>SHOW_BOLD</b>'));
      expect(html, contains('SHOW_NESTED'));
      expect(html, isNot(contains('HIDE_PARENT')));
      expect(html, isNot(contains('HIDE_NESTED')));
      expect(html, isNot(contains('HIDE_TAIL')));
      expect(html, isNot(contains('HIDE_DISPLAY')));
    });

    test('hidden 属性可被显式 display 覆盖，且不绕过 !important', () {
      final html = sanitizeHtml(
        '<p>BEFORE</p>'
        '<p hidden style="display:block">SHOW_BLOCK</p>'
        '<p hidden style="display:flex !important">SHOW_FLEX_IMPORTANT</p>'
        '<p hidden style="display:none;display:grid">SHOW_LAST_GRID</p>'
        '<p hidden style="display:block!important;display:none">'
        'SHOW_BLOCK_IMPORTANT</p>'
        '<p hidden style="display:revert">SHOW_REVERT</p>'
        '<p hidden style="display:none !important">HIDE_NONE</p>'
        '<p hidden style="display:banana">HIDE_INVALID</p>'
        '<p hidden>HIDE_PLAIN</p>'
        '<p>AFTER</p>',
      );
      expect(html, contains('BEFORE'));
      expect(html, contains('AFTER'));
      expect(html, contains('SHOW_BLOCK'));
      expect(html, contains('SHOW_FLEX_IMPORTANT'));
      expect(html, contains('SHOW_LAST_GRID'));
      expect(html, contains('SHOW_BLOCK_IMPORTANT'));
      expect(html, contains('SHOW_REVERT'));
      expect(html, isNot(contains('HIDE_NONE')));
      expect(html, isNot(contains('HIDE_INVALID')));
      expect(html, isNot(contains('HIDE_PLAIN')));
    });

    test('hidden 覆盖后的 visibility/content-visibility 与 until-found 保真', () {
      final html = sanitizeHtml(
        '<div hidden style="display:block;visibility:hidden">HIDE_PARENT'
        '<span style="visibility:visible">SHOW_VISIBLE_CHILD</span></div>'
        '<p hidden="until-found" style="content-visibility:visible">'
        'SHOW_UNTIL_VISIBLE</p>'
        '<p hidden="until-found" style="content-visibility:auto">'
        'SHOW_UNTIL_AUTO</p>'
        '<p hidden="until-found" style="display:block">'
        'HIDE_UNTIL_DEFAULT</p>'
        '<p hidden="until-found" '
        'style="display:block;content-visibility:hidden">'
        'HIDE_UNTIL_HIDDEN</p>'
        '<p hidden style="display:block;content-visibility:hidden">'
        'HIDE_CV_OVERRIDE</p>'
        '<p>AFTER</p>',
      );
      expect(html, contains('SHOW_VISIBLE_CHILD'));
      expect(html, contains('SHOW_UNTIL_VISIBLE'));
      expect(html, contains('SHOW_UNTIL_AUTO'));
      expect(html, contains('AFTER'));
      expect(html, isNot(contains('HIDE_PARENT')));
      expect(html, isNot(contains('HIDE_UNTIL_DEFAULT')));
      expect(html, isNot(contains('HIDE_UNTIL_HIDDEN')));
      expect(html, isNot(contains('HIDE_CV_OVERRIDE')));
    });

    test('opacity 为零时隐藏整棵子树，并遵守声明优先级与可见值', () {
      final html = sanitizeHtml(
        'BEFORE'
        '<div style="opacity:0">HIDE_ZERO'
        '<span style="opacity:1">HIDE_CHILD</span>'
        '<p style="display:block!important">HIDE_CHILD_BLOCK</p></div>'
        '<span style="opacity:+0">HIDE_PLUS_ZERO</span>'
        '<span style="opacity:0.0">HIDE_DOT_ZERO</span>'
        '<span style="opacity:.0">HIDE_LEADING_DOT</span>'
        '<span style="opacity:-1">HIDE_NEG</span>'
        '<span style="opacity:-10%">HIDE_NEG_PERCENT</span>'
        '<span style="opacity:0%">HIDE_PERCENT</span>'
        '<span style="opacity:0e5">HIDE_EXP</span>'
        '<span style="opacity:calc(0)">HIDE_CALC</span>'
        '<span style="opacity:calc(0 + 0)">HIDE_CALC_SUM</span>'
        '<span style="opacity:calc(0 * 5)">HIDE_CALC_MUL</span>'
        '<span style="opacity:calc(0 / 2)">HIDE_CALC_DIV</span>'
        '<span style="opacity:calc(1 - 1)">HIDE_CALC_SUB</span>'
        '<span style="opacity:calc(1% - 1%)">HIDE_CALC_PERCENT</span>'
        '<span style="opacity:calc(0% * 5)">HIDE_PERCENT_MUL</span>'
        '<span style="opacity:calc(0 / 0)">HIDE_CALC_NAN</span>'
        '<span style="opacity:calc(0 * (1 / 0))">HIDE_CALC_NAN_PRODUCT</span>'
        '<span style="opacity:calc(0% / 0)">HIDE_PERCENT_NAN</span>'
        '<span style="opacity:calc(-1 / 0)">HIDE_CALC_NEG_INF</span>'
        '<span style="opacity:min(0,1)">HIDE_MIN</span>'
        '<span style="opacity:clamp(0,0,0)">HIDE_CLAMP</span>'
        '<span style="opacity:max(-1,0)">HIDE_MAX</span>'
        '<span style="opacity:0!important;opacity:1">HIDE_IMPORTANT_ZERO</span>'
        '<span style="opacity:1;opacity:0!important">HIDE_LAST_IMPORTANT</span>'
        '<span style="opacity:0;opacity:1">SHOW_LATER_ONE</span>'
        '<span style="opacity:1e-3">SHOW_TINY</span>'
        '<span style="opacity:calc(1 / 0)">SHOW_INFINITY</span>'
        '<span style="opacity:calc(10% / 0)">SHOW_PERCENT_INFINITY</span>'
        '<span style="opacity:calc(10% / 2)">SHOW_PERCENT_DIV</span>'
        '<span style="opacity:calc(0 + 0%)">SHOW_INVALID_MIX</span>'
        '<span style="opacity:calc(100% + 0)">SHOW_INVALID_MIX_PERCENT</span>'
        '<span style="opacity:(0)">SHOW_TOPLEVEL_PAREN</span>'
        '<span style="opacity:0 + 0">SHOW_TOPLEVEL_SUM</span>'
        '<span style="opacity:calc(0) + calc(0)">SHOW_TOPLEVEL_CALC_SUM</span>'
        '<span style="opacity:-calc(0)">SHOW_TOPLEVEL_NEG_FUNC</span>'
        '<span style="opacity:calc(0) * 0">SHOW_TOPLEVEL_MUL</span>'
        '<span style="opacity:0px">SHOW_INVALID_UNIT</span>'
        '<span style="opacity:var(--o)">SHOW_VAR</span>'
        '<span style="opacity:none">SHOW_INVALID</span>'
        'AFTER',
      );
      expect(html, contains('BEFORE'));
      expect(html, contains('AFTER'));
      expect(html, isNot(contains('HIDE_')));
      for (final marker in [
        'SHOW_LATER_ONE',
        'SHOW_TINY',
        'SHOW_INFINITY',
        'SHOW_PERCENT_INFINITY',
        'SHOW_PERCENT_DIV',
        'SHOW_INVALID_MIX',
        'SHOW_INVALID_MIX_PERCENT',
        'SHOW_TOPLEVEL_PAREN',
        'SHOW_TOPLEVEL_SUM',
        'SHOW_TOPLEVEL_CALC_SUM',
        'SHOW_TOPLEVEL_NEG_FUNC',
        'SHOW_TOPLEVEL_MUL',
        'SHOW_INVALID_UNIT',
        'SHOW_VAR',
        'SHOW_INVALID',
      ]) {
        expect(html, contains(marker));
      }
    });

    test('未闭合的 opacity:0 容器隐藏到结尾，不泄漏后续正文', () {
      final html = sanitizeHtml(
        'BEFORE<div style="opacity:0">HIDE_OPACITY<div>INNER',
      );
      expect(html, 'BEFORE');
      expect(html, isNot(contains('HIDE_OPACITY')));
    });
  });

  group('sanitizeHtml 同消息样式表简单选择器', () {
    test('简单 class/tag/选择器列表隐藏匹配元素且不输出 style 标签', () {
      final html = sanitizeHtml(
        '<style>'
        '.hidden { display: none; }'
        '.drop-one, .drop-two { visibility: collapse; }'
        'span.secret { opacity: 0; }'
        '</style>'
        '<p>BEFORE</p>'
        '<div class="hidden">HIDE_CLASS<span>HIDE_NESTED</span></div>'
        '<p class="drop-two">HIDE_LIST</p>'
        '<span class="secret">HIDE_SPAN</span>'
        '<div class="secret">SHOW_OTHER_TAG</div>'
        '<p>AFTER</p>',
      );
      expect(html, contains('<p>BEFORE</p>'));
      expect(html, contains('<div class="secret">SHOW_OTHER_TAG</div>'));
      expect(html, contains('<p>AFTER</p>'));
      expect(html, isNot(contains('HIDE_CLASS')));
      expect(html, isNot(contains('HIDE_NESTED')));
      expect(html, isNot(contains('HIDE_LIST')));
      expect(html, isNot(contains('HIDE_SPAN')));
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('style=')));
      expect(html, isNot(contains('display')));
    });

    test('样式表标签名大小写不敏感且扫描快路径保留隐藏语义', () {
      final html = sanitizeHtml(
        '<STYLE TYPE="text/css">'
        '.case-hide { display: none; }'
        '</STYLE>'
        '<p>SHOW_AFTER_UPPERCASE_STYLE</p>'
        '<p class="case-hide">HIDE_UPPERCASE_STYLE</p>',
      );
      expect(html, contains('SHOW_AFTER_UPPERCASE_STYLE'));
      expect(html, isNot(contains('HIDE_UPPERCASE_STYLE')));
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('<STYLE')));
    });

    test('样式表级联遵守 specificity、顺序、!important 与 hidden 覆盖', () {
      final html = sanitizeHtml(
        '<style>'
        '.card { display: none; }'
        '.card.open { display: block; }'
        '.order { display: none; }'
        '.order { display: block; }'
        '.locked { display: none !important; }'
        '.inline-win { display: none; }'
        '.attr-show { display: block; }'
        '</style>'
        '<p class="card">HIDE_CARD</p>'
        '<p class="card open">SHOW_MORE_SPECIFIC</p>'
        '<p class="order">SHOW_LATER_RULE</p>'
        '<p class="locked" style="display:block">HIDE_IMPORTANT_RULE</p>'
        '<p class="inline-win" style="display:block">SHOW_INLINE</p>'
        '<p class="attr-show" hidden>SHOW_HIDDEN_ATTR</p>',
      );
      expect(html, contains('SHOW_MORE_SPECIFIC'));
      expect(html, contains('SHOW_LATER_RULE'));
      expect(html, contains('SHOW_INLINE'));
      expect(html, contains('SHOW_HIDDEN_ATTR'));
      expect(html, isNot(contains('HIDE_CARD')));
      expect(html, isNot(contains('HIDE_IMPORTANT_RULE')));
    });

    test('样式表 visibility hidden 与 visible 后代仍按可见根恢复', () {
      final html = sanitizeHtml(
        '<style>'
        '.secret { visibility: hidden; }'
        '.show { visibility: visible; }'
        '</style>'
        'A<div class="secret">HIDE_PARENT'
        '<span class="show">SHOW_CHILD <b>SHOW_BOLD</b>'
        '<span class="secret">HIDE_NESTED'
        '<span class="show">SHOW_NESTED</span></span></span>'
        'HIDE_TAIL</div>B',
      );
      expect(html, contains('SHOW_CHILD'));
      expect(html, contains('<b>SHOW_BOLD</b>'));
      expect(html, contains('SHOW_NESTED'));
      expect(html, isNot(contains('HIDE_PARENT')));
      expect(html, isNot(contains('HIDE_NESTED')));
      expect(html, isNot(contains('HIDE_TAIL')));
    });

    test('复杂选择器、@media、注释与 template 内样式不误隐藏正文', () {
      final html = sanitizeHtml(
        '<!-- <style>.commented { display:none }</style> -->'
        '<template><style>.templated { display:none }</style></template>'
        '<style>'
        '.outer .inner { display: none; }'
        '.media-only:hover { display: none; }'
        '@media (min-width: 1px) { .responsive { display: none; } }'
        '@import url("https://example.invalid/ignored.css");'
        '.after-import { display: none; }'
        '</style>'
        '<div class="inner">SHOW_PLAIN_INNER</div>'
        '<div class="media-only">SHOW_PSEUDO</div>'
        '<div class="responsive">SHOW_MEDIA</div>'
        '<div class="after-import">HIDE_AFTER_IMPORT</div>'
        '<div class="commented">SHOW_COMMENTED</div>'
        '<div class="templated">SHOW_TEMPLATED</div>',
      );
      for (final marker in [
        'SHOW_PLAIN_INNER',
        'SHOW_PSEUDO',
        'SHOW_MEDIA',
        'SHOW_COMMENTED',
        'SHOW_TEMPLATED',
      ]) {
        expect(html, contains(marker));
      }
      expect(html, isNot(contains('HIDE_AFTER_IMPORT')));
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('display:none')));
    });

    test('后代复合选择器按祖先关系隐藏并保留无祖先上下文的元素', () {
      final html = sanitizeHtml(
        '<style>'
        '.panel .secret { display: none; }'
        '.panel .lock { display: none; }'
        '.lock { display: block; }'
        '</style>'
        '<div class="panel">'
        'PANEL_START'
        '<div class="secret">HIDE_DESC<span>HIDE_DESC_NESTED</span></div>'
        '<div class="wrapper"><div class="secret">HIDE_DESC_DEEP</div></div>'
        '<div class="lock">HIDE_MORE_SPECIFIC</div>'
        '</div>'
        '<div class="secret">SHOW_STANDALONE_SECRET</div>'
        '<div class="lock" style="display:block">SHOW_INLINE_LOCK</div>',
      );
      expect(html, contains('PANEL_START'));
      expect(html, contains('SHOW_STANDALONE_SECRET'));
      expect(html, contains('SHOW_INLINE_LOCK'));
      expect(html, isNot(contains('HIDE_DESC')));
      expect(html, isNot(contains('HIDE_DESC_NESTED')));
      expect(html, isNot(contains('HIDE_DESC_DEEP')));
      expect(html, isNot(contains('HIDE_MORE_SPECIFIC')));
    });

    test('子代组合符只匹配直接子元素并能被可见后代恢复', () {
      final html = sanitizeHtml(
        '<style>'
        '.panel > .direct { visibility: hidden; }'
        '.panel > .gone { display: none; }'
        '.panel .visible { visibility: visible; }'
        '</style>'
        '<div class="panel">'
        'PANEL_START'
        '<div class="direct">HIDE_DIRECT'
        '<span class="visible">SHOW_CHILD_DESC</span></div>'
        '<div class="gone">HIDE_GONE</div>'
        '<div class="wrapper"><div class="direct">SHOW_NON_CHILD</div>'
        '<div class="gone">SHOW_WRAPPED_GONE</div></div>'
        '</div>',
      );
      expect(html, contains('PANEL_START'));
      expect(html, contains('SHOW_CHILD_DESC'));
      expect(html, contains('SHOW_NON_CHILD'));
      expect(html, contains('SHOW_WRAPPED_GONE'));
      expect(html, isNot(contains('HIDE_DIRECT')));
      expect(html, isNot(contains('HIDE_GONE')));
    });

    test('属性选择器存在与等值匹配隐藏元素且不输出原始属性', () {
      final html = sanitizeHtml(
        '<style>'
        '.card[data-state="closed"] .body { display: none; }'
        '[data-flag] { visibility: hidden; }'
        '</style>'
        '<div class="card" data-state="closed">CARD_START'
        '<span class="body">HIDE_EQ<span>HIDE_EQ_NESTED</span></span></div>'
        '<div class="card" data-state="open">'
        '<span class="body">SHOW_OPEN</span></div>'
        '<div data-flag>HIDE_PRESENCE</div>'
        '<div data-flag="false">HIDE_PRESENCE_VALUE</div>',
      );
      expect(html, contains('CARD_START'));
      expect(html, contains('SHOW_OPEN'));
      expect(html, isNot(contains('HIDE_EQ')));
      expect(html, isNot(contains('HIDE_EQ_NESTED')));
      expect(html, isNot(contains('HIDE_PRESENCE')));
      expect(html, isNot(contains('HIDE_PRESENCE_VALUE')));
      expect(html, isNot(contains('data-state')));
      expect(html, isNot(contains('data-flag')));
      expect(html, isNot(contains('<style')));
    });

    test(r'属性选择器 ~= |= ^= $= *= 及大小写标志按浏览器语义匹配', () {
      final html = sanitizeHtml(
        '<style>'
        '[data-list~="drop"] .a { display: none; }'
        '[data-lang|="zh"] .b { visibility: hidden; }'
        '[data-key^="secret-"] .c { display: none; }'
        r'[data-key$="-tail"] .d { display: none; }'
        '[data-key*="middle"] .e { display: none; }'
        '[data-upper="HIDDEN" i] .f { display: none; }'
        '[data-upper="hidden"] .g { display: none; }'
        '</style>'
        '<div data-list="one drop two"><span class="a">HIDE_TILDE</span></div>'
        '<div data-list="one dropped two"><span class="a">SHOW_TILDE</span></div>'
        '<div data-lang="zh-CN"><span class="b">HIDE_LANG</span></div>'
        '<div data-lang="english"><span class="b">SHOW_LANG</span></div>'
        '<div data-key="secret-1"><span class="c">HIDE_PREFIX</span></div>'
        '<div data-key="x-secret-1"><span class="c">SHOW_PREFIX</span></div>'
        '<div data-key="x-tail"><span class="d">HIDE_SUFFIX</span></div>'
        '<div data-key="x-tail-extra"><span class="d">SHOW_SUFFIX</span></div>'
        '<div data-key="a-middle-b"><span class="e">HIDE_SUBSTR</span></div>'
        '<div data-key="a-middl"><span class="e">SHOW_SUBSTR</span></div>'
        '<div data-upper="Hidden"><span class="f">HIDE_CASE_INSENSITIVE</span></div>'
        '<div data-upper="HIDDEN"><span class="g">SHOW_CASE_SENSITIVE</span></div>',
      );
      for (final marker in [
        'SHOW_TILDE',
        'SHOW_LANG',
        'SHOW_PREFIX',
        'SHOW_SUFFIX',
        'SHOW_SUBSTR',
        'SHOW_CASE_SENSITIVE',
      ]) {
        expect(html, contains(marker));
      }
      for (final marker in [
        'HIDE_TILDE',
        'HIDE_LANG',
        'HIDE_PREFIX',
        'HIDE_SUFFIX',
        'HIDE_SUBSTR',
        'HIDE_CASE_INSENSITIVE',
      ]) {
        expect(html, isNot(contains(marker)));
      }
    });

    test('属性选择器参与 specificity、!important 与 visibility visible 恢复', () {
      final html = sanitizeHtml(
        '<style>'
        '.keep { display: block; }'
        '[data-state="hidden"] { display: none; }'
        '[data-mode="open"] .secret { visibility: hidden; }'
        '[data-mode="open"] .secret .show { visibility: visible; }'
        '[data-lock="yes"] { display: none !important; }'
        '</style>'
        '<div data-state="hidden" class="keep">HIDE_ATTR_SPECIFICITY</div>'
        '<div data-mode="open"><div class="secret">HIDE_VISIBLE_PARENT'
        '<span class="show">SHOW_VISIBLE_DESC</span></div></div>'
        '<div data-lock="yes" style="display:block">HIDE_IMPORTANT_ATTR</div>',
      );
      expect(html, contains('SHOW_VISIBLE_DESC'));
      expect(html, isNot(contains('HIDE_ATTR_SPECIFICITY')));
      expect(html, isNot(contains('HIDE_VISIBLE_PARENT')));
      expect(html, isNot(contains('HIDE_IMPORTANT_ATTR')));
    });

    test('属性选择器遵守实体解码、大小写属性名、引号内空格与首次属性语义', () {
      final html = sanitizeHtml(
        '<style>'
        '[DATA-STATE="closed"] .a { display: none; }'
        '[data-label="two words"] .b { visibility: hidden; }'
        '[data-key="a>b"] .c { display: none; }'
        '[data-entity="a&b"] .d { display: none; }'
        '[data-first="1"] .e { display: none; }'
        '[data-first="2"] .f { display: block; }'
        '</style>'
        '<div data-state="closed"><span class="a">HIDE_UPPER_NAME</span></div>'
        '<div data-label="two words"><span class="b">HIDE_SPACE_VALUE</span></div>'
        '<div data-key="a&gt;b"><span class="c">HIDE_GT_QUOTED</span></div>'
        '<div data-entity="a&amp;b"><span class="d">HIDE_ENTITY</span></div>'
        '<div data-first="1" data-first="2">'
        '<span class="e">HIDE_FIRST_ATTR</span>'
        '<span class="f">SHOW_FIRST_WINS</span></div>',
      );
      expect(html, contains('SHOW_FIRST_WINS'));
      for (final marker in [
        'HIDE_UPPER_NAME',
        'HIDE_SPACE_VALUE',
        'HIDE_GT_QUOTED',
        'HIDE_ENTITY',
        'HIDE_FIRST_ATTR',
      ]) {
        expect(html, isNot(contains(marker)));
      }
      expect(html, isNot(contains('data-first')));
    });

    test('选择器列表中的引号逗号不拆分属性值，隐藏与保留正文均正确', () {
      final html = sanitizeHtml(
        '<style>'
        '[data-state="hidden,a"] { display: none; }'
        '[data-tag="x,y"], .listed-hidden { visibility: hidden; }'
        '</style>'
        '<div data-state="hidden,a">HIDE_COMMA_ATTR</div>'
        '<p data-state="visible">SHOW_AFTER_COMMA</p>'
        '<div data-tag="x,y">HIDE_COMMA_LIST</div>'
        '<div class="listed-hidden">HIDE_LIST_SECOND</div>'
        '<div data-tag="x">SHOW_TAG_PART</div>',
      );
      expect(html, contains('SHOW_AFTER_COMMA'));
      expect(html, contains('SHOW_TAG_PART'));
      expect(html, isNot(contains('HIDE_COMMA_ATTR')));
      expect(html, isNot(contains('HIDE_COMMA_LIST')));
      expect(html, isNot(contains('HIDE_LIST_SECOND')));
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('data-state')));
      expect(html, isNot(contains('data-tag')));
    });

    test('visibility hidden 祖先内不能借可见后代恢复嵌套硬隐藏子树', () {
      final html = sanitizeHtml(
        'A<div style="visibility:hidden">HIDE_PARENT'
        '<div style="display:none"><span style="visibility:visible">'
        'HIDE_DISPLAY</span></div>'
        '<div hidden><span style="visibility:visible">HIDE_HIDDEN_ATTR</span>'
        '</div>'
        '<div style="opacity:0"><span style="visibility:visible">'
        'HIDE_OPACITY</span></div>'
        '<div style="content-visibility:hidden">'
        '<span style="visibility:visible">HIDE_CONTENT_VIS</span></div>'
        '<dialog><span style="visibility:visible">HIDE_DIALOG</span></dialog>'
        '<template><span style="visibility:visible">HIDE_TEMPLATE</span>'
        '</template>'
        '<script><span style="visibility:visible">HIDE_SCRIPT</span></script>'
        '<span style="visibility:visible">SHOW_CHILD</span>'
        'HIDE_TAIL</div>B',
      );
      expect(html, contains('A'));
      expect(html, contains('B'));
      expect(html, contains('SHOW_CHILD'));
      for (final marker in [
        'HIDE_PARENT',
        'HIDE_DISPLAY',
        'HIDE_HIDDEN_ATTR',
        'HIDE_OPACITY',
        'HIDE_CONTENT_VIS',
        'HIDE_DIALOG',
        'HIDE_TEMPLATE',
        'HIDE_SCRIPT',
        'HIDE_TAIL',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
    });

    test('同消息样式表屏幕媒体查询隐藏正文不泄漏，打印媒体不误隐藏', () {
      final html = sanitizeHtml(
        '<style>'
        '@media screen { .screen-hidden { display: none; } }'
        '@media all { .all-hidden { visibility: hidden; } }'
        '@media print { .print-visible { display: none; } }'
        '@media not print { .not-print { opacity: 0; } }'
        '@media print, screen { .list-screen { display: none; } }'
        '@MEDIA ONLY SCREEN { .upper-screen { visibility: hidden; } }'
        '</style>'
        '<div class="screen-hidden">HIDE_SCREEN</div>'
        '<div class="all-hidden">HIDE_ALL</div>'
        '<div class="print-visible">SHOW_PRINT</div>'
        '<div class="not-print">HIDE_NOT_PRINT</div>'
        '<div class="list-screen">HIDE_LIST_SCREEN</div>'
        '<div class="upper-screen">HIDE_UPPER_SCREEN</div>',
      );
      expect(html, contains('SHOW_PRINT'));
      for (final marker in [
        'HIDE_SCREEN',
        'HIDE_ALL',
        'HIDE_NOT_PRINT',
        'HIDE_LIST_SCREEN',
        'HIDE_UPPER_SCREEN',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
    });

    test('嵌套媒体查询按有效屏幕分支递归，被打印块丢弃的内层不生效', () {
      final html = sanitizeHtml(
        '<style>'
        '@media screen {'
        '  @media print { .nested-print { display: none; } }'
        '  @media all { .nested-all { opacity: 0; } }'
        '}'
        '@media print {'
        '  @media screen { .print-screen { display: none; } }'
        '}'
        '@media print { .print-only { display: none; } }'
        '.after { display: none; }'
        '</style>'
        '<div class="nested-print">SHOW_NESTED_PRINT</div>'
        '<div class="nested-all">HIDE_NESTED_ALL</div>'
        '<div class="print-screen">SHOW_PRINT_SCREEN</div>'
        '<div class="print-only">SHOW_PRINT_ONLY</div>'
        '<div class="after">HIDE_AFTER</div>',
      );
      for (final marker in [
        'SHOW_NESTED_PRINT',
        'SHOW_PRINT_SCREEN',
        'SHOW_PRINT_ONLY',
      ]) {
        expect(html, contains(marker));
      }
      expect(html, isNot(contains('HIDE_NESTED_ALL')));
      expect(html, isNot(contains('HIDE_AFTER')));
    });

    test('同消息 :is() / :where() / :not() 选择器隐藏正文不泄漏', () {
      final html = sanitizeHtml(
        '<style>'
        '.note:not(.open) { display: none; }'
        ':where(.legacy-hidden) { display: none; }'
        ':is(.card .secret, .alt-secret) { display: none; }'
        '.card:not(.closed) .body { visibility: hidden; }'
        ':is(.panel:not(.active)) { display: none; }'
        '</style>'
        '<div class="note">HIDE_NOTE_CLOSED</div>'
        '<div class="note open">SHOW_NOTE_OPEN</div>'
        '<div class="legacy-hidden">HIDE_WHERE</div>'
        '<div class="card"><div class="secret">HIDE_IS_DESC</div>'
        '<div class="ok">SHOW_CARD_OK</div></div>'
        '<div class="alt-secret">HIDE_IS_LIST</div>'
        '<div class="secret">SHOW_SECRET_OUTSIDE_CARD</div>'
        '<div class="card closed"><div class="body">SHOW_CLOSED_NOT</div>'
        '</div>'
        '<div class="card"><div class="body">HIDE_CARD_OPEN_BODY</div></div>'
        '<div class="panel">HIDE_PANEL_INACTIVE</div>'
        '<div class="panel active">SHOW_PANEL_ACTIVE</div>',
      );
      for (final marker in [
        'SHOW_NOTE_OPEN',
        'SHOW_CARD_OK',
        'SHOW_SECRET_OUTSIDE_CARD',
        'SHOW_CLOSED_NOT',
        'SHOW_PANEL_ACTIVE',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_NOTE_CLOSED',
        'HIDE_WHERE',
        'HIDE_IS_DESC',
        'HIDE_IS_LIST',
        'HIDE_CARD_OPEN_BODY',
        'HIDE_PANEL_INACTIVE',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('同消息 :is()/:where() 对未知伪类宽容丢弃，:not() 不宽容且错误结构保守跳过', () {
      final html = sanitizeHtml(
        '<style>'
        '.forgive-is:is(.hot, :bogus) { display: none; }'
        '.forgive-where:where(:unknown-pseudo, .hot) { display: none; }'
        '.all-bogus:is(:bogus) { display: none; }'
        '.not-strict:not(.hot, :bogus) { display: none; }'
        '.syntax-guard:is(.hot, .wrong[) { display: none; }'
        '</style>'
        '<div class="forgive-is hot">HIDE_IS_FORGIVE</div>'
        '<div class="forgive-is">SHOW_IS_NOT_HOT</div>'
        '<div class="forgive-where hot">HIDE_WHERE_FORGIVE</div>'
        '<div class="all-bogus">SHOW_IS_ALL_BOGUS</div>'
        '<div class="not-strict">SHOW_NOT_STRICT</div>'
        '<div class="syntax-guard hot">SHOW_SYNTAX_GUARD</div>',
      );
      for (final marker in [
        'SHOW_IS_NOT_HOT',
        'SHOW_IS_ALL_BOGUS',
        'SHOW_NOT_STRICT',
        'SHOW_SYNTAX_GUARD',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in ['HIDE_IS_FORGIVE', 'HIDE_WHERE_FORGIVE']) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('逻辑伪类 specificity 按 :where=0 与 :is/:not 最大参数计算', () {
      final html = sanitizeHtml(
        '<style>'
        '.spec.hidden { display: block; }'
        '.spec:where(.hidden) { display: none; }'
        '.is-target:is(.match, #unmatched-id) { display: none; }'
        '.is-target.match { display: block; }'
        '.not-target:not(.never, #never) { display: none; }'
        '.not-target { display: block; }'
        '</style>'
        '<div class="spec hidden">SHOW_WHERE_ZERO</div>'
        '<div class="is-target match">HIDE_IS_SPEC</div>'
        '<div class="not-target">HIDE_NOT_SPEC</div>',
      );
      expect(html, contains('SHOW_WHERE_ZERO'));
      expect(html, isNot(contains('HIDE_IS_SPEC')));
      expect(html, isNot(contains('HIDE_NOT_SPEC')));
    });

    test('同消息相邻与通用兄弟组合符隐藏正文不泄漏，跨节点只比较元素兄弟', () {
      final html = sanitizeHtml(
        '<style>'
        '.lead + .adjacent { display: none; }'
        '.lead + .miss { display: none; }'
        '.lead ~ .following { visibility: hidden; }'
        '.sep ~ .later { display: none; }'
        '.wrap > .first + .second .nested { display: none; }'
        '.branch-a + .branch-b { opacity: 0; }'
        'br + .after-br { display: none; }'
        ':is(.lead + .pseudo-adjacent) { display: none; }'
        '.quoted[data-x="a+b~c"] + .after-attr { display: none; }'
        '.vis ~ .vis-target { visibility: hidden; }'
        '.restore + .restore-sibling { display: none; }'
        '</style>'
        '<div class="lead">LEAD</div>'
        '<div class="adjacent">HIDE_ADJACENT</div>'
        '<div class="miss">SHOW_NOT_ADJACENT</div>'
        '<div class="following">HIDE_FOLLOWING</div>'
        '<div class="sep"><span>SEP</span></div>'
        '<div class="later">HIDE_LATER</div>'
        '<div class="wrap"><div class="first">FIRST</div>'
        '<div class="second"><span class="nested">HIDE_NESTED</span></div>'
        '</div>'
        '<div class="branch-a">BRANCH_A</div>'
        '<div class="branch-b">HIDE_BRANCH_B</div>'
        'text between elements'
        '<br><div class="after-br">HIDE_AFTER_BR</div>'
        '<div class="lead">LEAD2</div>'
        '<div class="pseudo-adjacent">HIDE_PSEUDO_ADJ</div>'
        '<div class="quoted" data-x="a+b~c">Q</div>'
        '<div class="after-attr">HIDE_AFTER_ATTR</div>'
        '<div class="vis">VIS</div>'
        '<div class="vis-target">VIS_PARENT'
        '<span class="restore" style="visibility:visible">SHOW_RESTORE</span> '
        '<span class="restore-sibling">HIDE_RESTORE_SIBLING</span>'
        '</div>',
      );
      for (final marker in [
        'LEAD',
        'SHOW_NOT_ADJACENT',
        'BRANCH_A',
        'Q',
        'SHOW_RESTORE',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_ADJACENT',
        'HIDE_FOLLOWING',
        'HIDE_LATER',
        'HIDE_NESTED',
        'HIDE_BRANCH_B',
        'HIDE_AFTER_BR',
        'HIDE_PSEUDO_ADJ',
        'HIDE_AFTER_ATTR',
        'VIS_PARENT',
        'HIDE_RESTORE_SIBLING',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
    });

    test('不支持的动态伪类与残缺逻辑伪类保守跳过，不误隐藏正文', () {
      final html = sanitizeHtml(
        '<style>'
        '.hover-button:hover { display: none; }'
        '.tab:checked + .panel { display: none; }'
        ':is(.broken { display: none; }'
        '.after { display: none; }'
        '</style>'
        '<div class="hover-button">SHOW_HOVER</div>'
        '<div class="panel">SHOW_SIBLING</div>'
        '<div class="after">HIDE_AFTER</div>',
      );
      expect(html, contains('SHOW_HOVER'));
      expect(html, contains('SHOW_SIBLING'));
      expect(html, isNot(contains('HIDE_AFTER')));
    });

    test('同消息结构伪类选择器隐藏正文不泄漏，nth 计数忽略文本节点', () {
      final html = sanitizeHtml(
        '<style>'
        '.fl > li:first-child { display: none; }'
        '.ol > li:nth-child(odd) { display: none; }'
        '.mx > p:first-of-type { display: none; }'
        '.mx > p:nth-of-type(2) { display: none; }'
        '.mx > span:nth-of-type(2) { visibility: hidden; }'
        '.neg > i:nth-child(-n + 2) { display: none; }'
        '.three > i:nth-child(3n - 1) { display: none; }'
        '.ev > i:nth-child(EVEN) { display: none; }'
        '.nz > i:nth-child(0) { display: none; }'
        '.one > i:nth-child(1n+0) { display: none; }'
        '.nf > li:not(:first-child) { display: none; }'
        '.spec > li:first-child { display: none; }'
        '.spec > li.keep { display: block; }'
        '</style>'
        '<ul class="fl"><li>HIDE_FL1</li><li>SHOW_FL2</li>'
        '<li>SHOW_FL3</li></ul>'
        '<ul class="ol"><li>HIDE_OL1</li>text<!-- note -->'
        '<li>SHOW_OL2</li><li>HIDE_OL3</li><li>SHOW_OL4</li>'
        '<li>HIDE_OL5</li></ul>'
        '<div class="mx"><span>SHOW_MX_S1</span><p>HIDE_MX_P1</p>'
        '<span>HIDE_MX_S2</span><p>HIDE_MX_P2</p>'
        '<p>SHOW_MX_P3</p></div>'
        '<div class="neg"><i>HIDE_NEG1</i><i>HIDE_NEG2</i>'
        '<i>SHOW_NEG3</i><i>SHOW_NEG4</i></div>'
        '<div class="three"><i>SHOW_TH1</i><i>HIDE_TH2</i>'
        '<i>SHOW_TH3</i><i>SHOW_TH4</i><i>HIDE_TH5</i>'
        '<i>SHOW_TH6</i></div>'
        '<div class="ev"><i>SHOW_EV1</i><i>HIDE_EV2</i>'
        '<i>SHOW_EV3</i><i>HIDE_EV4</i></div>'
        '<div class="nz"><i>SHOW_NZ1</i><i>SHOW_NZ2</i></div>'
        '<div class="one"><i>HIDE_ONE1</i><i>HIDE_ONE2</i></div>'
        '<ul class="nf"><li>SHOW_NF1</li><li>HIDE_NF2</li>'
        '<li>HIDE_NF3</li></ul>'
        '<ul class="spec"><li class="keep">SHOW_SPEC_KEEP</li>'
        '<li>SHOW_SPEC2</li></ul>',
      );
      for (final marker in [
        'SHOW_FL2',
        'SHOW_FL3',
        'SHOW_OL2',
        'SHOW_OL4',
        'SHOW_MX_S1',
        'SHOW_MX_P3',
        'SHOW_NEG3',
        'SHOW_NEG4',
        'SHOW_TH1',
        'SHOW_TH3',
        'SHOW_TH4',
        'SHOW_TH6',
        'SHOW_EV1',
        'SHOW_EV3',
        'SHOW_NZ1',
        'SHOW_NZ2',
        'SHOW_NF1',
        'SHOW_SPEC_KEEP',
        'SHOW_SPEC2',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_FL1',
        'HIDE_OL1',
        'HIDE_OL3',
        'HIDE_OL5',
        'HIDE_MX_P1',
        'HIDE_MX_S2',
        'HIDE_MX_P2',
        'HIDE_NEG1',
        'HIDE_NEG2',
        'HIDE_TH2',
        'HIDE_TH5',
        'HIDE_EV2',
        'HIDE_EV4',
        'HIDE_ONE1',
        'HIDE_ONE2',
        'HIDE_NF2',
        'HIDE_NF3',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('逆向结构伪类、动态伪类与畸形 nth 参数保守跳过，不误隐藏', () {
      final html = sanitizeHtml(
        '<style>'
        'li:last-child { display: none; }'
        'li:only-child { display: none; }'
        'i:nth-last-child(1) { display: none; }'
        'i:nth-last-of-type(1) { display: none; }'
        'p:nth-child(2n++1) { display: none; }'
        'b:empty { display: none; }'
        'b:hover:first-child { display: none; }'
        '</style>'
        '<ul><li>SHOW_LAST1</li><li>SHOW_LAST2</li></ul>'
        '<div><i>SHOW_NLAST1</i><i>SHOW_NLAST2</i></div>'
        '<div><p>SHOW_BAD1</p><p>SHOW_BAD2</p></div>'
        '<div><b>SHOW_EMPTY</b><b>SHOW_HOVER</b></div>',
      );
      for (final marker in [
        'SHOW_LAST1',
        'SHOW_LAST2',
        'SHOW_NLAST1',
        'SHOW_NLAST2',
        'SHOW_BAD1',
        'SHOW_BAD2',
        'SHOW_EMPTY',
        'SHOW_HOVER',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('同消息 nth-child(An+B of S) 过滤选择器隐藏正文不泄漏', () {
      final html = sanitizeHtml(
        '<style>'
        '.rows > li:nth-child(2n of .hot) { display: none; }'
        '.mix > p:nth-child(odd of p.a, p.b) { display: none; }'
        '.attr > i:nth-child(1 of [data-label="of"]) { display: none; }'
        '.case > b:nth-child(2 OF .x) { display: none; }'
        '.target > li.b.c { display: block; }'
        '.target > li:nth-child(1 of .keep) { display: none; }'
        '.bad-empty > div:nth-child(2n+1 of ) { display: none; }'
        '.bad-hover > p:nth-child(2n+1 of .x:hover) { display: none; }'
        '.bad-type > p:nth-of-type(1 of .x) { display: none; }'
        '.bad-malformed > p:nth-child(2 of [data-x="oops) { display: none; }'
        '</style>'
        '<ul class="rows"><li class="hot">SHOW_HOT1</li>'
        '<li>SHOW_COLD</li><li class="hot">HIDE_HOT2</li>'
        '<li class="hot">SHOW_HOT3</li><li class="hot">HIDE_HOT4</li></ul>'
        '<div class="mix"><p class="a">HIDE_MIX_A1</p>'
        '<span class="a">SHOW_MIX_SPAN</span><p class="b">SHOW_MIX_B2</p>'
        '<p class="a">HIDE_MIX_A3</p><p class="b">SHOW_MIX_B4</p></div>'
        '<div class="attr"><i data-label="of">HIDE_ATTR_OF1</i>'
        '<i data-label="of">SHOW_ATTR_OF2</i></div>'
        '<div class="case"><b class="x">SHOW_CASE1</b>'
        '<b class="x">SHOW_CASE2_UPPER</b>'
        '<b class="x">SHOW_CASE3</b></div>'
        '<ul class="target"><li class="keep b c">HIDE_SPEC1</li>'
        '<li>SHOW_SPEC2</li></ul>'
        '<div class="bad-empty"><div>SHOW_BAD_EMPTY1</div>'
        '<div>SHOW_BAD_EMPTY2</div></div>'
        '<div class="bad-hover"><p class="x">SHOW_BAD_HOVER</p></div>'
        '<div class="bad-type"><p class="x">SHOW_BAD_TYPE</p></div>'
        '<div class="bad-malformed"><p>SHOW_BAD_MALFORMED1</p>'
        '<p>SHOW_BAD_MALFORMED2</p></div>',
      );
      for (final marker in [
        'SHOW_HOT1',
        'SHOW_COLD',
        'SHOW_HOT3',
        'SHOW_MIX_SPAN',
        'SHOW_MIX_B2',
        'SHOW_MIX_B4',
        'SHOW_ATTR_OF2',
        'SHOW_CASE1',
        'SHOW_CASE2_UPPER',
        'SHOW_CASE3',
        'SHOW_SPEC2',
        'SHOW_BAD_EMPTY1',
        'SHOW_BAD_EMPTY2',
        'SHOW_BAD_HOVER',
        'SHOW_BAD_TYPE',
        'SHOW_BAD_MALFORMED1',
        'SHOW_BAD_MALFORMED2',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_HOT2',
        'HIDE_HOT4',
        'HIDE_MIX_A1',
        'HIDE_MIX_A3',
        'HIDE_ATTR_OF1',
        'HIDE_SPEC1',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('同消息 CSS 标识符、属性与字符串转义选择器隐藏正文不泄漏', () {
      final html = sanitizeHtml(
        '<style>'
        r'.hidden\:block { display: none; }'
        r'.hex\31 23 { display: none; }'
        r'.hover\:bg-\[red\] { display: none; }'
        r'[data-key=foo\:bar] { display: none; }'
        r'[data-key="x\:y"] { display: none; }'
        r'[data\-role="escaped"] { display: none; }'
        '.broken\\'
        '</style>'
        '<div class="hidden:block">HIDE_ESC_COLON</div>'
        '<div class="hidden">SHOW_ESC_PLAIN</div>'
        '<div class="hex123">HIDE_ESC_HEX</div>'
        '<div class="hover:bg-[red]">HIDE_ESC_ARBITRARY</div>'
        '<div data-key="foo:bar">HIDE_ESC_ATTR_PLAIN</div>'
        '<div data-key="x:y">HIDE_ESC_ATTR_QUOTED</div>'
        '<div data-role="escaped">HIDE_ESC_ATTR_NAME</div>'
        '<div class="broken">SHOW_ESC_MALFORMED</div>',
      );
      for (final marker in ['SHOW_ESC_PLAIN', 'SHOW_ESC_MALFORMED']) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_ESC_COLON',
        'HIDE_ESC_HEX',
        'HIDE_ESC_ARBITRARY',
        'HIDE_ESC_ATTR_PLAIN',
        'HIDE_ESC_ATTR_QUOTED',
        'HIDE_ESC_ATTR_NAME',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });

    test('同消息 :open 状态伪类仅匹配展开 details，隐藏正文不泄漏', () {
      final html = sanitizeHtml(
        '<style>'
        'details:open > .spoiler { display: none; }'
        'details:not(:open) > .visible { display: none; }'
        '.fake:open > .panel { display: none; }'
        'details:open > .spec { display: none; }'
        'details.keep:open > .spec { display: block; }'
        'details:open() > .bad { display: none; }'
        '</style>'
        '<details open><summary>OPEN_SUMMARY</summary>'
        '<div class="spoiler">HIDE_OPEN_SPOILER</div>'
        '<div class="visible">SHOW_OPEN_VISIBLE</div>'
        '<div class="spec">HIDE_SPEC_OPEN</div>'
        '<div class="bad">SHOW_BAD_OPEN</div>'
        '</details>'
        '<details open class="keep"><summary>KEEP_SUMMARY</summary>'
        '<div class="spec">SHOW_KEEP_SPEC</div></details>'
        '<details><summary>CLOSED_SUMMARY</summary>'
        '<div class="spoiler">SHOW_CLOSED_BODY_NOT_RENDERED</div>'
        '</details>'
        '<div class="fake" open><div class="panel">SHOW_FAKE_DIV_OPEN</div></div>',
      );
      for (final marker in [
        'OPEN_SUMMARY',
        'SHOW_OPEN_VISIBLE',
        'SHOW_BAD_OPEN',
        'KEEP_SUMMARY',
        'SHOW_KEEP_SPEC',
        'CLOSED_SUMMARY',
        'SHOW_FAKE_DIV_OPEN',
      ]) {
        expect(html, contains(marker), reason: marker);
      }
      for (final marker in [
        'HIDE_OPEN_SPOILER',
        'HIDE_SPEC_OPEN',
        'SHOW_CLOSED_BODY_NOT_RENDERED',
      ]) {
        expect(html, isNot(contains(marker)), reason: marker);
      }
      expect(html, isNot(contains('<style')));
    });
  });
}
