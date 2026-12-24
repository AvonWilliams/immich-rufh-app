<!-- The notes of the next release. The release workflow fills in the values in double braces. -->

**RUFH client for Immich `{{TAG}}`: the unofficial mobile app for stock Immich v4 servers.**

This is an unofficial app, not affiliated with, endorsed by, or supported by the Immich project. It is based on
the official Immich `v4.0.1` mobile app and speaks the stock server's native `/api/uploads` resumable upload
protocol. The server stays stock official Immich `v4.0+`.

## What is new since `rufh-v2`

- **Uploads keep going in the background (Android).** Press Home or lock the screen and the upload carries on, with
  progress and a **Stop** button in the notification. Stopped uploads resume where they left off.
- **Uploads survive a change of network.** With Automatic URL switching on, an upload that loses its connection
  switches to a server address that works and carries on with the same file.
- **Lighter on the phone.** Uploads use much less memory, and checking files no longer runs on the thread that draws
  the screen. The timeline also groups photos by date faster.
- **Automatic URL switching without location permission.** You can skip the Android location prompt; the app then tries
  your local address whenever you are on Wi-Fi.
- **Upload mode** settings are now in both **Settings → Backup** and **Backup → options**.
- **Fixed:** old progress or **Error occurred** left on a thumbnail after closing the upload sheet, and a file that
  appears twice in one share being uploaded twice.

There are no new Android permissions. The full list is in the
[changelog](https://github.com/AvonWilliams/immich-rufh-app/blob/{{TAG}}/rufh/CHANGELOG.md).

**Good to know:** if you set the app's battery use to **Restricted**, Android does not allow background uploads, so a
backup stops when you leave the app and resumes later. Android 15 and newer also limit this kind of background work to
six hours in any 24. When the limit is reached, the upload stops; opening the app resets the limit, and the next upload
resumes where it stopped.

## What is in this release

**Which file do I need?** Most phones need `arm64-v8a`. If you are not sure, take `universal`: it is bigger, but it works
on every supported Android phone. They are all the same app, and you can switch between them without losing anything.

| Android app | For | Size | SHA-256 |
| --- | --- | --- | --- |
| `{{BASE}}-arm64-v8a.apk` | Nearly all phones from recent years | about 75 MB | `{{ARM64_SHA256}}` |
| `{{BASE}}-universal.apk` | Not sure? This works on all of them | about 195 MB | `{{UNIVERSAL_SHA256}}` |
| `{{BASE}}-armeabi-v7a.apk` | Older 32-bit phones | about 67 MB | `{{ARM32_SHA256}}` |
| `{{BASE}}-x86_64.apk` | Emulators and some Chromebooks | about 80 MB | `{{X86_64_SHA256}}` |

Each file has a matching `.sha256` file. Everything is built from commit `{{COMMIT}}`.

- **Android App Bundle (Play Store):** `{{BASE}}.aab` (SHA-256 `{{AAB_SHA256}}`). This `.aab` is the bundle for Google Play, not a file to install directly on a phone.
- **Server:** none. This repository does not ship a server image, server patches or database changes.

## Installing or upgrading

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

## Verify the download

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

## How it was tested

The release gate ran on this commit ([the run]({{RUN_URL}})): Flutter analyze, the Dart format check, the mobile
unit tests, workflow hygiene, the signed release APK and AAB builds, `.github/scripts/rufh-apk-check.sh` (package,
version code, launcher label, signing certificate, non-debuggable, ABIs, native libraries, size and checksum) and
`.github/scripts/rufh-aab-check.sh` (bundle structure, native libraries, 16 KB ELF alignment, size, checksum, and
`bundletool` merged-manifest verification of package, version code, target SDK, non-debuggable, and stripped
permissions/foreground service types).
A test build with the same app changes was also tried by hand on an Android 14 emulator: background uploads, Stop and
resume, a network cut, and a 180 MB video sent in three chunks. The pre-release `rufh-rc3`, which has the same app code,
was tried on a physical Android phone: a large upload with the screen locked, and a switch between Wi-Fi and mobile
data during an upload.
The server is stock Immich `v4.0.1`; it is not rebuilt or modified here.

## Privacy and reporting

The app has no analytics or telemetry and does not send data anywhere except the Immich server you configure.
Report security problems privately as described in
[SECURITY.md](https://github.com/AvonWilliams/immich-rufh-app/blob/{{TAG}}/SECURITY.md). Do not report stock
Immich server bugs in this repository; use [immich-app/immich](https://github.com/immich-app/immich/issues).

Help: the [Discord server](https://discord.gg/Wk5yu89vD2), or
[an issue](https://github.com/AvonWilliams/immich-rufh-app/issues).
