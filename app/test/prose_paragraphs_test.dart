import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/prose_paragraphs.dart';

void main() {
  test('单换行中文正文提升为段落，已有空行不重复', () {
    expect(
      formatProseParagraphs('雨停了。\n她推开门。\n\n风很凉。\n远处有灯。'),
      '雨停了。\n\n她推开门。\n\n风很凉。\n\n远处有灯。',
    );
  });

  test('围栏代码内保留原始换行，不插入空行', () {
    const source =
        '前文一\n前文二\n```dart\nfinal a = 1;\nfinal b = 2;\n```\n后文一\n后文二';
    expect(
      formatProseParagraphs(source),
      '前文一\n\n前文二\n```dart\nfinal a = 1;\nfinal b = 2;\n```\n后文一\n\n后文二',
    );
  });

  test('标题、列表与引用容器保持原结构，只整理外层正文', () {
    const source =
        '# 标题\n第一段\n第二段\n- 列表一\n- 列表二\n继续说明\n\n'
        '> 引用一\n> 引用二\n\n末尾一\n末尾二';
    expect(
      formatProseParagraphs(source),
      '# 标题\n第一段\n\n第二段\n- 列表一\n- 列表二\n继续说明\n\n'
      '> 引用一\n> 引用二\n\n末尾一\n\n末尾二',
    );
  });

  test('忽略行内代码中的强调符，只整理未闭合强调与硬换行之外的行', () {
    const source =
        '这是 **加粗\n继续** 文本\n下一段\n这是一句  \n同一段硬换行\n另一段\n'
        '[链接\n](https://example.invalid/a_(b))\n后的段落';
    expect(
      formatProseParagraphs(source),
      '这是 **加粗\n继续** 文本\n下一段\n这是一句  \n同一段硬换行\n\n另一段\n'
      '[链接\n](https://example.invalid/a_(b))\n后的段落',
    );

    expect(
      formatProseParagraphs('开头\n`inline *`\n结尾'),
      '开头\n\n`inline *`\n\n结尾',
    );
  });

  test('表格、数学块、原始 HTML 与缩进代码保持原样', () {
    const source =
        '前文\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n'
        '\$\$\nx=1\ny=2\n\$\$\n\n后文一\n后文二\n\n'
        '<script>\nconst a = 1;\n</script>\n\n结尾一\n结尾二';
    expect(
      formatProseParagraphs(source),
      '前文\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n'
      '\$\$\nx=1\ny=2\n\$\$\n\n后文一\n\n后文二\n\n'
      '<script>\nconst a = 1;\n</script>\n\n结尾一\n\n结尾二',
    );

    const indented = '正文一\n正文二\n    code line 1\n    code line 2\n正文三';
    expect(
      formatProseParagraphs(indented),
      '正文一\n\n正文二\n    code line 1\n    code line 2\n正文三',
    );
  });

  test('统一换行表示，保留末尾换行，不改变非换行字符', () {
    expect(formatProseParagraphs('甲\r\n乙\r\n'), '甲\n\n乙\n');
    expect(formatProseParagraphs('只有一行'), '只有一行');
    expect(formatProseParagraphs(''), '');

    const source = '她说：“别怕。”\n他点头。😊\n第二段（完）';
    final formatted = formatProseParagraphs(source);
    expect(formatted, '她说：“别怕。”\n\n他点头。😊\n\n第二段（完）');
    expect(
      formatted.split('\n').where((line) => line.isNotEmpty).toList(),
      source.split('\n'),
    );
  });
}
