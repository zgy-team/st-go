/// SillyTavern 显示正则（markdownOnly 脚本）在手机端的纯 Dart 执行器。
///
/// 与官方 `getRegexedString` 对齐的关键点：
/// - 只执行未禁用、`markdownOnly` 为真、placement 命中、depth 范围内的脚本；
/// - 宏替换（`{{char}}` / `{{user}}` / `{{match}}` / trimStrings）；
/// - 按 ST `regexFromString` 解析正则，并复刻其非法 flags 回退与跳过语义；
/// - `$1` / `$<name>` / `{{match}}` 替换；`$$`、`$&` 等保持字面，
///   捕获缺失或为空时输出空串，与 ST 1.19 一致；
/// - `substituteRegex`：0 不替换，1 原始宏值，2 特殊字符转义后的宏值，
///   其他值按原样匹配。
library;

import 'dart:collection';

/// ST regex placement 常量。
const int regexPlacementUserInput = 1;
const int regexPlacementAiOutput = 2;
const int regexPlacementSlashCommand = 3;

class DisplayRegexScript {
  const DisplayRegexScript({
    required this.id,
    required this.name,
    required this.findRegex,
    required this.replaceString,
    this.trimStrings = const [],
    this.placement = const [regexPlacementAiOutput],
    this.markdownOnly = false,
    this.promptOnly = false,
    this.disabled = false,
    this.runOnEdit = false,
    this.minDepth,
    this.maxDepth,
    this.substituteRegex = 0,
  });

  factory DisplayRegexScript.fromJson(Map<String, Object?> json) {
    final placement = json['placement'];
    final trim = json['trimStrings'];
    return DisplayRegexScript(
      id: '${json['id'] ?? json['name'] ?? ''}',
      name: '${json['name'] ?? json['scriptName'] ?? ''}',
      findRegex: '${json['findRegex'] ?? ''}',
      replaceString: '${json['replaceString'] ?? ''}',
      trimStrings: trim is List
          ? [
              for (final item in trim)
                if (item is String) item,
            ]
          : const [],
      placement: placement is List
          ? [
              for (final item in placement)
                if (item is num) item.toInt(),
            ]
          : const [regexPlacementAiOutput],
      markdownOnly: json['markdownOnly'] == true,
      promptOnly: json['promptOnly'] == true,
      disabled: json['disabled'] == true,
      runOnEdit: json['runOnEdit'] == true,
      minDepth: (json['minDepth'] as num?)?.toInt(),
      maxDepth: (json['maxDepth'] as num?)?.toInt(),
      substituteRegex: (json['substituteRegex'] as num?)?.toInt() ?? 0,
    );
  }

  final String id;
  final String name;
  final String findRegex;
  final String replaceString;
  final List<String> trimStrings;
  final List<int> placement;
  final bool markdownOnly;
  final bool promptOnly;
  final bool disabled;
  final bool runOnEdit;
  final int? minDepth;
  final int? maxDepth;
  final int substituteRegex;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'findRegex': findRegex,
    'replaceString': replaceString,
    'trimStrings': trimStrings,
    'placement': placement,
    'markdownOnly': markdownOnly,
    'promptOnly': promptOnly,
    'disabled': disabled,
    'runOnEdit': runOnEdit,
    if (minDepth != null) 'minDepth': minDepth,
    if (maxDepth != null) 'maxDepth': maxDepth,
    'substituteRegex': substituteRegex,
  };

  /// 是否在阅读显示阶段（isMarkdown=true）对指定楼层执行。
  bool applies({required int placement, required int? depth}) {
    if (disabled || promptOnly || !markdownOnly) return false;
    if (!this.placement.contains(placement)) return false;
    if (depth != null) {
      final min = minDepth;
      final max = maxDepth;
      if (min != null && min >= -1 && depth < min) return false;
      if (max != null && max >= 0 && depth > max) return false;
    }
    return true;
  }
}

class DisplayRegexConfig {
  const DisplayRegexConfig({this.scripts = const [], this.disabled = false});

