import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/upload/background_upload_session.dart';
import 'package:immich_mobile/platform/upload_session_api.g.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';

final backgroundUploadSessionProvider = Provider<BackgroundUploadSession>((ref) {
  final uploads = ref.watch(foregroundUploadServiceProvider);
  final session = BackgroundUploadSession(
    host: UploadSessionHostApi(),
    uploads: uploads,
    lock: ref.watch(backgroundWorkerLockServiceProvider),
    onStopRequested: () {
      ref.read(backupProvider.notifier).stopForegroundBackup(reason: "the background upload being stopped");
      uploads.cancel();
    },
    onFinished: () =>
        ref.read(backupProvider.notifier).stopForegroundBackup(reason: "the background upload being finished"),
  );
  UploadSessionFlutterApi.setUp(session);
  return session;
});
