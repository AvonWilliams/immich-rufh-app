import 'dart:async';

class SlowUploadWatch {
  SlowUploadWatch({required this.onSlow});

  static const Duration window = Duration(minutes: 2);
  static const int minBytesPerWindow = 4 * 1024 * 1024;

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
    if (_bytesInWindow >= minBytesPerWindow) {
      restart();
    }
  }

  void stop() => _timer?.cancel();
}
