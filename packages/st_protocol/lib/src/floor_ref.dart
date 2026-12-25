import 'digest.dart';

/// 楼层引用：与插件 `floorRef` 一字不差（见 recovery.js）。
class FloorRef {
  const FloorRef({
    required this.index,
    required this.sendDate,
    required this.swipeId,
    required this.isUser,
    required this.contentVersion,
  });

  final int index;
  final String sendDate;
  final int swipeId;
  final bool isUser;
  final String contentVersion;

  Map<String, Object?> toJson() => {
    'index': index,
    'sendDate': sendDate,
    'swipeId': swipeId,
    'isUser': isUser,
    'contentVersion': contentVersion,
  };

  factory FloorRef.fromJson(Map<String, Object?> json) => FloorRef(
    index: json['index'] is int ? json['index']! as int : 0,
    sendDate: json['sendDate'] is String ? json['sendDate']! as String : '',
    swipeId: json['swipeId'] is int ? json['swipeId']! as int : 0,
    isUser: json['isUser'] == true,
    contentVersion: json['contentVersion'] is String
        ? json['contentVersion']! as String
        : '',
  );

  @override
  bool operator ==(Object other) =>
      other is FloorRef &&
      other.index == index &&
      other.sendDate == sendDate &&
      other.swipeId == swipeId &&
      other.isUser == isUser &&
      other.contentVersion == contentVersion;

  @override
  int get hashCode =>
      Object.hash(index, sendDate, swipeId, isUser, contentVersion);
}

String _date(Map<String, Object?>? row) =>
    row?['send_date'] is String ? row!['send_date']! as String : '';

int? _swipe(Map<String, Object?>? row) {
  final v = row?['swipe_id'];
  if (v == null) return 0;
  return v is int ? v : null;
}

/// 复刻 recovery.js 的 floorRef：空 send_date、重复 send_date、系统楼都返回 null。
///
/// 返回 null 表示拒绝建 ref（插件同款语义），绝不猜测是哪一楼。
FloorRef? floorRef(List<Map<String, Object?>> rows, int index) {
  if (index < 0 || index >= rows.length) return null;
  final row = rows[index];
  final sendDate = _date(row);
  final mes = row['mes'];
  if (row['is_system'] == true ||
      sendDate.trim().isEmpty ||
      sendDate.length > 200 ||
      mes is! String) {
    return null;
  }
  final sameDateCount = rows.where((r) => _date(r) == sendDate).length;
  if (sameDateCount != 1) return null;
  final swipeId = _swipe(row);
  if (swipeId == null || swipeId < 0 || swipeId > 10000) return null;
  final extra = row['extra'];
  final type = extra is Map ? extra['type'] : null;
  final name = row['name'];
  return FloorRef(
    index: index,
    sendDate: sendDate,
    swipeId: swipeId,
    isUser: row['is_user'] == true,
    contentVersion: contentVersion(
      mes: mes,
      name: name is String ? name : null,
      type: type is String ? type : null,
    ),
  );
}

/// 复刻 recovery.js 的 matchesFloor。
bool matchesFloor(
  List<Map<String, Object?>> rows,
  FloorRef? ref,
  String action,
) {
  if (ref == null) return false;
  if (action == 'roll' && ref.index != rows.length - 1) return false;
  if (action == 'delete' && ref.isUser) return false;
  final current = floorRef(rows, ref.index);
  return current != null &&
      current.sendDate == ref.sendDate &&
      current.swipeId == ref.swipeId &&
      current.isUser == ref.isUser &&
      current.contentVersion == ref.contentVersion;
}
