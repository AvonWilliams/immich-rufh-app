import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/models/upload/share_intent_attachment.model.dart';
import 'package:immich_mobile/providers/asset_viewer/share_intent_upload.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/share_intent_service.dart';
import 'package:mocktail/mocktail.dart';

import '../../service.mocks.dart';

class MockAppRouter extends Mock implements AppRouter {}

class MockShareIntentService extends Mock implements ShareIntentService {}

void main() {
  test('files left unfinished by a stopped upload can be uploaded again', () async {
    final uploads = MockForegroundUploadService();
    final notifier = ShareIntentUploadStateNotifier(MockAppRouter(), () => uploads, MockShareIntentService());
    addTearDown(notifier.dispose);
    final attachments = [
      for (final name in ['done', 'failed', 'stopped'])
        ShareIntentAttachment(
          path: '/shared/$name.jpg',
          type: ShareIntentAttachmentType.image,
          status: UploadStatus.enqueued,
        ),
    ];
    notifier.addAttachments(attachments);
    when(
      () => uploads.uploadShareIntent(
        any(),
        onProgress: any(named: 'onProgress'),
        onSuccess: any(named: 'onSuccess'),
        onError: any(named: 'onError'),
      ),
    ).thenAnswer((invocation) async {
      final onSuccess = invocation.namedArguments[#onSuccess] as void Function(String, String);
      final onError = invocation.namedArguments[#onError] as void Function(String, String);
      onSuccess(attachments[0].id.toString(), 'remote-1');
      onError(attachments[1].id.toString(), 'broken');
    });

    await notifier.uploadAll([for (final attachment in attachments) File(attachment.path)]);

    expect(notifier.state.map((attachment) => attachment.status), [
      UploadStatus.complete,
      UploadStatus.failed,
      UploadStatus.enqueued,
    ]);
  });

  test('files shared after a login use the upload service of that login', () async {
    final beforeLogin = MockForegroundUploadService();
    final afterLogin = MockForegroundUploadService();
    var current = beforeLogin;
    final container = ProviderContainer(
      overrides: [
        appRouterProvider.overrideWithValue(MockAppRouter()),
        shareIntentServiceProvider.overrideWithValue(MockShareIntentService()),
        foregroundUploadServiceProvider.overrideWith((ref) => current),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(shareIntentUploadProvider.notifier);
    for (final uploads in [beforeLogin, afterLogin]) {
      when(
        () => uploads.uploadShareIntent(
          any(),
          onProgress: any(named: 'onProgress'),
          onSuccess: any(named: 'onSuccess'),
          onError: any(named: 'onError'),
        ),
      ).thenAnswer((_) async {});
    }

    current = afterLogin;
    container.invalidate(foregroundUploadServiceProvider);
    await notifier.uploadAll([File('/shared/video.mp4')]);

    verifyNever(
      () => beforeLogin.uploadShareIntent(
        any(),
        onProgress: any(named: 'onProgress'),
        onSuccess: any(named: 'onSuccess'),
        onError: any(named: 'onError'),
      ),
    );
    verify(
      () => afterLogin.uploadShareIntent(
        any(),
        onProgress: any(named: 'onProgress'),
        onSuccess: any(named: 'onSuccess'),
        onError: any(named: 'onError'),
      ),
    ).called(1);
  });
}
