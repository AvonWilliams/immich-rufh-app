import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/models/server_info/server_info.model.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/server_update_notification.dart';

import '../../service.mocks.dart';
import '../../unit/presentation/presentation_context.dart';

class _StubServerInfoNotifier extends ServerInfoNotifier {
  _StubServerInfoNotifier(VersionStatus status) : super(MockServerInfoService()) {
    state = state.copyWith(versionStatus: status);
  }
}

void main() {
  const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');
  late PresentationContext context;
  late List<String> launchedUrls;

  setUp(() async {
    context = await PresentationContext.create();
    launchedUrls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(urlLauncherChannel, (
      call,
    ) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final url = args?['url'] as String?;
      if (url != null) {
        launchedUrls.add(url);
      }
      return true;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      urlLauncherChannel,
      null,
    );
    await context.dispose();
  });

  Future<void> pumpBanner(WidgetTester tester, VersionStatus status) async {
    await tester.pumpTestWidget(
      context,
      const ServerUpdateNotification(),
      overrides: [serverInfoProvider.overrideWith((ref) => _StubServerInfoNotifier(status))],
    );
  }

  testWidgets('clientOutOfDate shows Update button pointing to RUFH releases', (tester) async {
    await pumpBanner(tester, VersionStatus.clientOutOfDate);

    final button = find.byType(TextButton);
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(launchedUrls, ['https://github.com/AvonWilliams/immich-rufh-app/releases/latest']);
  });

  testWidgets('serverOutOfDate shows View button pointing to upstream Immich releases', (tester) async {
    await pumpBanner(tester, VersionStatus.serverOutOfDate);

    final button = find.byType(TextButton);
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(launchedUrls, [kImmichLatestRelease]);
  });

  testWidgets('error status shows no action button', (tester) async {
    await pumpBanner(tester, VersionStatus.error);
    expect(find.byType(TextButton), findsNothing);
  });
}
