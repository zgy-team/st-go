/// SillyTavern 显示正则（markdownOnly 脚本）在手机端的纯 Dart 执行器。
///
/// 与官方 `getRegexedString` 对齐的关键点：
/// - 只执行未禁用、`markdownOnly` 为真、placement 命中、depth 范围内的脚本；
/// - 宏替换（`{{char}}` / `{{user}}` / `{{match}}` / trimStrings）；
/// - 支持 `/pattern/flags`、`$1` / `$<name>` / `$$` 替换与 `substituteRegex`。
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
_ParsedRegex? _parseRegexLiteral(String raw) {
  _debugDisplayRegexParseCount++;
  final trimmed = raw.trim();
  if (trimmed.length < 2 || !trimmed.startsWith('/')) return null;
  var closing = -1;
  var escaped = false;
  var inClass = false;
  for (var i = 1; i < trimmed.length; i++) {
    final c = trimmed[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (c == '\\') {
      escaped = true;
      continue;
    }
    if (c == '[') {
      inClass = true;
      continue;
    }
    if (c == ']') {
      inClass = false;
      continue;
    }
    if (c == '/' && !inClass) {
      closing = i;
      break;
    }
  }
  if (closing < 0) return null;
  final source = trimmed.substring(1, closing);
  final flags = trimmed
      .substring(closing + 1)
      .replaceAll(RegExp(r'[^gimsuy]'), '');
  final dartFlags = flags
      .replaceAll('g', '')
      .replaceAll('u', '')
      .replaceAll('y', '');
  try {
    return _ParsedRegex(
      RegExp(
        source,
        caseSensitive: !dartFlags.contains('i'),
        multiLine: dartFlags.contains('m'),
        dotAll: dartFlags.contains('s'),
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
  String? match,
}) {
  var out = input
      .replaceAll('{{char}}', characterName)
      .replaceAll('{{user}}', userName)
      .replaceAll('{{newline}}', '\n');
  if (match != null) out = out.replaceAll('{{match}}', match);
  return out;
}

/// 执行单个脚本；replacement/匹配规则按 ST 1.19 语义。
String applyDisplayRegexScript(
  String input,
  DisplayRegexScript script, {
  required String characterName,
  required String userName,
  bool isMarkdown = true,
}) {
  if (input.isEmpty) return input;
  final macroChar = script.substituteRegex == 2
      ? RegExp.escape(characterName)
      : characterName;
  final macroUser = script.substituteRegex == 2
      ? RegExp.escape(userName)
      : userName;
  var patternText = script.findRegex;
  if (script.substituteRegex != 0) {
    patternText = _substituteParams(
      patternText,
      characterName: macroChar,
      userName: macroUser,
    );
  }
  final parsed = _cachedParsedRegex(patternText);
  if (parsed == null) return input;

  final template = script.replaceString.replaceAll('{{match}}', r'$0');
  String expand(Match m) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < template.length) {
      final ch = template[i];
      if (ch != r'$' || i + 1 >= template.length) {
        buffer.write(ch);
        i++;
        continue;
      }
      final next = template[i + 1];
      if (next == r'$') {
        buffer.write(r'$');
        i += 2;
        continue;
      }
      if (next == '&') {
        buffer.write(m.group(0) ?? '');
        i += 2;
        continue;
      }
      if (next == '<') {
        final end = template.indexOf('>', i + 2);
        if (end > 0) {
          final name = template.substring(i + 2, end);
          final groupValue = _namedGroup(m, name);
          if (groupValue != null) {
            buffer.write(
              _trimCapture(groupValue, script, characterName, userName),
            );
          }
          i = end + 1;
          continue;
        }
      }
      if (next.codeUnitAt(0) >= 48 && next.codeUnitAt(0) <= 57) {
        var end = i + 2;
        var numText = next;
        if (end < template.length &&
            template.codeUnitAt(end) >= 48 &&
            template.codeUnitAt(end) <= 57) {
          final candidate = int.tryParse(template.substring(i + 1, end + 1));
          if (candidate != null && candidate <= m.groupCount) {
            numText = template.substring(i + 1, end + 1);
            end++;
          }
        }
        final index = int.tryParse(numText) ?? 0;
        if (index <= m.groupCount) {
          final value = m.group(index) ?? '';
          buffer.write(_trimCapture(value, script, characterName, userName));
        }
        i = end;
        continue;
      }
      buffer.write(ch);
      i++;
    }
    return _substituteParams(
      buffer.toString(),
      characterName: characterName,
      userName: userName,
      match: m.group(0),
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
