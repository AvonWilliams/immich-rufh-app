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

  static const Duration _keepAwakeInterval = Duration(hours: 1);

  final UploadSessionHostApi _host;
  final ForegroundUploadService _uploads;
  final BackgroundWorkerLockService _lock;
  final void Function() _onStopRequested;
  final void Function() _onFinished;
  final DateTime Function() _now;
  final Logger _logger = Logger('BackgroundUploadSession');

  bool _isActive = false;
  int _startCount = 0;
  late DateTime _lastKeptAwake;

  Future<bool> begin() async {
    if (_isActive || _uploads.activity.value == null) {
      return _isActive;
    }
    _isActive = true;
    _lastKeptAwake = _now();
    final startNumber = ++_startCount;
    unawaited(_tryNative('lock', _lock.lock));
    final isStarted = await _start();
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

  Future<bool> _start() async {
    try {
      return await _host.start(
        UploadSessionNotification(
          title: StaticTranslations.instance.uploading_media,
          stopLabel: StaticTranslations.instance.stop,
        ),
      );
    } catch (error, stackTrace) {
      _logger.warning('Could not start the background upload service', error, stackTrace);
      return false;
    }
  }

  void _onActivityChanged() {
    if (_uploads.activity.value == null) {
      unawaited(_finish());
      return;
    }
    final now = _now();
    if (now.difference(_lastKeptAwake) < _keepAwakeInterval) {
      return;
    }
    _lastKeptAwake = now;
    unawaited(_tryNative('keepAwake', _host.keepAwake));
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
}
