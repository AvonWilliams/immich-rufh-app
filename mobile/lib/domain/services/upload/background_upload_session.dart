import 'dart:async';

import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/platform/upload_session_api.g.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:logging/logging.dart';

class BackgroundUploadSession implements UploadSessionFlutterApi {
  BackgroundUploadSession({
    required this._host,
    required this._uploads,
    required this._lock,
    required this._onStopRequested,
    required this._onFinished,
    this._now = DateTime.now,
  });

  static const Duration _updateInterval = Duration(seconds: 1);

  final UploadSessionHostApi _host;
  final ForegroundUploadService _uploads;
  final BackgroundWorkerLockService _lock;
  final void Function() _onStopRequested;
  final void Function() _onFinished;
  final DateTime Function() _now;
  final Logger _logger = Logger('BackgroundUploadSession');

  bool _isActive = false;
  int _startCount = 0;
  late DateTime _lastUpdate;

  Future<bool> begin() async {
    final activity = _uploads.activity.value;
    if (_isActive || activity == null) {
      return _isActive;
    }
    _isActive = true;
    _lastUpdate = _now();
    final startNumber = ++_startCount;
    unawaited(_tryNative('lock', _lock.lock));
    final isStarted = await _start(activity);
    final hasAppReturned = !_isActive || startNumber != _startCount;
    if (hasAppReturned) {
      return true;
    }
    if (!isStarted) {
      _isActive = false;
      return false;
    }
    _uploads.activity.addListener(_onActivityChanged);
    _onActivityChanged();
    return true;
  }

  Future<void> end() async {
    if (!_isActive) {
      return;
    }
    _deactivate();
    await _tryNative('stop', () => _host.stop(runSkippedBackup: false));
  }

  @override
  void onStopRequested() {
    if (!_isActive) {
      return;
    }
    _logger.info('Background upload stopped');
    _deactivate();
    _onStopRequested();
    unawaited(_tryNative('unlock', _lock.unlock));
  }

  @override
  void onMeteredChanged(bool isMetered) {
    if (_isActive && isMetered) {
      _uploads.stopWifiOnlyUploads();
    }
  }

  Future<bool> _start(UploadActivity activity) async {
    try {
      return await _host.start(_describe(activity));
    } catch (error, stackTrace) {
      _logger.warning('Could not start the background upload service', error, stackTrace);
      return false;
    }
  }

  void _onActivityChanged() {
    final activity = _uploads.activity.value;
    if (activity == null) {
      unawaited(_finish());
      return;
    }
    final now = _now();
    if (now.difference(_lastUpdate) < _updateInterval) {
      return;
    }
    _lastUpdate = now;
    unawaited(_tryNative('update', () => _host.update(_describe(activity))));
  }

  Future<void> _finish() async {
    _deactivate();
    _onFinished();
    await _tryNative('unlock', _lock.unlock);
    await _tryNative('stop', () => _host.stop(runSkippedBackup: true));
  }

  void _deactivate() {
    _isActive = false;
    _uploads.activity.removeListener(_onActivityChanged);
  }

  Future<void> _tryNative(String name, Future<void> Function() call) async {
    try {
      await call();
    } catch (error, stackTrace) {
      _logger.warning('Background upload $name failed', error, stackTrace);
    }
  }

  UploadSessionNotification _describe(UploadActivity activity) {
    final percent = (activity.progress * 100).floor().clamp(0, 100);
    return UploadSessionNotification(
      title: StaticTranslations.instance.uploading_media,
      text: '${activity.finished} / ${activity.total} · $percent%',
      stopLabel: StaticTranslations.instance.stop,
      progressPercent: percent,
    );
  }
}
