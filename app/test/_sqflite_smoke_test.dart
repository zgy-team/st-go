import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('sqflite ffi opens a db', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('create table t(a int)');
    await db.insert('t', {'a': 42});
    expect((await db.query('t')).first['a'], 42);
    await db.close();
  });
}
