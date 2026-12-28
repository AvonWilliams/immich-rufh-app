import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../test_utils/uncleaned_download_name.dart';

void main() {
  List<int> linesOf(String source) => findUncleanedDownloadNames(source).map((use) => use.line).toList();

  group('rejects', () {
    void rejects(String description, List<int> lines, String source) =>
        test(description, () => expect(linesOf(source), lines));

    rejects(
      'the name of a photo as it is',
      [3],
      '''
final task = DownloadTask(
  url: url,
  filename: asset.name,
);
''',
    );

    rejects(
      'a variable, whose origin cannot be seen here',
      [3],
      '''
final task = DownloadTask(
  url: url,
  filename: displayName,
);
''',
    );

    rejects(
      'a cleaned name that was changed afterwards',
      [2],
      '''
final task = new DownloadTask(
  filename: toDownloadFilename(asset.name, fallback: id) + '.',
);
''',
    );

    rejects(
      'a name put together from other text',
      [2],
      r'''
final task = DownloadTask(
  filename: '${asset.name}.jpg',
);
''',
    );

    rejects('a task without a name', [1], 'final task = DownloadTask(url: url);');

    rejects(
      'the other kinds of download',
      [1, 2],
      '''
final parallel = ParallelDownloadTask(filename: asset.name);
final suggested = DownloadTask.fromUri(filename: asset.name);
''',
    );
  });

  group('accepts', () {
    void accepts(String description, String source) => test(description, () => expect(linesOf(source), isEmpty));

    accepts('a name cleaned where the task is created', '''
final task = DownloadTask(
  filename: toDownloadFilename(asset.name, fallback: id),
);
''');

    accepts('a fixed name', "final task = DownloadTask(filename: 'dummy');");

    accepts('names of other things', 'final task = Report(filename: asset.name);');
  });

  test('every download cleans its file name where the task is created', () {
    final uncleaned = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || RegExp(r'\.(g|gr|drift|freezed)\.dart$').hasMatch(file.path)) {
        continue;
      }
      for (final use in findUncleanedDownloadNames(file.readAsStringSync())) {
        uncleaned.add('${file.path}:${use.line}: ${use.source}');
      }
    }

    expect(
      uncleaned,
      isEmpty,
      reason:
          'The downloader refuses or changes some file names, and one saved task with such a name can stop every '
          'background backup. Write `filename: toDownloadFilename(name, fallback: id)` where the task is created. '
          'Cleaning a clean name again does not change it.',
    );
  });
}
