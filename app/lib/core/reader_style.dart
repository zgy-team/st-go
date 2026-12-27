/// 阅读器正文样式：字号 / 行高 / 段间距倍数，范围夹紧，存本地 kv。
class ReaderStyle {
  const ReaderStyle({
    this.fontSize = defaultFontSize,
    this.lineHeight = defaultLineHeight,
    this.paragraphSpacing = defaultParagraphSpacing,
  });

  static const double defaultFontSize = 15;
  static const double defaultLineHeight = 1.45;
  static const double defaultParagraphSpacing = 1.2;
  static const double minFontSize = 12;
  static const double maxFontSize = 24;
  static const double minLineHeight = 1.1;
  static const double maxLineHeight = 2.0;
  static const double minParagraphSpacing = 0.5;
  static const double maxParagraphSpacing = 2.0;

  final double fontSize;
  final double lineHeight;

  /// 段落间距相对正文字号的倍数；1.2 倍对应默认段间留白。
  final double paragraphSpacing;

  static double clampFontSize(double v) =>
      v.isNaN ? defaultFontSize : v.clamp(minFontSize, maxFontSize).toDouble();

  static double clampLineHeight(double v) => v.isNaN
      ? defaultLineHeight
      : v.clamp(minLineHeight, maxLineHeight).toDouble();

  static double clampParagraphSpacing(double v) => v.isNaN
      ? defaultParagraphSpacing
      : v.clamp(minParagraphSpacing, maxParagraphSpacing).toDouble();

  ReaderStyle copyWith({
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
  }) => ReaderStyle(
    fontSize: clampFontSize(fontSize ?? this.fontSize),
    lineHeight: clampLineHeight(lineHeight ?? this.lineHeight),
    paragraphSpacing: clampParagraphSpacing(
      paragraphSpacing ?? this.paragraphSpacing,
    ),
  );

  Map<String, Object?> toJson() => {
    'font': fontSize,
    'line': lineHeight,
    'para': paragraphSpacing,
  };

  /// 从 kv 读回；格式不对退回默认值。
  factory ReaderStyle.fromKv(Object? value) {
    if (value is! Map) return const ReaderStyle();
    final font = value['font'];
    final line = value['line'];
    final para = value['para'];
    return ReaderStyle(
      fontSize: font is num ? clampFontSize(font.toDouble()) : defaultFontSize,
      lineHeight: line is num
          ? clampLineHeight(line.toDouble())
          : defaultLineHeight,
      paragraphSpacing: para is num
          ? clampParagraphSpacing(para.toDouble())
          : defaultParagraphSpacing,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderStyle &&
      other.fontSize == fontSize &&
      other.lineHeight == lineHeight &&
      other.paragraphSpacing == paragraphSpacing;

  @override
  int get hashCode => Object.hash(fontSize, lineHeight, paragraphSpacing);
}
