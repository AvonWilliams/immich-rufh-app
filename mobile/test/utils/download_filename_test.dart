import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/download_filename.dart';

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
  };

  for (final MapEntry(key: name, value: expected) in expectedNames.entries) {
    test('turns "${name.replaceAll('\n', r'\n')}" into a name the downloader accepts', () {
      final filename = toDownloadFilename(name, fallback: 'asset-id');

      expect(filename, expected);
      expect(DownloadTask(url: 'https://example.com', filename: filename).filename, expected);
    });
  }
}
