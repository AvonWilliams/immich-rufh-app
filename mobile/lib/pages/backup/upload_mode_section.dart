import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/providers/backup/upload_mode.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_ui/immich_ui.dart';

class UploadModeStatusLine extends ConsumerWidget {
  const UploadModeStatusLine({super.key});

  static String labelFor(RufhUploadMode mode) => switch (mode) {
    RufhUploadMode.resumableV4 => 'Resumable uploads active (Immich v4)',
    RufhUploadMode.manualStandard => 'Standard uploads (manual override enabled)',
    RufhUploadMode.serverLegacy => 'Standard uploads (server does not advertise v4 resumable uploads)',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(uploadModeProvider);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          mode == RufhUploadMode.resumableV4 ? Icons.cloud_done_outlined : Icons.cloud_upload_outlined,
          size: 18,
          color: context.colorScheme.onSurfaceSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            labelFor(mode),
            style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
          ),
        ),
      ],
    );
  }
}

class UploadModeSection extends ConsumerWidget {
  const UploadModeSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final forceStandard =
        ref.watch(forceStandardUploadsProvider).valueOrNull ?? (Store.tryGet(StoreKey.forceStandardUploads) ?? false);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SettingGroupTitle(title: 'Upload mode', icon: Icons.cloud_upload_outlined),
          const Padding(padding: EdgeInsets.only(left: 20, right: 20, bottom: 8), child: UploadModeStatusLine()),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: Text(
              'Use standard uploads',
              style: context.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500, height: 1.5),
            ),
            subtitle: const Text('Turn on to bypass resumable uploads if a server update or reverse proxy has issues'),
            value: forceStandard,
            onChanged: (value) async {
              await Store.put(StoreKey.forceStandardUploads, value);
            },
          ),
        ],
      ),
    );
  }
}

class V3ServerWarningBanner extends ConsumerWidget {
  const V3ServerWarningBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final major = ref.watch(serverInfoProvider.select((info) => info.serverVersion.major));
    if (major <= 0 || major >= 4) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.colorScheme.error.withValues(alpha: 0.12),
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        border: Border.all(color: context.colorScheme.error.withValues(alpha: 0.4), width: 0.75),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_rounded, color: context.colorScheme.error, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'This server is running Immich v3.x. RUFH v4 resumable uploads require Immich v4.0+, so uploads are using standard mode. Upgrade your server to Immich v4.0+ (if migrating from rufh-v37, roll back to stock v3.4.3 first).',
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}
