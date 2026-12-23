import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/network.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/network.service.dart';
import 'package:mocktail/mocktail.dart';

class _MockNetworkRepository extends Mock implements NetworkRepository {}

class _MockPermissionRepository extends Mock implements DevicePermissionRepository {}

class _MockConnectivityApi extends Mock implements ConnectivityApi {}

void main() {
  late _MockNetworkRepository networkRepository;
  late _MockPermissionRepository permissionRepository;
  late _MockConnectivityApi connectivityApi;

  setUp(() {
    networkRepository = _MockNetworkRepository();
    permissionRepository = _MockPermissionRepository();
    connectivityApi = _MockConnectivityApi();
  });

  group('isOnWifi', () {
    test('returns true when capabilities include wifi', () async {
      when(() => connectivityApi.getCapabilities()).thenAnswer((_) async => [NetworkCapability.wifi]);
      final service = NetworkService(networkRepository, permissionRepository, connectivityApi);

      expect(await service.isOnWifi(), isTrue);
    });

    test('returns false when capabilities only include cellular', () async {
      when(() => connectivityApi.getCapabilities()).thenAnswer((_) async => [NetworkCapability.cellular]);
      final service = NetworkService(networkRepository, permissionRepository, connectivityApi);

      expect(await service.isOnWifi(), isFalse);
    });

    test('returns false when connectivity api is absent', () async {
      final service = NetworkService(networkRepository, permissionRepository);

      expect(await service.isOnWifi(), isFalse);
    });

    test('returns false when connectivity api throws', () async {
      when(() => connectivityApi.getCapabilities()).thenThrow(Exception('platform error'));
      final service = NetworkService(networkRepository, permissionRepository, connectivityApi);

      expect(await service.isOnWifi(), isFalse);
    });
  });
}
