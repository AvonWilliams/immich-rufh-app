final _rejectedCharacters = RegExp(r'[\\/:<>"|?*\x00-\x1F\x7F]');
final _trailingDotsAndSpaces = RegExp(r'[. ]+$');
final _reservedDeviceName = RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$', caseSensitive: false);

String toDownloadFilename(String name, {required String fallback}) {
  final hasUsableName = name.replaceAll(_rejectedCharacters, '').replaceFirst(_trailingDotsAndSpaces, '').isNotEmpty;
  if (!hasUsableName) {
    return fallback;
  }

  final filename = name.replaceAll(_rejectedCharacters, '_').replaceFirst(_trailingDotsAndSpaces, '');
  return _reservedDeviceName.hasMatch(filename) ? '_$filename' : filename;
}
