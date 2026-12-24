import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/network.provider.dart';
import 'package:immich_mobile/widgets/settings/networking_settings/networking_settings.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../service.mocks.dart';
import '../../unit/presentation/presentation_context.dart';

class MockAuthNotifier extends Mock implements AuthNotifier {}

void main() {
  late PresentationContext context;
  late MockNetworkService networkService;
  late MockAuthNotifier authNotifier;

  setUp(() async {
    context = await PresentationContext.create();
    networkService = MockNetworkService();
    authNotifier = MockAuthNotifier();
    when(() => authNotifier.getSavedWifiName()).thenReturn(null);
    when(() => authNotifier.getSavedLocalEndpoint()).thenReturn(null);
  });

  tearDown(() async {
    await context.dispose();
  });

  Future<void> pumpNetworkingSettings(WidgetTester tester) async {
    await tester.pumpTestWidget(
      context,
      const NetworkingSettings(),
      overrides: [
        networkProvider.overrideWith((ref) => NetworkNotifier(networkService)),
        authProvider.overrideWith((ref) => authNotifier),
      ],
    );
  }

  testWidgets('toggling automatic endpoint switching on Android skips background location', (tester) async {
    when(() => networkService.getLocationWhenInUserPermission()).thenAnswer((_) async => true);
    await pumpNetworkingSettings(tester);

    await tester.tap(find.byType(SettingsSwitchListTile));
    await tester.pumpAndSettle();

    verify(() => networkService.getLocationWhenInUserPermission()).called(1);
    verifyNever(() => networkService.getLocationAlwaysPermission());
    verifyNever(() => networkService.requestLocationAlwaysPermission());
    verifyNever(() => networkService.openSettings());
    expect(find.text('Background location permission'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android location prompt can be skipped without granting permission', (tester) async {
    when(() => networkService.getLocationWhenInUserPermission()).thenAnswer((_) async => false);
    await pumpNetworkingSettings(tester);

    await tester.tap(find.byType(SettingsSwitchListTile));
    await tester.pumpAndSettle();

    expect(find.text('Location permission'), findsOneWidget);
    expect(find.text('Grant permission'), findsOneWidget);
    expect(find.textContaining('will not switch to your local address'), findsOneWidget);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    expect(find.text('Location permission'), findsNothing);
    verifyNever(() => networkService.requestLocationWhenInUsePermission());
    verifyNever(() => networkService.openSettings());
    expect(tester.widget<SettingsSwitchListTile>(find.byType(SettingsSwitchListTile)).valueNotifier.value, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iOS location prompt does not mention skipping', (tester) async {
    when(() => networkService.getLocationWhenInUserPermission()).thenAnswer((_) async => false);
    when(() => networkService.getLocationAlwaysPermission()).thenAnswer((_) async => true);
    await pumpNetworkingSettings(tester);

    await tester.tap(find.byType(SettingsSwitchListTile));
    await tester.pumpAndSettle();

    expect(find.text('Location permission'), findsOneWidget);
    expect(find.text('Skip'), findsNothing);
    expect(find.textContaining('will not switch to your local address'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('toggling automatic endpoint switching on iOS still asks for background location', (tester) async {
    when(() => networkService.getLocationWhenInUserPermission()).thenAnswer((_) async => true);
    when(() => networkService.getLocationAlwaysPermission()).thenAnswer((_) async => false);
    await pumpNetworkingSettings(tester);

    await tester.tap(find.byType(SettingsSwitchListTile));
    await tester.pumpAndSettle();

    verify(() => networkService.getLocationAlwaysPermission()).called(1);
    expect(find.text('Background location permission'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
