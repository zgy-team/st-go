import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

void main() {
  group('Issue #9 R2 安全呈现样式保真', () {
    test('内联安全 CSS 状态卡保留背景、圆角、颜色与间距', () {
      final html = sanitizeHtml(
        '<div style="background-color: rgb(33, 52, 75); '
        'border-radius: 12px; color: #fff; padding: 8px 12px; '
        'font-weight: 700">状态</div>',
      );
      expect(
        html,
        '<div style="color: #fff; background-color: rgb(33, 52, 75); '
        'border-radius: 12px; font-weight: 700; padding: 8px 12px">'
        '状态</div>',
      );
    });

    test('同消息简单 class 样式规则转换到输出元素的受限样式', () {
      final html = sanitizeHtml(
        '<style>'
        '.card { background-color: rgb(33, 52, 75); border-radius: 12px; '
        'color: #eef; padding: 16px; }'
        '</style>'
        '<div class="card"><strong>状态</strong></div>',
      );
      expect(
        html,
        '<div class="card" style="color: #eef; '
        'background-color: rgb(33, 52, 75); border-radius: 12px; '
        'padding: 16px"><strong>状态</strong></div>',
      );
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('<STYLE')));
    });

    test('呈现样式遵循 important、选择器优先级与内联覆盖', () {
      final html = sanitizeHtml(
        '<style>'
        '.card { background-color: red !important; border-radius: 8px; }'
        '#x { background-color: blue; }'
        '</style>'
        '<div class="card" id="x" '
        'style="background-color: green; border-radius: 4px; padding: 2px">'
        'X</div>',
      );
      expect(
        html,
        '<div class="card" style="background-color: red; '
        'border-radius: 4px; padding: 2px">X</div>',
      );
    });

    test('拒绝 URL、脚本、动态函数、固定定位与超限尺寸', () {
      final html = sanitizeHtml(
        '<div style="color: var(--brand); '
        'background-image: url(http://evil/x.png); '
        'background: url(javascript:alert(1)); position: fixed; '
        'font-size: 9999px; margin: -100px; '
        'border: 2px solid #abc; padding: 8px">SAFE</div>',
      );
      expect(
        html,
        '<div style="border: 2px solid #abc; padding: 8px">SAFE</div>',
      );
      expect(html, isNot(contains('evil')));
      expect(html, isNot(contains('javascript')));
      expect(html, isNot(contains('position')));
    });

    test('样式表拒绝危险声明但保留安全渐变与颜色', () {
      final html = sanitizeHtml(
        '<style>'
        '.card { color: red; background-image: url(https://evil/x.png); '
        'font-size: 9999px; '
        'background: linear-gradient(135deg, #123 0%, #456 100%); }'
        '</style>'
        '<div class="card">G</div>',
      );
      expect(
        html,
        '<div class="card" style="color: red; '
        'background: linear-gradient(135deg, #123 0%, #456 100%)">G</div>',
      );
      expect(html, isNot(contains('evil')));
    });

    test('展示样式不削弱隐藏语义，隐藏元素样式不泄漏', () {
      final html = sanitizeHtml(
        '<style>'
        '.secret { display: none; color: #f00; background-color: #000; }'
        '.ok { background-color: #123; border-radius: 6px; }'
        '</style>'
        '<div class="secret">HIDE_SECRET</div>'
        '<div class="ok">VISIBLE_OK</div>',
      );
      expect(html, isNot(contains('HIDE_SECRET')));
      expect(
        html,
        '<div class="ok" style="background-color: #123; '
        'border-radius: 6px">VISIBLE_OK</div>',
      );
    });

    test('显示管线把受限样式带到最终安全文档', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText:
              '<content><div style="background-color: rgb(33, 52, 75); '
              'border-radius: 12px; color: #fff">卡片</div></content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.mode, DisplayRenderMode.html);
      expect(
        result.text,
        '<div style="color: #fff; background-color: rgb(33, 52, 75); '
        'border-radius: 12px">卡片</div>',
      );
    });
  });
}
