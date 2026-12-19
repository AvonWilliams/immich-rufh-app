import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/domain/services/upload/upload_capability.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/infrastructure/store.provider.dart';

final forceStandardUploadsProvider = StreamProvider.autoDispose<bool>((ref) {
  return ref.watch(storeServiceProvider).watch(StoreKey.forceStandardUploads).map((value) => value ?? false);
});

final uploadCapabilityProvider = StreamProvider.autoDispose<String?>((ref) {
  return ref.watch(storeServiceProvider).watch(StoreKey.uploadCapability);
});

final uploadModeProvider = Provider.autoDispose<RufhUploadMode>((ref) {
  final forcedStandard =
      ref.watch(forceStandardUploadsProvider).valueOrNull ?? (Store.tryGet(StoreKey.forceStandardUploads) ?? false);
  final capability = ref.watch(uploadCapabilityProvider);
  return RufhUploadRouter.modeForCapability(
    forcedStandard: forcedStandard,
    capability: capability.hasValue
        ? UploadCapabilityService.parse(capability.value)
        : UploadCapabilityService().cached(),
  );
});
