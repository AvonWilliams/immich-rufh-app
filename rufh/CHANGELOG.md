# Changelog

All notable changes to **RUFH client for Immich** (`AvonWilliams/immich-rufh-app`) are documented here.

This repository keeps official Immich `v4.0.0` `server/` completely unmodified and tracks changes to the mobile
client, release pipeline, and documentation. For history of the retired Immich `v3.4.3` server + app fork, see
[`AvonWilliams/rufh-for-immich`](https://github.com/AvonWilliams/rufh-for-immich).

## [rufh-v2] — 2026-12-20

*Base: official Immich `v4.0.0` (Android build `4000100`, package ID `io.github.avonwilliams.rufh`).*

### Changed
- **Independent Play Store identity & branding:** Switched the Android `applicationId` and iOS bundle identifier
  from `app.alextran.immich.rufh` to `io.github.avonwilliams.rufh` and the display name to
  **RUFH client for Immich** (keeping `app.immich:/oauth-callback` and `immich://` deep-link compatibility with
  stock Immich `v4.0+` servers). Because the package ID changed, this release installs side-by-side with both the
  official Immich app (`app.alextran.immich`) and earlier `rufh-v37` / `rufh-v1` builds — sign in fresh and
  uninstall the older app so two backups do not run at once.
- **New 9-petal icon & wordmark kit:** Replaced the upstream-derived 5-petal icons, wordmarks, and in-app
  feature highlight graphic (`open_in_immich.webp`) across Android (adaptive foreground, Material You monochrome,
  notification, light/dark splashes), iOS, Play Store metadata (`512×512` icon and `1024×500` feature graphic),
  README SVGs, and GitHub Pages with the 9-petal aperture swirl mark and ALL-CAPS `RUFH / CLIENT FOR IMMICH`
  typography, and removed the unreferenced legacy `immich-logo.json` asset.
- **Android permissions hardened for Google Play:** Stripped unused `FOREGROUND_SERVICE_LOCATION`,
  `READ_MEDIA_AUDIO`, and `ACCESS_BACKGROUND_LOCATION` via `tools:node="remove"` in `AndroidManifest.xml`, and
  updated Android **Settings → Networking → Automatic endpoint switching** so foreground Wi-Fi SSID switching
  toggles cleanly without forcing a background-location App Settings redirect loop.
- **In-app support links:** Repointed the startup recovery screen and app-bar dialog Documentation, GitHub, and
  Discord links to RUFH client for Immich's own documentation, issue tracker, and Discord server so fork reports
  do not go to upstream Immich.

### Added
- **Signed Android App Bundle (`.aab`) release pipeline:** Extended `.github/workflows/rufh-release.yml` to build,
  verify (`.github/scripts/rufh-aab-check.sh` with pinned, SHA-256-verified `bundletool` — bundle layout, ABIs,
  16 KB ELF alignment on 64-bit native libs, size/checksum, plus merged-manifest package ID, `versionCode`,
  `targetSdk >= 36`, non-debuggable, and forbidden-permissions checks), SLSA-attest, and attach `.aab` +
  `.sha256` alongside `.apk`.
- **Google Play privacy policy & metadata:** Published `https://avonwilliams.github.io/immich-rufh-app/privacy.html`
  and updated Fastlane Play Store listing metadata (`title.txt`, `short_description.txt`, `full_description.txt`,
  `changelogs/4000100.txt`).
- **Repository documentation & issue templates:** Redesigned `README.md` with light/dark branding and upload
  architecture SVGs, added tailored GitHub Issue Forms (`bug_report.yaml`, `ios_test_report.yaml`), added Obtainium
  setup/migration instructions, and hardened `rufh/UPGRADING-FROM-V37.md`.

### Fixed
- **16 KB ELF page alignment on 64-bit Android Rust native libraries:** Added `-C link-arg=-Wl,-z,max-page-size=16384`
  to `[target.aarch64-linux-android]` and `[target.x86_64-linux-android]` in `native/.cargo/config.toml` so
  `libnative_core_ffi.so` meets Google Play's 16 KB page-size alignment requirement across all bundled 64-bit libraries.
- **Removed unused `location` foreground service type from `GeolocatorLocationService`:** Added
  `tools:remove="android:foregroundServiceType"` on `com.baseflow.geolocator.GeolocatorLocationService` in
  `AndroidManifest.xml` (keeping the service bound while removing the `location` FGS declaration), enforced by
  `rufh_play_permissions_test.dart` and `rufh-aab-check.sh`.

## [rufh-v1] — 2026-12-20

*Base: official Immich `v4.0.0` (Android build `4000099`, initial package ID `app.alextran.immich.rufh`).*

### Added
- **Native `/api/uploads` resumable uploads (IETF draft 11):** Speaks stock Immich `v4.0+`'s resumable upload
  protocol with automatic fallback to standard `POST /api/assets` on Immich `v3.x` servers or when unavailable.
- **Adaptive chunking & recovery:** 85 MiB default chunks (under Cloudflare Tunnel's 100 MiB single-request cap),
  automatic halving on `413 Payload Too Large` down to a 1 MiB floor, 60 s slow-piece shrinking with regrowth after
  4 clean pieces, `HEAD` byte-offset resume after app kills or drops with bounded exponential backoff (~74 s), and
  small-file `104`/connection-drop conventional retry.
- **Reliability & UI controls:** Android WorkManager background resumable uploads, per-SHA-1 in-isolate upload
  serialization, reactive **Upload Mode** status line, manual **"Use standard uploads"** toggle in Backup Options,
  Immich `v3.x` warning banner, iOS `mobile-app` metadata preservation (`PUT /api/assets/:id/metadata`), scrubbed
  error diagnostics, and strict server upload-ID validation.
- **Supply chain & release verification:** Signed Android APK with `.sha256` sidecar, `.github/scripts/rufh-apk-check.sh`
  release gate, SHA-pinned workflows with CI `server/` untouched enforcement, and GitHub SLSA build provenance
  attestations.
- **Experimental iOS pre-release (`ios-rufh-v1-rc1`):** Unsigned device `.ipa` and Simulator `.zip` with foreground
  resumable uploads (Simulator-tested only; iOS background uploads use standard `/api/assets`).
