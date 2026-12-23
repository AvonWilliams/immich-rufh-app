import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/network.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

final networkServiceProvider = Provider((ref) {
  return NetworkService(
    ref.watch(networkRepositoryProvider),
    ref.watch(permissionRepositoryProvider),
    ref.watch(connectivityApiProvider),
  );
});

class NetworkService {
  final NetworkRepository _repository;
  final DevicePermissionRepository _permissionRepository;
  final ConnectivityApi? _connectivityApi;

  const NetworkService(this._repository, this._permissionRepository, [this._connectivityApi]);

  Future<bool> getLocationWhenInUserPermission() {
    return _permissionRepository.hasLocationWhenInUsePermission();
  }

  Future<bool> requestLocationWhenInUsePermission() {
    return _permissionRepository.requestLocationWhenInUsePermission();
  }

  Future<bool> getLocationAlwaysPermission() {
    return _permissionRepository.hasLocationAlwaysPermission();
  }

  Future<bool> requestLocationAlwaysPermission() {
    return _permissionRepository.requestLocationAlwaysPermission();
  }

  Future<String?> getWifiName() async {
    final canRead = await getLocationWhenInUserPermission();
    if (!canRead) {
      return null;
    }

    return await _repository.getWifiName();
  }

  Future<bool> isOnWifi() async {
    final api = _connectivityApi;
    if (api == null) {
      return false;
    }
    try {
      final capabilities = await api.getCapabilities();
      return capabilities.hasWifi;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openSettings() {
    return _permissionRepository.openSettings();
  }
}
