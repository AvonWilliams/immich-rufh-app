import 'package:pigeon/pigeon.dart';

class UploadSessionNotification {
  final String title;
  final String text;
  final String stopLabel;
  final int progressPercent;

  const UploadSessionNotification({
    required this.title,
    required this.text,
    required this.stopLabel,
    required this.progressPercent,
  });
}

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/upload_session_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/upload/UploadSession.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.upload'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
@HostApi()
abstract class UploadSessionHostApi {
  @async
  bool start(UploadSessionNotification notification);

  void update(UploadSessionNotification notification);

  void stop({required bool runSkippedBackup});
}

@FlutterApi()
abstract class UploadSessionFlutterApi {
  void onStopRequested();

  void onMeteredChanged(bool isMetered);
}
