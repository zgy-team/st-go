import 'dart:convert';
import 'dart:io';

import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

Map<String, Object?> _row(dynamic raw) {
  final map = (raw as Map).cast<String, Object?>();
  final copy = <String, Object?>{};
  for (final e in map.entries) {
    final v = e.value;
    if (v is Map) {
      copy[e.key] = v.cast<String, Object?>();
    } else {
      copy[e.key] = v;
    }
  }
  return copy;
}

void main() {
  test('contentVersion 金样与插件逐位一致', () {
    final cases = jsonDecode(
      File('test/goldens/content_version.json').readAsStringSync(),
    ) as List;
    expect(cases.length, greaterThanOrEqualTo(20));
    for (final c in cases) {
      final map = c as Map;
      final actual = contentVersion(
        mes: map['mes'] as String,
        name: map['name'] as String?,
        type: map['type'] as String?,
      );
      expect(
        actual,
        map['expected'],
        reason: 'mes=${map['mes']} name=${map['name']}',
      );
    }
  });

  test('floorRef 金样', () {
    final data = jsonDecode(
      File('test/goldens/floor_ref.json').readAsStringSync(),
    ) as Map;
    for (final c in data['refCases'] as List) {
      final map = c as Map;
      final rows = (map['rows'] as List).map(_row).toList();
      final actual = floorRef(rows, map['index'] as int);
      final expected = map['ref'];
      if (expected == null) {
        expect(actual, isNull, reason: map['name'] as String);
      } else {
        expect(actual?.toJson(), expected, reason: map['name'] as String);
      }
    }
    final normalRows =
        ((data['refCases'] as List).firstWhere(
              (c) => (c as Map)['name'] == 'normal',
            ) as Map)['rows']
            as List;
    final rows = normalRows.map(_row).toList();
    for (final m in data['matches'] as List) {
      final map = m as Map;
      final refJson = map['ref'];
      FloorRef? ref;
      if (refJson != null) {
        final r = refJson as Map;
        ref = FloorRef(
          index: r['index'] as int,
          sendDate: r['sendDate'] as String,
          swipeId: r['swipeId'] as int,
          isUser: r['isUser'] as bool,
          contentVersion: r['contentVersion'] as String,
        );
      }
      expect(
        matchesFloor(rows, ref, map['action'] as String),
        map['expected'],
        reason: map['name'] as String,
      );
    }
  });

  test('requestId 是 32 位小写 hex 且不重复', () {
    final ids = List.generate(200, (_) => generateRequestId());
    expect(ids.every(isValidRequestId), isTrue);
    expect(ids.toSet().length, ids.length);
    expect(isValidRequestId('ABCDEF'), isFalse);
  });
}
