import 'dart:async';

class SlowUploadWatch {
  SlowUploadWatch({required this.window, required this.onSlow});

  static const int _minBytesPerMinute = 2 * 1024 * 1024;

  final Duration window;
  final void Function() onSlow;
  Timer? _timer;
  String? _currentId;
  int _currentBytes = 0;
  int _bytesInWindow = 0;

  void restart() {
    _bytesInWindow = 0;
    _timer?.cancel();
    _timer = Timer(window, onSlow);
  }

  void recordProgress(String id, int bytes) {
    final isSameUpload = id == _currentId && bytes >= _currentBytes;
    if (isSameUpload) {
      _bytesInWindow += bytes - _currentBytes;
    }
    _currentId = id;
    _currentBytes = bytes;
    if (_bytesInWindow >= _minBytesPerMinute * window.inMinutes) {
      restart();
    }
  }

  void stop() => _timer?.cancel();
}
