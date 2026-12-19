import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/pages/backup/upload_mode_section.dart';

void main() {
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
  });

  tearDownAll(() async {
    await Store.clear();
    await db.close();
  });

  setUp(() async {
    await Store.clear();
    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(const UploadCapability(protocol: UploadProtocol.immichV4).toJson()),
    );
  });

  Future<void> pumpUploadMode(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                UploadModeSection(),
                Padding(padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4), child: UploadModeStatusLine()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('status line updates immediately when toggling standard uploads', (tester) async {
    await pumpUploadMode(tester);

    final resumableLabel = UploadModeStatusLine.labelFor(RufhUploadMode.resumableV4);
    final standardLabel = UploadModeStatusLine.labelFor(RufhUploadMode.manualStandard);
    expect(find.text(resumableLabel), findsNWidgets(2));

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text(standardLabel), findsNWidgets(2));

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text(resumableLabel), findsNWidgets(2));
  });

  testWidgets('status line updates when upload capability changes', (tester) async {
    await pumpUploadMode(tester);
    expect(find.text(UploadModeStatusLine.labelFor(RufhUploadMode.resumableV4)), findsNWidgets(2));

    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(const UploadCapability(protocol: UploadProtocol.legacy).toJson()),
    );
    await tester.pumpAndSettle();
    expect(find.text(UploadModeStatusLine.labelFor(RufhUploadMode.serverLegacy)), findsNWidgets(2));
  });
}
