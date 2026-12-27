import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/reader_style.dart';

void main() {
  test('默认值与夹紧边界', () {
    const s = ReaderStyle();
    expect(s.fontSize, 15);
    expect(s.lineHeight, 1.45);
    expect(s.paragraphSpacing, 1.2);
    expect(ReaderStyle.clampFontSize(5), 12);
    expect(ReaderStyle.clampFontSize(99), 24);
    expect(ReaderStyle.clampFontSize(double.nan), 15);
    expect(ReaderStyle.clampLineHeight(0.5), 1.1);
    expect(ReaderStyle.clampLineHeight(3), 2.0);
    expect(ReaderStyle.clampLineHeight(double.nan), 1.45);
    expect(ReaderStyle.clampParagraphSpacing(0.1), 0.5);
    expect(ReaderStyle.clampParagraphSpacing(9), 2.0);
    expect(ReaderStyle.clampParagraphSpacing(double.nan), 1.2);
  });

  test('copyWith 只改一项并夹紧', () {
    final s = const ReaderStyle().copyWith(fontSize: 100);
    expect(s.fontSize, 24);
    expect(s.lineHeight, 1.45);
    expect(s.paragraphSpacing, 1.2);
    final l = s.copyWith(lineHeight: 0.1);
    expect(l.lineHeight, 1.1);
    expect(l.fontSize, 24);
    final p = l.copyWith(paragraphSpacing: 1.75);
    expect(p.paragraphSpacing, 1.75);
    expect(p.lineHeight, 1.1);
  });

  test('kv 往返与坏数据回默认', () {
    const s = ReaderStyle(fontSize: 18, lineHeight: 1.7, paragraphSpacing: 1.5);
    expect(ReaderStyle.fromKv(s.toJson()), s);
    expect(s.toJson(), {'font': 18.0, 'line': 1.7, 'para': 1.5});
    expect(
      ReaderStyle.fromKv({'font': 18, 'line': 1.7}),
      const ReaderStyle(fontSize: 18, lineHeight: 1.7),
      reason: '旧版只有字号和行高的偏好必须沿用默认段间距',
    );
    expect(ReaderStyle.fromKv(null), const ReaderStyle());
    expect(ReaderStyle.fromKv('oops'), const ReaderStyle());
    expect(
      ReaderStyle.fromKv({'font': 100, 'line': -1, 'para': 99}),
      const ReaderStyle(fontSize: 24, lineHeight: 1.1, paragraphSpacing: 2.0),
    );
  });
}