  /// 从 `/api/settings/get` 响应提取正则脚本；兼容多种落盘形状。
  factory DisplayRegexConfig.fromSettings(Map<String, Object?> settings) {
    final ext = settings['extension_settings'];
    var disabled = false;
    Object? raw;
    if (ext is Map) {
      final disabledExtensions = ext['disabledExtensions'];
      if (disabledExtensions is List) {
        final list = disabledExtensions.map((e) => '$e').toList();
        disabled = list.contains('regex') || list.contains('regex_scripts');
      }
      raw = ext['regex'] ?? ext['regex_scripts'] ?? ext['regexScripts'];
    }
    raw ??=
        settings['regex_scripts'] ??
        settings['regexScripts'] ??
        settings['regex'];
    if (raw is Map) {
      raw = raw['scripts'] ?? raw['regex'] ?? raw['list'];
    }
    final scripts = <DisplayRegexScript>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          scripts.add(
            DisplayRegexScript.fromJson(item.cast<String, Object?>()),
          );
        }
      }
    }
    return DisplayRegexConfig(scripts: scripts, disabled: disabled);
  }

  final List<DisplayRegexScript> scripts;
  final bool disabled;

  bool get isEmpty => disabled || scripts.isEmpty;

  /// 只含显示所需正则配置的脱敏形态，可安全写入本地派生缓存
  /// （不含 API Key 等原始设置内容）。
  Map<String, Object?> toJson() => {
    'scripts': [for (final s in scripts) s.toJson()],
    'disabled': disabled,
  };

  factory DisplayRegexConfig.fromCacheJson(Map<String, Object?> json) {
    final raw = json['scripts'];
    return DisplayRegexConfig(
      disabled: json['disabled'] == true,
      scripts: [
        if (raw is List)
          for (final item in raw)
            if (item is Map)
              DisplayRegexScript.fromJson(item.cast<String, Object?>()),
      ],
    );
  }

  /// 按 settings 原始顺序对文本应用所有应用中的脚本。
  String apply(
    String text, {
    required int placement,
    required int? depth,
    required String characterName,
    required String userName,
    bool isMarkdown = true,
  }) {
    if (disabled || text.isEmpty) return text;
    var out = text;
    for (final script in scripts) {
      if (!script.applies(placement: placement, depth: depth)) continue;
      out = applyDisplayRegexScript(
        out,
        script,
        characterName: characterName,
        userName: userName,
        isMarkdown: isMarkdown,
      );
    }
    return out;
  }
}

class _ParsedRegex {
  const _ParsedRegex(this.pattern, this.source, this.flags);
  final RegExp pattern;
  final String source;
  final String flags;
  bool get global => flags.contains('g');
}

/// 显示正则编译结果的有界 LRU 缓存。
///
/// [DisplayRegexScript] 只保存原始 `/pattern/flags` 字符串；旧实现每次
/// `applyDisplayRegexScript` 都会重新解析并编译 `RegExp`，滚动时每个楼层、
/// 每条脚本都重复付出编译成本。缓存键是宏替换后的最终 pattern 文本，
/// 因此静态脚本、动态 `{{char}}`/`{{user}}` 与非法 pattern 都不会串。
const int _displayRegexCacheCapacity = 128;
final LinkedHashMap<String, _ParsedRegex?> _displayRegexCache =
    LinkedHashMap<String, _ParsedRegex?>();

int _debugDisplayRegexParseCount = 0;

/// 测试与诊断用：累计实际解析/编译次数（命中缓存不增加）。
int get debugDisplayRegexParseCount => _debugDisplayRegexParseCount;

/// 测试与诊断用：当前缓存条目数（含缓存的非法 pattern）。
int get debugDisplayRegexCacheSize => _displayRegexCache.length;

/// 测试用：清空编译缓存与计数，不影响任何外部状态。
void debugResetDisplayRegexCache() {
  _displayRegexCache.clear();
  _debugDisplayRegexParseCount = 0;
}

_ParsedRegex? _cachedParsedRegex(String patternText) {
  if (_displayRegexCache.containsKey(patternText)) {
    final cached = _displayRegexCache.remove(patternText);
    _displayRegexCache[patternText] = cached;
    return cached;
  }
  final parsed = _parseRegexLiteral(patternText);
  _displayRegexCache[patternText] = parsed;
  while (_displayRegexCache.length > _displayRegexCacheCapacity) {
    _displayRegexCache.remove(_displayRegexCache.keys.first);
  }
  return parsed;
}

/// 解析 `/pattern/flags`；非法输入返回 null（与官方跳过坏脚本一致）。
///
/// 复刻 ST 1.19.0 `public/scripts/utils.js` 的 `regexFromString`：
/// `/(\/?)(.+)\1([a-z]*)/i`；flags 非空且不在白名单、或重复时，
/// 回退为把整串输入当作无 flags 的 RegExp；始终不能编译时返回 null。
final RegExp _stRegexFromStringPattern = RegExp(
  r'(/?)(.+)\1([a-z]*)',
  caseSensitive: false,
);

/// ST 白名单；白名单内 JS 支持的 flags 是 [jsSupportedRegexFlags]。
const String _stRegexFlagWhitelist = 'gmixXsuUAJ';
const String _jsSupportedRegexFlags = 'gimsu';

bool _hasValidStRegexFlags(String flags) {
  final seen = <String>{};
  for (var i = 0; i < flags.length; i++) {
    final flag = flags[i];
    if (!_stRegexFlagWhitelist.contains(flag) || !seen.add(flag)) {
      return false;
    }
  }
  return true;
}

_ParsedRegex? _compileFallbackLiteral(String raw) {
  try {
    return _ParsedRegex(RegExp(raw), raw, '');
  } on FormatException {
    return null;
  }
}

