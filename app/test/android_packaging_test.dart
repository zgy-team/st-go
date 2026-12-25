import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android release 打包压缩 native 库，守住 25MiB APK 门禁', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('packaging {'));
    expect(gradle, contains('jniLibs {'));
    expect(gradle, contains('useLegacyPackaging = true'));
  });
}
