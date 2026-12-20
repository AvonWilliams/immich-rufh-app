import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

const _densities = ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi'];
const _res = 'android/app/src/main/res';
const _catalogue = 'ios/Runner/Assets.xcassets';

Future<Image> _decode(String path) async {
  final codec = await instantiateImageCodec(await File(path).readAsBytes());
  return (await codec.getNextFrame()).image;
}

Future<bool> _hasColor(String path, List<int> color, {int tolerance = 12}) async {
  final image = await _decode(path);
  final pixels = (await image.toByteData(format: ImageByteFormat.rawStraightRgba))!;
  return Iterable<int>.generate(
    image.width * image.height,
  ).any((i) => [0, 1, 2, 3].every((channel) => (pixels.getUint8(i * 4 + channel) - color[channel]).abs() < tolerance));
}

const _lightInk = [0x0F, 0x17, 0x2A, 0xFF];
const _lightRule = [0xC8, 0x1E, 0x2B, 0xFF];
const _darkInk = [0xF8, 0xFA, 0xFC, 0xFF];
const _darkRule = [0xFF, 0x5C, 0x63, 0xFF];

void main() {
  final pairs = {
    'assets/immich-logo.png': 'assets/immich-logo-dark.png',
    for (final density in _densities) ...{
      '$_res/drawable-$density/splash.png': '$_res/drawable-night-$density/splash.png',
      '$_res/drawable-$density/android12splash.png': '$_res/drawable-night-$density/android12splash.png',
    },
    for (final scale in ['', '@2x', '@3x'])
      '$_catalogue/LaunchImage.imageset/LaunchImage$scale.png':
          '$_catalogue/LaunchImage.imageset/LaunchImageDark$scale.png',
  };

  for (final MapEntry(key: light, value: dark) in pairs.entries) {
    testWidgets('$dark is the dark version of its light twin', (tester) async {
      await tester.runAsync(() async {
        final lightImage = await _decode(light);
        final darkImage = await _decode(dark);
        expect((darkImage.width, darkImage.height), (lightImage.width, lightImage.height));
        expect(await _hasColor(light, _lightInk), isTrue);
        expect(await _hasColor(light, _lightRule), isTrue);
        expect(await _hasColor(light, _darkInk), isFalse);
        expect(await _hasColor(light, _darkRule), isFalse);
        expect(await _hasColor(dark, _darkInk), isTrue);
        expect(await _hasColor(dark, _darkRule), isTrue);
        expect(await _hasColor(dark, _lightInk), isFalse);
        expect(await _hasColor(dark, _lightRule), isFalse);
      });
    });
  }

  const assetPairs = {
    'assets/immich-logo-inline-light.png': 'assets/immich-logo-inline-dark.png',
    'assets/immich-text-light.png': 'assets/immich-text-dark.png',
  };

  for (final MapEntry(key: light, value: dark) in assetPairs.entries) {
    testWidgets('$dark is the light-lettered dark version of $light', (tester) async {
      await tester.runAsync(() async {
        final lightImage = await _decode(light);
        final darkImage = await _decode(dark);
        expect((darkImage.width, darkImage.height), (lightImage.width, lightImage.height));
        expect(await _hasColor(light, _lightInk), isTrue);
        expect(await _hasColor(light, _lightRule), isTrue);
        expect(await _hasColor(light, _darkInk), isFalse);
        expect(await _hasColor(light, _darkRule), isFalse);
        expect(await _hasColor(dark, _darkInk), isTrue);
        expect(await _hasColor(dark, _darkRule), isTrue);
        expect(await _hasColor(dark, _lightInk), isFalse);
        expect(await _hasColor(dark, _lightRule), isFalse);
      });
    });
  }

  test('the dark logo of the app bar has light letters', () {
    final logo = File('assets/immich-logo-inline-dark.svg').readAsStringSync();
    final lightLogo = File('assets/immich-logo-inline-light.svg').readAsStringSync();
    expect(logo, contains('#F8FAFC'));
    expect(logo, contains('#FF5C63'));
    expect(logo, isNot(contains('#0F172A')));
    expect(logo, isNot(contains('#C81E2B')));
    expect(logo, isNot(contains('#4251B0')));
    expect(logo, isNot(contains('#ACCBFA')));
    expect(lightLogo, contains('#0F172A'));
    expect(lightLogo, contains('#C81E2B'));
    expect(lightLogo, isNot(contains('#F8FAFC')));
    expect(lightLogo, isNot(contains('#FF5C63')));
    expect(lightLogo, isNot(contains('#4251B0')));
    expect(lightLogo, isNot(contains('#ACCBFA')));
  });

  for (final set in ['AppIcon.appiconset', 'LaunchImage.imageset']) {
    test('$set names a dark picture, and every picture it names exists', () {
      final folder = Directory('$_catalogue/$set');
      final contents = jsonDecode(File('${folder.path}/Contents.json').readAsStringSync()) as Map<String, dynamic>;
      final images = (contents['images'] as List).cast<Map<String, dynamic>>();
      final named = {for (final image in images) image['filename'] as String};
      final onDisk = {
        for (final file in folder.listSync())
          if (file.path.endsWith('.png')) file.uri.pathSegments.last,
      };
      expect(named, onDisk);

      final looks = {for (final image in images) ...?image['appearances'] as List?}.map((look) => look['value']);
      expect(looks, contains('dark'));
    });
  }
}
