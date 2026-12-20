import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  const strippedPermissions = [
    'android.permission.FOREGROUND_SERVICE_LOCATION',
    'android.permission.ACCESS_BACKGROUND_LOCATION',
    'android.permission.READ_MEDIA_AUDIO',
  ];

  const keptPermissions = [
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.READ_MEDIA_IMAGES',
    'android.permission.READ_MEDIA_VIDEO',
    'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
    'android.permission.ACCESS_MEDIA_LOCATION',
    'android.permission.MANAGE_MEDIA',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.USE_BIOMETRIC',
  ];

  List<String> entriesDeclaring(String permission) => RegExp(
    '<uses-permission\\b[^>]*android:name="${RegExp.escape(permission)}"[^>]*>',
  ).allMatches(manifest).map((match) => match[0]!).toList();

  for (final permission in strippedPermissions) {
    test('$permission is stripped from the merged manifest', () {
      final entries = entriesDeclaring(permission);
      expect(entries, isNotEmpty);
      expect(entries, everyElement(contains('tools:node="remove"')));
    });
  }

  for (final permission in keptPermissions) {
    test('$permission stays granted', () {
      final entries = entriesDeclaring(permission);
      expect(entries, isNotEmpty);
      expect(entries, everyElement(isNot(contains('tools:node="remove"'))));
    });
  }

  test('GeolocatorLocationService strips foregroundServiceType without removing service', () {
    final entries = RegExp(
      r'<service\b[^>]*android:name="com\.baseflow\.geolocator\.GeolocatorLocationService"[^>]*>',
    ).allMatches(manifest).map((match) => match[0]!).toList();
    expect(entries, isNotEmpty);
    expect(entries, everyElement(contains('tools:remove="android:foregroundServiceType"')));
    expect(entries, everyElement(isNot(contains('tools:node="remove"'))));
  });
}
