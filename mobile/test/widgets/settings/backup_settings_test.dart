import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/pages/backup/upload_mode_section.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/backup_settings.dart';

import '../../unit/presentation/presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async {
    context = await PresentationContext.create();
    await Store.put(StoreKey.forceStandardUploads, false);
    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(const UploadCapability(protocol: UploadProtocol.immichV4).toJson()),
    );
  });

  tearDown(() async {
    await context.dispose();
  });

  testWidgets('BackupSettings renders UploadModeSection and toggles standard uploads', (tester) async {
    await tester.pumpTestWidget(context, const BackupSettings());

    expect(find.byType(UploadModeSection), findsOneWidget);
    expect(find.text('Use standard uploads'), findsOneWidget);
    expect(find.text(UploadModeStatusLine.labelFor(RufhUploadMode.resumableV4)), findsOneWidget);

    await tester.tap(find.widgetWithText(SwitchListTile, 'Use standard uploads'));
    await tester.pumpAndSettle();

    expect(find.text(UploadModeStatusLine.labelFor(RufhUploadMode.manualStandard)), findsOneWidget);
  });

  group('slow connection slider', () {
    final title = find.textContaining('Keep trying on a slow connection');

    Future<void> pumpOn(WidgetTester tester, TargetPlatform platform, Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view.physicalSize = const Size(2400, 6000);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await tester.pumpTestWidget(context, const BackupSettings());
        expect(find.text('Sync albums'), findsOneWidget);
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    testWidgets('starts at 2 minutes and saves the chosen time', (tester) async {
      await pumpOn(tester, TargetPlatform.android, () async {
        expect(find.text('Keep trying on a slow connection: 2 minutes'), findsOneWidget);

        await tester.drag(find.byType(Slider).last, const Offset(1000, 0));
        await tester.pumpAndSettle();

        expect(find.text('Keep trying on a slow connection: 20 minutes'), findsOneWidget);
        expect(SettingsRepository.instance.appConfig.backup.slowUploadTimeout, 1200);
      });
    });

    testWidgets('is hidden while standard uploads are used', (tester) async {
      await pumpOn(tester, TargetPlatform.android, () async {
        expect(title, findsOneWidget);

        await tester.tap(find.widgetWithText(SwitchListTile, 'Use standard uploads'));
        await tester.pumpAndSettle();

        expect(title, findsNothing);
      });
    });

    testWidgets('is not shown on iOS', (tester) async {
      await pumpOn(tester, TargetPlatform.iOS, () async => expect(title, findsNothing));
    });
  });
}
