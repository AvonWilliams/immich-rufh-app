import 'package:pigeon/pigeon.dart';

class UploadSessionNotification {
  final String title;
  final String stopLabel;

  const UploadSessionNotification({required this.title, required this.stopLabel});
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

  void keepAwake();

  void stop({required bool runSkippedBackup});
}

@FlutterApi()
abstract class UploadSessionFlutterApi {
  void onStopRequested();

  void onMeteredChanged(bool isMetered);
}
