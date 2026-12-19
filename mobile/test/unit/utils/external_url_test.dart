import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/external_url.dart';

void main() {
  test('accepts https URLs with authority only by default', () {
    expect(isSafeExternalUrl(Uri.parse('https://example.test/path')), isTrue);
    expect(isSafeExternalUrl(Uri.parse('http://example.test/path')), isFalse);
    expect(isSafeExternalUrl(Uri.parse('http://example.test/path'), allowedSchemes: const {'https', 'http'}), isTrue);
    expect(isSafeExternalUrl(Uri.parse('javascript:alert(1)')), isFalse);
    expect(isSafeExternalUrl(Uri.parse('file:///etc/passwd')), isFalse);
    expect(isSafeExternalUrl(Uri.parse('https:no-host')), isFalse);
  });

  test('rejects URLs with an empty host', () {
    const schemes = {'https', 'http'};
    expect(isSafeExternalUrl(Uri.parse('https://'), allowedSchemes: schemes), isFalse);
    expect(isSafeExternalUrl(Uri.parse('http://'), allowedSchemes: schemes), isFalse);
    expect(isSafeExternalUrl(Uri.parse('https://example.com')), isTrue);
    expect(isSafeExternalUrl(Uri.parse('http://192.0.2.1:2283'), allowedSchemes: schemes), isTrue);
  });

  test('geo URLs need a non-empty host', () {
    expect(isSafeGeoOrHttpsUrl(Uri.parse('geo:37.78,-122.4?z=16')), isTrue);
    expect(isSafeGeoOrHttpsUrl(Uri.parse('geo:')), isFalse);
    expect(isSafeGeoOrHttpsUrl(Uri.parse('https://maps.example.test')), isTrue);
    expect(isSafeGeoOrHttpsUrl(Uri.parse('http://maps.example.test')), isFalse);
  });
}
