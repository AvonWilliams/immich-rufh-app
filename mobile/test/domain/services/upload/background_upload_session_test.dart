import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/upload/background_upload_session.dart';
import 'package:immich_mobile/platform/upload_session_api.g.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';

class _MockHost extends Mock implements UploadSessionHostApi {}

void main() {
  late _MockHost host;
  late MockForegroundUploadService uploads;
  late MockBackgroundWorkerLockService lock;
  late ValueNotifier<UploadActivity?> activity;
  late List<String> events;
  late BackgroundUploadSession sut;
  late DateTime now;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(UploadSessionNotification(title: '', text: '', stopLabel: '', progressPercent: 0));
  });

  setUp(() {
    host = _MockHost();
    uploads = MockForegroundUploadService();
    lock = MockBackgroundWorkerLockService();
    activity = ValueNotifier((total: 4, finished: 1, progress: 0.3));
    events = [];
    now = DateTime(2026);
    when(() => uploads.activity).thenReturn(activity);
    when(() => host.start(any())).thenAnswer((_) async => true);
    when(() => host.update(any())).thenAnswer((_) async {});
    when(() => host.stop(runSkippedBackup: any(named: 'runSkippedBackup'))).thenAnswer((invocation) async {
      events.add('stop:${invocation.namedArguments[#runSkippedBackup]}');
    });
    when(() => lock.lock()).thenAnswer((_) async {});
    when(() => lock.unlock()).thenAnswer((_) async => events.add('unlock'));
    sut = BackgroundUploadSession(
      host: host,
      uploads: uploads,
      lock: lock,
      onStopRequested: () => events.add('cancel'),
      onFinished: () => events.add('finish'),
      now: () => now,
    );
  });

  test('starts a notification that shows how far the uploads are', () async {
    expect(await sut.begin(), isTrue);

    final shown = verify(() => host.start(captureAny())).captured.single as UploadSessionNotification;
    expect(shown.text, '1 / 4 · 30%');
    expect(shown.progressPercent, 30);
    expect(shown.title, isNotEmpty);
    expect(shown.stopLabel, isNotEmpty);
    expect(events, isEmpty);
  });

  test('keeps the background worker away before the service starts', () async {
    await sut.begin();

    verifyInOrder([() => lock.lock(), () => host.start(any())]);
  });

  test('does not start when nothing is uploading', () async {
    activity.value = null;

    expect(await sut.begin(), isFalse);

    verifyNever(() => host.start(any()));
    verifyNever(() => lock.lock());
  });

  test('reports failure when Android refuses the service', () async {
    when(() => host.start(any())).thenAnswer((_) async => false);
    expect(await sut.begin(), isFalse);

    when(() => host.start(any())).thenThrow(Exception('no channel'));
    expect(await sut.begin(), isFalse);

    activity.value = null;
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test('updates the notification at most once per second', () async {
    await sut.begin();

    activity.value = (total: 4, finished: 1, progress: 0.31);
    now = now.add(const Duration(milliseconds: 1100));
    activity.value = (total: 4, finished: 1, progress: 0.4);
    activity.value = (total: 4, finished: 1, progress: 0.41);

    final shown = verify(() => host.update(captureAny())).captured.cast<UploadSessionNotification>();
    expect(shown.map((n) => n.progressPercent), [40]);
  });

  test('hands over to the background worker once every upload is done', () async {
    await sut.begin();

    activity.value = null;
    await pumpEventQueue();

    expect(events, ['finish', 'unlock', 'stop:true']);
  });

  test('ends at once when the uploads finish while the service is starting', () async {
    final started = Completer<bool>();
    when(() => host.start(any())).thenAnswer((_) => started.future);
    final begin = sut.begin();
    activity.value = null;
    started.complete(true);

    expect(await begin, isTrue);
    await pumpEventQueue();
    expect(events, ['finish', 'unlock', 'stop:true']);
  });

  test('keeps the lock when the app comes back', () async {
    await sut.begin();

    await sut.end();
    activity.value = null;
    await pumpEventQueue();

    expect(events, ['stop:false']);
  });

  test('coming back while the service is starting leaves no service behind', () async {
    final started = Completer<bool>();
    when(() => host.start(any())).thenAnswer((_) => started.future);
    final begin = sut.begin();
    await sut.end();
    started.complete(false);

    expect(await begin, isTrue);
    activity.value = null;
    await pumpEventQueue();
    expect(events, ['stop:false']);
  });

  test('leaving again before the first start is answered still gives a working session', () async {
    final starts = [Completer<bool>(), Completer<bool>()];
    var calls = 0;
    when(() => host.start(any())).thenAnswer((_) => starts[calls++].future);
    final first = sut.begin();
    await sut.end();
    final second = sut.begin();
    starts[0].complete(false);
    await first;
    starts[1].complete(true);
    expect(await second, isTrue);
    events.clear();

    sut.onStopRequested();
    await pumpEventQueue();

    expect(events, ['cancel', 'unlock']);
  });

  test('the stop button cancels the uploads and releases the lock', () async {
    await sut.begin();

    sut.onStopRequested();
    activity.value = null;
    await pumpEventQueue();

    expect(events, ['cancel', 'unlock']);
  });

  test('stops the uploads that need Wi-Fi when the network becomes metered', () async {
    await sut.begin();

    sut.onMeteredChanged(false);
    verifyNever(() => uploads.stopWifiOnlyUploads());

    sut.onMeteredChanged(true);
    verify(() => uploads.stopWifiOnlyUploads()).called(1);
  });

  test('ignores late native events after the app came back', () async {
    await sut.begin();
    await sut.end();
    events.clear();

    sut.onStopRequested();
    sut.onMeteredChanged(true);
    await pumpEventQueue();

    expect(events, isEmpty);
    verifyNever(() => uploads.stopWifiOnlyUploads());
  });
}
