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
  });
}
