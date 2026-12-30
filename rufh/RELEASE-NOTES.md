<!-- The notes of the next release. The release workflow fills in the values in double braces. -->

**RUFH client for Immich `{{TAG}}`: the unofficial mobile app for stock Immich v4 servers.**
It is not affiliated with, endorsed by, or supported by the Immich project.

> **This is a pre-release of `4.0.1-5`, for testing.** The stable version is still
> [`rufh-v4`](https://github.com/AvonWilliams/immich-rufh-app/releases/tag/rufh-v4). It installs over `rufh-v4`, `rufh-v3`
> and the earlier pre-releases (`rufh-rc5` to `rufh-rc9` and `4.0.1-rc10`) and keeps your sign-in and settings. To go back
> to `rufh-v4` you have to uninstall first and sign in again.

**Which file do I need?** Most phones need `{{BASE}}-arm64-v8a.apk`. If you are not sure, take
`{{BASE}}-universal.apk`: it is bigger, but it works on every supported Android phone.

*Click or tap a heading below to expand it.*

<details>
<summary><b>What's new since rufh-v4</b></summary>

- **Backup starts as soon as you open the app.** It used to wait until the app had checked every new photo. With a large
  library and short visits, nothing was uploaded.
- **Removing a home screen widget no longer crashes the app.** Widgets also work with custom connection headers now.
- **Opening the notification shade no longer makes the app skip a backup.** This could happen while the app was syncing.
- **Moving more than 2,000 photos to the phone's trash at once works on Android 16.** Android refused it, and that stopped
  every later sync.
- **The last row of photos is no longer hidden** behind the panel that opens when you select photos.
- **More reliable resumable uploads.** An upload carries on if the phone deletes the app's temporary copy of the file, and
  a file is no longer sent twice when the app's checksum for it is outdated.
- **The release name is now the app's version number.** This release is `{{TAG}}`, and the app shows the same version: the
  Immich version it is based on, a dash and our own release number. Update checkers such as Obtainium can now tell whether
  you have the latest version. This change was already in `4.0.1-rc10`.

This version also has a fix for the iPhone app, which is released separately: one iCloud download that stops no longer holds
up the whole backup.

There are no new Android permissions. The full list is in the
[changelog](https://github.com/AvonWilliams/immich-rufh-app/blob/{{TAG}}/rufh/CHANGELOG.md).

</details>

<details>
<summary><b>All downloads, sizes and checksums</b></summary>

They are all the same app, and you can switch between them without losing anything.

| Android app | For | Size | SHA-256 |
| --- | --- | --- | --- |
| `{{BASE}}-arm64-v8a.apk` | Nearly all phones from recent years | about 75 MB | `{{ARM64_SHA256}}` |
| `{{BASE}}-universal.apk` | Not sure? This works on all of them | about 195 MB | `{{UNIVERSAL_SHA256}}` |
| `{{BASE}}-armeabi-v7a.apk` | Older 32-bit phones | about 67 MB | `{{ARM32_SHA256}}` |
| `{{BASE}}-x86_64.apk` | Emulators and some Chromebooks | about 80 MB | `{{X86_64_SHA256}}` |

Each file has a matching `.sha256` file. Everything is built from commit `{{COMMIT}}`.

- **Android App Bundle (Play Store):** `{{BASE}}.aab` (SHA-256 `{{AAB_SHA256}}`). This `.aab` is the bundle for Google Play, not a file to install directly on a phone.
- **Server:** none. This repository does not ship a server image, server patches or database changes.

</details>

<details>
<summary><b>Installing or upgrading</b></summary>

Download one of the APKs from this release and install it on Android. Its package id is `io.github.avonwilliams.rufh`,
separate from the official Immich app (`app.alextran.immich`) and older RUFH Android builds
(`app.alextran.immich.rufh`, such as `rufh-v37` and `rufh-v1`). Disable or archive the official Immich app while
RUFH client for Immich is installed to prevent duplicate backups and OAuth/deep-link conflicts. If you are migrating
from `rufh-v37` or `rufh-v1`, sign in again in RUFH client for Immich, confirm your library loads and re-select your
local backup albums, then sign out of and uninstall the older app. It needs a stock Immich `v4.0+` server for
resumable uploads; against an Immich `v3.x` server it warns and falls back to standard uploads.

If you are coming from the retired RUFH v37 server fork (Immich `v3.4.3`), follow the upgrade guide first:
[Upgrading from rufh-v37](https://github.com/AvonWilliams/immich-rufh-app/blob/main/rufh/UPGRADING-FROM-V37.md).
If you track releases with Obtainium, switch your tracked repo URL from `AvonWilliams/rufh-for-immich` to
`AvonWilliams/immich-rufh-app` (with prereleases off). Never run the old revert script against an Immich v4 database.

</details>

<details>
<summary><b>Verify your download</b></summary>

These commands use the `arm64-v8a` APK; put in the name of the file you downloaded. Check the SHA-256 checksum on Linux:

```sh
sha256sum -c {{BASE}}-arm64-v8a.apk.sha256
```

On macOS:

```sh
shasum -a 256 -c {{BASE}}-arm64-v8a.apk.sha256
```

Check that the signing certificate is the fork's release key (in the Android SDK build-tools):

```sh
apksigner verify --print-certs {{BASE}}-arm64-v8a.apk | grep SHA-256
```

The expected certificate SHA-256 fingerprint (the 64 hex digits after any prefix) is
`4B0475FF85A383E6F5F339E5BB9B5D67480F763D22527FA4531FCE381AADEB82`.

Verify the release assets and the build provenance attestation with GitHub CLI 2.81 or newer (attestations are
available for public repositories):

```sh
gh release verify {{TAG}} -R AvonWilliams/immich-rufh-app
gh attestation verify {{BASE}}-arm64-v8a.apk --repo AvonWilliams/immich-rufh-app
```

</details>

<details>
<summary><b>How this release was tested</b></summary>

The release gate ran on this commit ([the run]({{RUN_URL}})): Flutter analyze, the Dart format check, the mobile unit
tests, workflow hygiene, the signed release builds, and checks of every APK and the AAB (package, version code, signing
certificate, processor types, native libraries, size, checksum and permissions).

A test build with the same app code was tried on an Android 14 emulator against a stock Immich v4 server: updating from
`4.0.1-rc10` without signing in again, adding and removing both widgets, a backup with 3,000 new photos to check,
opening the notification shade meanwhile, selecting photos in the last row, a manual upload and the upload mode setting.
This pre-release itself has not been tried on a phone or emulator. `rufh-rc5` and `rufh-rc9` have been used on a physical
phone.

Not tried on a device: moving more than 2,000 photos to the trash on Android 16, a temporary copy that is deleted during an
upload, a file with an outdated checksum, and a widget with custom connection headers. The first three are covered by
automated tests.

Earlier test builds were also tried on an Android 14 emulator against a stock Immich `v4.0.0` server: updating from `rufh-v3`
without signing in again, the main screens, a 180 MB video sent in several pieces, uploading after pressing Home and with
the screen locked, Stop and resume, a 20-second network cut, background backups on very slow connections, resuming them
afterwards, opening the app while the server cannot be reached, the app's memory over several background backups,
downloads of photos with unusual names, and leaving the app about a second after opening it.

Covered by automated tests only: the local address fix, the damaged upload record fix, and sharing photos with unusual
names. The fix for very large videos was tested with a 3 GB file outside the app, not with a complete upload to a server.

</details>

<details>
<summary><b>Limits on background uploads</b></summary>

If you set the app's battery use to **Restricted**, Android does not allow background uploads, so a backup stops when you
leave the app and resumes later. Android 15 and newer also limit this kind of background work to six hours in any 24.
When the limit is reached, the upload stops; opening the app resets the limit, and the next upload resumes where it
stopped.

As in the official Immich app, the Wi-Fi setting is checked when a backup starts. If Wi-Fi drops while the app is open or
during a scheduled backup, that backup can carry on over mobile data. If you pressed Home during a backup, items that need
Wi-Fi stop and wait.

</details>

<details>
<summary><b>Privacy, security and help</b></summary>

The app has no analytics or telemetry and does not send data anywhere except the Immich server you configure.
Report security problems privately as described in
[SECURITY.md](https://github.com/AvonWilliams/immich-rufh-app/blob/{{TAG}}/SECURITY.md). Do not report stock
Immich server bugs in this repository; use [immich-app/immich](https://github.com/immich-app/immich/issues).

Help: the [Discord server](https://discord.gg/Wk5yu89vD2), or
[an issue](https://github.com/AvonWilliams/immich-rufh-app/issues).

</details>
