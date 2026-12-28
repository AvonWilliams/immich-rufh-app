import 'dart:async';

class SlowUploadWatch {
  SlowUploadWatch({required this.window, required this.onSlow});

  static const int _minBytesPerMinute = 2 * 1024 * 1024;
  static const int _serverChecksumBytesPerSecond = 10 * 1024 * 1024;

  final Duration window;
  final void Function() onSlow;
  bool isPaused = false;
  Timer? _ticker;
  ({String id, String filename})? _current;
  int _currentBytes = 0;
  int _bytesInWindow = 0;
  int _secondsLeft = 0;
  int _serverChecksumSecondsLeft = 0;

  void start() {
    restart();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void restart() {
    _bytesInWindow = 0;
    _secondsLeft = window.inSeconds;
    _serverChecksumSecondsLeft = 0;
  }

  void recordProgress(String id, String filename, int bytes, int totalBytes) {
    final upload = (id: id, filename: filename);
    final isSameUpload = upload == _current;
    final wasFullySent = isSameUpload && _currentBytes >= totalBytes;
    if (isSameUpload && bytes >= _currentBytes) {
      _bytesInWindow += bytes - _currentBytes;
    }
    _current = upload;
    _currentBytes = bytes;
    if (_bytesInWindow >= _minBytesPerMinute * window.inMinutes) {
      restart();
    }
    if (bytes < totalBytes) {
      _serverChecksumSecondsLeft = 0;
    } else if (!wasFullySent) {
      _serverChecksumSecondsLeft = totalBytes ~/ _serverChecksumBytesPerSecond;
    }
  }

  void recordDeferred() => _serverChecksumSecondsLeft = 0;

  void stop() => _ticker?.cancel();

  void _tick() {
    if (isPaused) {
      return;
    }
    if (_serverChecksumSecondsLeft > 0) {
      _serverChecksumSecondsLeft -= 1;
      return;
    }
    _secondsLeft -= 1;
    if (_secondsLeft <= 0) {
      stop();
      onSlow();
    }
  }
}
