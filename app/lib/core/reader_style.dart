/// 阅读器正文样式：字号 / 行高，范围夹紧，存本地 kv。
class ReaderStyle {
  const ReaderStyle({
    this.fontSize = defaultFontSize,
    this.lineHeight = defaultLineHeight,
  });

  static const double defaultFontSize = 15;
  static const double defaultLineHeight = 1.45;
  static const double minFontSize = 12;
  static const double maxFontSize = 24;
  static const double minLineHeight = 1.1;
  static const double maxLineHeight = 2.0;

  final double fontSize;
  final double lineHeight;

  static double clampFontSize(double v) =>
      v.isNaN ? defaultFontSize : v.clamp(minFontSize, maxFontSize).toDouble();

  static double clampLineHeight(double v) => v.isNaN
      ? defaultLineHeight
      : v.clamp(minLineHeight, maxLineHeight).toDouble();

  ReaderStyle copyWith({double? fontSize, double? lineHeight}) => ReaderStyle(
    fontSize: clampFontSize(fontSize ?? this.fontSize),
    lineHeight: clampLineHeight(lineHeight ?? this.lineHeight),
  );

  Map<String, Object?> toJson() => {'font': fontSize, 'line': lineHeight};

  /// 从 kv 读回；格式不对退回默认值。
  factory ReaderStyle.fromKv(Object? value) {
    if (value is! Map) return const ReaderStyle();
    final font = value['font'];
    final line = value['line'];
    return ReaderStyle(
      fontSize: font is num ? clampFontSize(font.toDouble()) : defaultFontSize,
      lineHeight: line is num
          ? clampLineHeight(line.toDouble())
          : defaultLineHeight,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderStyle &&
      other.fontSize == fontSize &&
      other.lineHeight == lineHeight;

  @override
  int get hashCode => Object.hash(fontSize, lineHeight);
}
