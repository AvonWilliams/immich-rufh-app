import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';

void main() {
  group('RufhAssetData', () {
    test('serializes ASCII filename, dates and optional fields', () {
      const data = RufhAssetData(
        originalFileName: 'photo.jpg',
        fileCreatedAt: '2024-01-02T00:00:00.000Z',
        fileModifiedAt: '2024-01-01T00:00:00.000Z',
        isFavorite: true,
        livePhotoVideoId: '5d8b1e1e-1111-4333-8444-555555555555',
        iCloudId: 'icloud-1',
        visibility: 'hidden',
      );

      expect(
        data.toStructuredDictionary(),
        'original-file-name="photo.jpg", '
        'file-created-at="2024-01-02T00:00:00.000Z", '
        'file-modified-at="2024-01-01T00:00:00.000Z", '
        'is-favorite=?1, '
        'live-photo-video-id="5d8b1e1e-1111-4333-8444-555555555555", '
        'i-cloud-id="icloud-1", '
        'visibility=hidden',
      );
    });

    test('encodes non-ASCII filename as RFC 9651 Display String with lowercase hex', () {
      const data = RufhAssetData(
        originalFileName: 'été 100%.jpg',
        fileCreatedAt: '2024-01-02T00:00:00.000Z',
        fileModifiedAt: '2024-01-01T00:00:00.000Z',
      );

      expect(
        data.toStructuredDictionary(),
        'original-file-name=%"%c3%a9t%c3%a9 100%25.jpg", '
        'file-created-at="2024-01-02T00:00:00.000Z", '
        'file-modified-at="2024-01-01T00:00:00.000Z"',
      );
    });

    test('escapes quotes in filenames and omits null optional fields', () {
      const data = RufhAssetData(
        originalFileName: 'photo-"x".jpg',
        fileCreatedAt: 'a',
        fileModifiedAt: 'b',
        isFavorite: false,
      );
      final encoded = data.toStructuredDictionary();
      expect(encoded, contains('original-file-name=%"photo-%22x%22.jpg"'));
      expect(encoded, contains('is-favorite=?0'));
      expect(encoded, isNot(contains('i-cloud-id')));
      expect(encoded, isNot(contains('visibility')));
    });
  });

  test('omits empty iCloudId and livePhotoVideoId members', () {
    const data = RufhAssetData(
      originalFileName: 'photo.jpg',
      fileCreatedAt: '2024-01-01T00:00:00Z',
      fileModifiedAt: '2024-01-01T00:00:00Z',
      iCloudId: '',
      livePhotoVideoId: '',
    );
    final encoded = data.toStructuredDictionary();
    expect(encoded, isNot(contains('i-cloud-id')));
    expect(encoded, isNot(contains('live-photo-video-id')));
  });

  test('toReprDigest formats sha1 base64', () {
    expect(toReprDigest('qZk+NkcGgWq6PiVxeFDCbJzQ2J0='), 'sha=:qZk+NkcGgWq6PiVxeFDCbJzQ2J0=:');
  });

  group('RufhPieceSizer', () {
    test('clamps start to cap and floor', () {
      expect(RufhPieceSizer(start: rufhDefaultPieceSize, ceiling: 10 * 1024 * 1024).current, 10 * 1024 * 1024);
      expect(RufhPieceSizer(start: 100, ceiling: rufhDefaultPieceSize).current, rufhMinPieceSize);
      expect(pieceSize(null), rufhDefaultPieceSize);
      expect(pieceSize(0), rufhDefaultPieceSize);
      expect(pieceSize(2 * 1024 * 1024), 2 * 1024 * 1024);
    });

    test('shrinks on failure and grows after four clean pieces', () {
      final sizer = RufhPieceSizer(start: 8 * 1024 * 1024, ceiling: 8 * 1024 * 1024, floor: 1024 * 1024);
      sizer.shrink();
      expect(sizer.current, 4 * 1024 * 1024);
      sizer.shrink(sent: 1024 * 1024);
      expect(sizer.current, 1024 * 1024);
      for (var i = 0; i < 4; i++) {
        sizer.recordCleanPiece();
      }
      expect(sizer.current, 1536 * 1024);
    });
  });

  group('UploadCapability', () {
    test('round-trips native capability with limits', () {
      const capability = UploadCapability(
        protocol: UploadProtocol.immichV4,
        maxAppendSize: 500,
        minSize: 1,
        maxSize: 1000,
        maxAgeSeconds: 3600,
      );
      final restored = UploadCapability.fromJson(capability.toJson());
      expect(restored.protocol, UploadProtocol.immichV4);
      expect(restored.maxAppendSize, 500);
      expect(restored.minSize, 1);
      expect(restored.maxSize, 1000);
      expect(restored.allowsResumableSize(500), isTrue);
      expect(restored.allowsResumableSize(0), isFalse);
      expect(restored.allowsResumableSize(1001), isFalse);
    });

    test('rejects stale v37 capability cache without protocol marker', () {
      expect(
        () => UploadCapability.fromJson({'mode': 'rufh', 'maxAppendSize': null, 'resumeRecover': true}),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
