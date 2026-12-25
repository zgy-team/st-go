import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app/app.dart';
import 'core/app_db.dart';
import 'core/device_profile.dart';
import 'core/session_store.dart';
import 'state/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DeviceProfile.instance.load();
  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  final db = await AppDb.open();
  final store = SessionStore();
  final saved = await store.load();

  var themeMode = ThemeMode.system;
  final savedTheme = (await db.loadKv('setting|theme_mode'))?.value;
  if (savedTheme is String) {
    themeMode = ThemeMode.values.firstWhere(
      (m) => m.name == savedTheme,
      orElse: () => ThemeMode.system,
    );
  }

  runApp(
    ProviderScope(
      overrides: [
        appDbProvider.overrideWithValue(db),
        sessionStoreProvider.overrideWithValue(store),
        initialSessionProvider.overrideWithValue(saved),
        initialThemeModeProvider.overrideWithValue(themeMode),
      ],
      child: const StGoApp(),
    ),
  );
}
