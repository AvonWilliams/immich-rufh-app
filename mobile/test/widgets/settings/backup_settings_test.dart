import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/pages/backup/upload_mode_section.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/backup_settings.dart';

import '../../unit/presentation/presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async {
    context = await PresentationContext.create();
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
}