_ParsedRegex? _parseRegexLiteral(String raw) {
  _debugDisplayRegexParseCount++;
  final match = _stRegexFromStringPattern.firstMatch(raw);
  if (match == null) return null;
  final source = match.group(2)!;
  final flags = match.group(3) ?? '';
  // ST 只在 flags 非空时检查白名单；`/foo/` 的空 flags 仍按 pattern 编译。
  if (flags.isNotEmpty && !_hasValidStRegexFlags(flags)) {
    return _compileFallbackLiteral(raw);
  }
  // 白名单内 x/X/U/A/J 是 PCRE 扩展，JS RegExp 构造会抛错，ST 捕获后跳过。
  for (final rune in flags.runes) {
    if (!_jsSupportedRegexFlags.codeUnits.contains(rune)) return null;
  }
  try {
    return _ParsedRegex(
      RegExp(
        source,
        caseSensitive: !flags.contains('i'),
        multiLine: flags.contains('m'),
        dotAll: flags.contains('s'),
        unicode: flags.contains('u'),
      ),
      source,
      flags,
    );
  } on FormatException {
    return null;
  }
}

String _substituteParams(
  String input, {
  required String characterName,
  required String userName,
}) {
  return input
      .replaceAll('{{char}}', characterName)
      .replaceAll('{{user}}', userName)
      .replaceAll('{{newline}}', '\n');
}

const Map<int, String> _regexMacroControlEscapes = {
  0: r'\0',
  9: r'\t',
  10: r'\n',
  11: r'\v',
  12: r'\f',
  13: r'\r',
};

const Set<int> _regexMacroSpecialCodes = {
  36, // $
  40, // (
  41, // )
  42, // *
  43, // +
  46, // .
  47, // /
  63, // ?
  91, // [
  92, // \
  93, // ]
  94, // ^
  123, // {
  124, // |
  125, // }
};

/// 复刻 ST `sanitizeRegexMacro`：转义正则元字符（含 `/`），
/// 并把控制字符写成正则转义序列。
String _sanitizeRegexMacro(String value) {
  if (value.isEmpty) return value;
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    final escaped = _regexMacroControlEscapes[rune];
    if (escaped != null) {
      buffer.write(escaped);
      continue;
    }
    if (_regexMacroSpecialCodes.contains(rune)) {
      buffer.writeCharCode(0x5c);
    }
    buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

final RegExp _matchTokenPattern = RegExp(
  r'\{\{match\}\}',
  caseSensitive: false,
);
final RegExp _replacementTokenPattern = RegExp(r'\$(\d+)|\$<([^>]+)>');

/// 执行单个脚本；replacement/匹配规则按 ST 1.19 语义。
String applyDisplayRegexScript(
  String input,
  DisplayRegexScript script, {
  required String characterName,
  required String userName,
  bool isMarkdown = true,
}) {
  if (input.isEmpty) return input;
  final patternText = switch (script.substituteRegex) {
    1 => _substituteParams(
      script.findRegex,
      characterName: characterName,
      userName: userName,
    ),
    2 => _substituteParams(
      script.findRegex,
      characterName: _sanitizeRegexMacro(characterName),
      userName: _sanitizeRegexMacro(userName),
    ),
    _ => script.findRegex,
  };
  final parsed = _cachedParsedRegex(patternText);
  if (parsed == null) return input;

  final template = script.replaceString.replaceAllMapped(
    _matchTokenPattern,
    (_) => r'$0',
  );
  String expand(Match m) {
    final expanded = template.replaceAllMapped(_replacementTokenPattern, (
      token,
    ) {
      final digits = token.group(1);
      String? value;
      if (digits != null) {
        var start = 0;
        while (start < digits.length - 1 && digits.codeUnitAt(start) == 0x30) {
          start++;
        }
        final normalized = digits.substring(start);
        final index = normalized.length > 18 ? null : int.tryParse(normalized);
        if (index == null || index > m.groupCount) return '';
        value = m.group(index);
      } else {
        final name = token.group(2);
        if (name != null) value = _namedGroup(m, name);
      }
      if (value == null || value.isEmpty) return '';
      return _trimCapture(value, script, characterName, userName);
    });
    return _substituteParams(
      expanded,
      characterName: characterName,
      userName: userName,
    );
  }

  if (!parsed.global) {
    final m = parsed.pattern.firstMatch(input);
    if (m == null) return input;
    return input.replaceRange(m.start, m.end, expand(m));
  }
  return input.replaceAllMapped(parsed.pattern, expand);
}

String? _namedGroup(Match m, String name) {
  // Dart RegExp 不暴露 named group 表；通过 groupNames 读取（Dart 3 支持）。
  try {
    final match = m as RegExpMatch;
    if (match.groupNames.contains(name)) return match.namedGroup(name);
  } on Object {
    // 旧运行时或不支持时按缺失组返回空串。
  }
  return null;
}

String _trimCapture(
  String value,
  DisplayRegexScript script,
  String characterName,
  String userName,
) {
  var out = value;
  for (final trim in script.trimStrings) {
    if (trim.isEmpty) continue;
    final needle = _substituteParams(
      trim,
      characterName: characterName,
      userName: userName,
    );
    if (needle.isNotEmpty) out = out.replaceAll(needle, '');
  }
  return out;
}
