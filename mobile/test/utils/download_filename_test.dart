import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/download_filename.dart';
import 'package:path/path.dart' as p;

void main() {
  const expectedNames = {
    'IMG_1.jpg': 'IMG_1.jpg',
    'Photo 1 名字 (2).jpg': 'Photo 1 名字 (2).jpg',
    '.hidden.jpg': '.hidden.jpg',
    'WhatsApp Image 2020-01-01 at 10:30:12.jpeg': 'WhatsApp Image 2020-01-01 at 10_30_12.jpeg',
    r'a/b\c.jpg': 'a_b_c.jpg',
    'a<b>"c"|d?*.jpg': 'a_b__c__d__.jpg',
    'line\nbreak\x7F.jpg': 'line_break_.jpg',
    'trailing. . ': 'trailing',
    'con.jpg': '_con.jpg',
    'LPT9': '_LPT9',
    'console.jpg': 'console.jpg',
    '?': 'asset-id',
    '': 'asset-id',
    '..': 'asset-id',
    ' . ': 'asset-id',
    ' IMG.jpg': 'IMG.jpg',
    '\u00A0IMG.jpg': 'IMG.jpg',
    '\u3000IMG.jpg ': 'IMG.jpg',
    'a\u00A0.': 'a',
    'a.\u0085': 'a',
    '\u0085a': 'a',
    ' con.jpg': '_con.jpg',
    'a\u00A0b\u3000c.jpg': 'a\u00A0b\u3000c.jpg',
    '\x1Ca.jpg\x1F': '_a.jpg_',
    '_': 'asset-id',
    '__.': 'asset-id',
    '???': 'asset-id',
    '__.jpg': '__.jpg',
  };

  for (final MapEntry(key: name, value: expected) in expectedNames.entries) {
    test('turns "${name.replaceAll('\n', r'\n')}" into a name the downloader accepts', () {
      final filename = toDownloadFilename(name, fallback: 'asset-id');

      expect(filename, expected);
      expect(DownloadTask(url: 'https://example.com', filename: filename).filename, expected);
      expect(_savedByAndroid(filename), filename);
      expect(toDownloadFilename(filename, fallback: 'asset-id'), filename);
      final base = p.basenameWithoutExtension(filename);
      for (final derived in [
        '$base-preview.jpg',
        '$base (2)${p.extension(filename)}',
        filename.toUpperCase().replaceAll(RegExp(r'\.(JPG|HEIC)$'), '.MOV'),
      ]) {
        expect(_savedByAndroid(derived), derived);
      }
    });
  }
}

String _savedByAndroid(String filename) {
  final withoutBlankEdges = filename.replaceAll(RegExp(r'^[\s\x1C-\x1F]+|[\s\x1C-\x1F]+$'), '');
  final saved = withoutBlankEdges
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
      .replaceAll(RegExp(r'[:<>"|?*]'), '_')
      .replaceFirstMapped(RegExp(r'[. ]+(\u0085?)$'), (match) => match.group(1)!);
  final isRefused = RegExp(
    r'^[_.]*$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
    caseSensitive: false,
  ).hasMatch(saved);
  return isRefused ? '' : saved;
}
