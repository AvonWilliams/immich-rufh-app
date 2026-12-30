# Changelog

All notable changes to **RUFH client for Immich** (`AvonWilliams/immich-rufh-app`) are documented here.

This repository keeps official Immich `v4.0.1` `server/` completely unmodified and tracks changes to the mobile
client, release pipeline, and documentation. For history of the retired Immich `v3.4.3` server + app fork, see
[`AvonWilliams/rufh-for-immich`](https://github.com/AvonWilliams/rufh-for-immich).

## Unreleased (next release: 4.0.1-5)

*Base: official Immich `v4.0.1` (package ID `io.github.avonwilliams.rufh`). Changes are since `rufh-v4`. The pre-releases
are `4.0.1-rc10` (Android build `4000206`) and `4.0.1-rc11` (`4000207`). No new Android permissions.*

### Changed
- **New version numbers (new in `4.0.1-rc10`):** A release is now named after the version the app reports: the Immich
  version it is based on, a dash and our own release number. The release after `rufh-v4` is `4.0.1-5`, and `4.0.1-rc10`
  follows `rufh-rc9`. Android builds of `rufh-v4` and earlier only reported the Immich version, so update checkers such as
  Obtainium could not tell whether the app was up to date.
- **Upload mode text (new in `4.0.1-rc11`):** The **Upload mode** section of the backup options can now be translated. It
  is still only available in English.

### Fixed
- **Backup waiting for all photos to be checked (new in `4.0.1-rc11`):** Before the app can back up a photo, it has to
  read it once. When you opened the app, backup only started after this was done for every new photo, so with a large
  library and short visits nothing was uploaded. Backup now starts at once with the photos that are ready, and again when
  the rest have been checked. The official app does this too; our app had changed it.
- **Home screen widget (new in `4.0.1-rc11`, Android):** Removing a widget crashed the app and left its background job
  running. Jobs left by widgets you removed earlier now stop by themselves. The widget also sends your custom connection
  headers when it loads a photo. The official app has the same problems.
- **Backup skipped while the notification shade is open (new in `4.0.1-rc11`):** If the app was not fully in front at the
  moment it finished syncing, new photos were not checked or backed up until you opened the app again. On an iPhone, the
  backup now starts as soon as the app is in front again. The official app has the same problem.
- **Moving many photos to the trash (new in `4.0.1-rc11`, Android):** If the app has to move more than 2,000 photos to the
  phone's trash at once, Android 16 refuses, and that stopped every later sync. The app now moves them in groups of 2,000.
  The official app has the same problem.
- **Last row of photos (new in `4.0.1-rc11`):** The panel that opens when you select photos covered the last row of the
  timeline. The official app has the same problem.
- **Temporary copy deleted during an upload (new in `4.0.1-rc11`):** If the phone deleted the app's temporary copy of a
  file in the middle of a resumable upload, the upload failed. The app now makes a new copy and carries on.
- **File sent twice (new in `4.0.1-rc11`):** If the app had an outdated checksum for a file and the server had already
  dropped its unfinished upload, the whole file was sent twice. It is now sent once.
- **iPhone: a stalled iCloud download holding up the backup (new in `4.0.1-rc10`):** Before a backup, the app reads each
  photo, up to 32 at a time, and iCloud first has to download the ones that are not on the phone. If one of those downloads
  stopped, the app waited for it forever, and the rest of the backup waited too. After about a minute without any
  progress in the group, it now skips the photos that are stuck, carries on with the rest, and tries the skipped ones
  again next time. Downloads that are slow but still moving are not cut off. A download that stops later,
  during the upload itself, still has no time limit, as in the official app. Android is not affected.

## [rufh-v4] — 2026-12-28

*Base: official Immich `v4.0.1` (Android build `4000205`, package ID `io.github.avonwilliams.rufh`). Changes are since
`rufh-v3`. The app code is the same as in the pre-release `rufh-rc9` (build `4000204`). The earlier pre-releases were
`rufh-rc5` (`4000200`), `rufh-rc6` (`4000201`), `rufh-rc7` (`4000202`) and `rufh-rc8` (`4000203`). No new Android
permissions.*

### Added
- **Choose how long a background backup keeps trying:** The backup options have a new slider, **Keep trying on a slow
  connection**: 2 (the default), 5, 10 or 20 minutes. It is for Android and resumable uploads only.

### Changed
- **Based on Immich `v4.0.1`:** Brings in the official app fixes. The **backup delay** setting now reaches Android's
  background worker, the login page no longer shows a version warning when the server's version cannot be read, and
  native image colour handling is corrected.
- **Smaller downloads:** Releases now have an APK for each processor type (`arm64-v8a`, `armeabi-v7a` and `x86_64`), each
  less than half the size of the single APK. The `universal` APK that works on every supported phone is still there. All
  of them have the same build number, so you can switch from one to another.

### Security
- **Local address only on your own Wi-Fi:** In `rufh-v3`, Automatic URL switching tried the saved local address on any
  Wi-Fi when Android hid the Wi-Fi name, which it always does in the background. That sent your login to whatever
  answered at that address, readable by others if the address starts with `http://`. The app now uses the local address
  only when it can see that you are on the saved Wi-Fi, as the official app does. On Android this needs the location
  permission and the app open; otherwise the app uses your external address. The location prompt now says what skipping it
  means.

### Fixed
- **Background backups leaking memory:** Each background backup run left its database connections and
  download storage open, keeping a copy of the background engine alive until the app was closed. In testing, every run
  raised the app's reserved memory by about 4 GB (most of it unused) and its real memory by 50–60 MB. A background run
  now closes all three database connections and the download storage when it finishes.
- **Background backup notification staying on:** On a very slow or broken connection, a background backup could keep
  running, with its notification, for up to 20 minutes, even with the app open. It now ends after 2 minutes (adjustable)
  in which less than 4 MB is sent and no file finishes or fails, and tries again later from where it stopped. If the
  server stops answering, large files that fail one after another can still keep it running for up to 20 minutes. Opening
  the app stops it straight away instead of waiting for the server to answer. Standard uploads keep the 20 minutes,
  because they cannot be resumed.
- **Broken upload database:** If the app cannot read its own record of unfinished uploads, it now uses standard uploads
  instead of stopping the whole backup.
- **Stop button in the upload notification:** Pressing **Stop** could now and then open the app and leave the upload
  running, because Android ignores a press while the notification is being redrawn. The notification no longer
  shows a file count or percentage, so it is not redrawn during an upload. It disappears when the upload ends. Progress
  is still shown in the app.
- **Documentation:** The install guide and store text said uploads resume after clearing the app's data. They resume after
  clearing the app's cache; clearing its data starts the upload again.

### Fixed during the pre-releases
These problems were in some of the pre-releases, not in `rufh-v3`. The version that fixed each one is in brackets.
- **Large videos in a background backup (`rufh-rc9`):** The slow connection limit also counted the time the app needs
  to read a file before sending it, and the time the server needs to check it afterwards. A video of several GB could run
  into the limit every time and never be backed up in the background. The limit now waits while the app reads a file, and
  leaves the server time to check a large one.
- **Standard uploads cut off by the slow connection limit (`rufh-rc9`):** When the app sends a file as a standard
  upload to a server with resumable uploads, for example because the file is too large or too small for them, the limit
  no longer ends that upload. It still applies when the app only tries a standard upload because the connection failed.
- **Leaving the app while it starts (`rufh-rc9`):** If you left the app while its first screen was loading, background
  backups could stay blocked until you opened the app again. As in the official app, this can still happen if you leave
  within a fraction of a second, before the app has loaded.
- **File names that start with a space (`rufh-rc9`):** Photos with such names could not be downloaded or shared. The
  saved or shared file no longer starts with the space. The photo on the server keeps its name.
- **File names that broke background backup and downloads (`rufh-rc8`):** `rufh-rc7` moved to a newer version of the
  download library, which refuses names with `: ? * " < > |` or control characters, a dot or space at the end, or a name
  Windows reserves, such as `con.jpg`. Photos with such names could not be downloaded or shared, and an old download
  record with such a name stopped every background backup. The app now replaces those characters with `_` in the saved or
  shared file, and removes a download record it cannot read instead of failing. The photo on the server keeps its name.

## [rufh-v3] — 2026-12-23

*Base: official Immich `v4.0.0` (Android build `4000102`, package ID `io.github.avonwilliams.rufh`). Changes are since
`rufh-v2`. The app code is the same as in the pre-release `rufh-rc3` (build `4000101`). No new Android permissions.*

### Added
- **Uploads keep going in the background (Android):** Pressing Home or locking the screen during an upload no longer
  stops it. A notification shows how many files are done, the overall percentage and a **Stop** button. Stop keeps the
  partial uploads, so the next upload resumes them. If the connection becomes metered, backup items that need Wi-Fi
  stop and wait. Returning to the app lets a running backup finish instead of restarting it. The backup that follows a
  background upload respects the **only while charging** setting. With battery use set to **Restricted**, Android does
  not allow this, so a backup stops when the app is left and resumes later, as before.
- **Automatic mid-upload endpoint failover:** When Automatic URL switching is on and a resumable upload hits a dropped
  connection, a stalled append, or a `502`/`504`/`520`–`530` gateway error, the app checks the server address again
  (once per step: create, `HEAD`, append, complete), switches to one that works, resumes the same upload from the
  server's byte offset, and limits the chunk size to the new endpoint's `maxAppendSize`. Moving between Wi-Fi and mobile
  data, or a tunnel dropping out, no longer fails the whole file.

### Changed
- **Less memory during uploads:** Files are read only as fast as the network takes them. Before, up to a whole 85 MiB
  chunk per upload could wait in memory. In one emulator run each, starting a 60 MB upload raised the app's memory by
  about 13 MiB instead of 64 MiB.
- **Lighter hashing before uploads:** The checksum of a new or resumed file is worked out in a separate isolate instead
  of the one that draws the screen.
- **Faster timeline grouping:** Grouping photos by day or month reads the stored dates directly instead of creating a
  date formatter for every group.
- **Fewer progress updates:** Upload progress is reported at most ten times a second per file. The first and last
  updates always show.
- **Local address without location permission:** When Android cannot read the Wi-Fi name, Automatic URL switching now
  tries the saved local endpoint whenever the device is on Wi-Fi instead of silently using the external address.
- **Optional location prompt (Android):** The **Location permission** dialog shown when turning on Automatic URL
  switching has a **Skip** button next to **Grant permission**. iOS behaviour is unchanged.
- **App-update banner:** When the server is a minor or major version ahead of the app, the banner's **Update** button
  opens the RUFH GitHub Releases page.
- **Upload mode settings in both places:** The Upload mode status line and **Use standard uploads** toggle now
  appear in both **Settings → Backup** and **Backup → options**.
- **Development checks:** `.github/scripts/rufh-apk-check.sh` now enforces the same forbidden-permission and
  `location` foreground-service checks as `rufh-aab-check.sh`, and a test fails when a widget's `ref` is used after an
  `await` without a `mounted` check.

### Fixed
- **Old progress after closing the upload sheet:** Closing the sheet during a manual upload could leave old progress on
  the thumbnail and show **Error occurred** after the upload had ended.
- **Files shared twice:** A file that appears twice in one share is now uploaded once.

### Removed
- **Unreachable legacy `rufh-v37` main-database repair hook:** Deleted the repair code, its call from `DataController`, and
  its test.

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
