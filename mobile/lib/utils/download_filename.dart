final _rejectedCharacters = RegExp(r'[\\/:<>"|?*\x00-\x1F\x7F]');
final _blankEdges = RegExp(r'^[\s\x85]+|[.\s\x85]+$');
final _onlyUnderscoresAndDots = RegExp(r'^[_.]*$');
final _reservedDeviceName = RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$', caseSensitive: false);

String toDownloadFilename(String name, {required String fallback}) {
  final filename = name.replaceAll(_rejectedCharacters, '_').replaceAll(_blankEdges, '');
  if (_onlyUnderscoresAndDots.hasMatch(filename)) {
    return fallback;
  }

  return _reservedDeviceName.hasMatch(filename) ? '_$filename' : filename;
}
