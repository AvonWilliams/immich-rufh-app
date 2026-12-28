<!-- The notes of the next release. The release workflow fills in the values in double braces. -->

**RUFH client for Immich `{{TAG}}`: the unofficial mobile app for stock Immich v4 servers.**
It is not affiliated with, endorsed by, or supported by the Immich project.

> **This is a pre-release of `rufh-v4`, for testing.** The stable version is still
> [`rufh-v3`](https://github.com/AvonWilliams/immich-rufh-app/releases/tag/rufh-v3). It installs over `rufh-v3`
> and the earlier pre-releases (`rufh-rc5` to `rufh-rc8`) and keeps your sign-in and settings. To go back to `rufh-v3` you
> have to uninstall first and sign in again.

**Which file do I need?** Most phones need `{{BASE}}-arm64-v8a.apk`. If you are not sure, take
`{{BASE}}-universal.apk`: it is bigger, but it works on every supported Android phone.

*Click or tap a heading below to expand it.*

<details>
<summary><b>What's new since rufh-v3</b></summary>

New in `rufh-rc9`:

- **Very large videos are backed up in the background again.** Since `rufh-rc6`, the limit for slow connections also counted
  the time the app needs to read a file and the server needs to check it. A video of several GB could run into the limit
  every time.
- **The slow connection limit no longer cuts off standard uploads.** The app uses these for files the server doesn't take as
  resumable uploads. They cannot be resumed, so they started again from the beginning each time.
- **Leaving the app while it is starting no longer blocks background backup.** As in the official app, this can still happen
  if you leave within a fraction of a second. Opening the app again puts it right.
- **Photos whose name starts with a space can be downloaded and shared again.**

Already in `rufh-rc8`:

- **Some file names no longer stop background backup.** In `rufh-rc7`, background backup stopped working if you had ever
  downloaded a photo or video whose name contains one of `: ? * " < > |`, such as
  `WhatsApp Image 2020-01-01 at 10:30:12.jpeg`. If that happened to you, install this version and open the app
  once to get it going again.
- **Files with such names can be downloaded and shared again.** The saved or shared copy gets `_` in place of the characters
  that are not allowed. The name on your server does not change.

Already in `rufh-rc7`:

- **Background backups no longer leak memory.** Every background backup run left the app's background engine in memory
  after it finished, until the app was closed. In testing, each run added about 4 GB of reserved memory (most of it
  unused) and around 50 MB of real memory. Each run now closes its databases and download storage when it finishes.

Already in `rufh-rc6`:

- **Background backups no longer hang on a very slow connection.** A background backup could keep running, with its
  notification, for up to 20 minutes while almost nothing got through. It now ends after 2 minutes like that and tries
  again later from where it stopped. Opening the app stops it straight away, even if the server cannot be reached.
- **You can choose how long it keeps trying.** The backup options have a new slider, **Keep trying on a slow connection**,
  with 2, 5, 10 or 20 minutes. It is for resumable uploads only.

Already in `rufh-rc5`:

- **Security: the app only switches to your local address on your own Wi-Fi.** In `rufh-v3`, Automatic URL switching
  could try the local address on any Wi-Fi and send your login with it. Update if you use that setting. On Android,
  switching to the local address now needs the location permission and the app open. Otherwise the app uses your external
  address.
- **Backups no longer stop if the app's record of unfinished uploads is damaged.** They use standard uploads instead.
- **Based on Immich `v4.0.1`.** This brings in the official app's fixes. The **backup delay** setting now reaches Android's
  background worker, the login page no longer shows a version warning when it cannot read the server's version, and
  colours in some images are corrected.
- **Smaller downloads.** There is now an APK for each processor type, less than half the size of the single APK. The
  `universal` APK that works on every supported phone is still there. All of them have the same build number, so you can
  switch from one to another.
- **Stop button in the upload notification.** Pressing it could now and then do nothing or open the app instead, because
  the notification kept being redrawn to update its numbers. It now stays the same for the whole upload and disappears
  when the upload ends. Open the app to see the progress.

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

Test builds were also tried on an Android 14 emulator against a stock Immich `v4.0.0` server. With the changes that are
new in `rufh-rc9`: a standard upload in a background backup on a very slow connection, which `rufh-rc8` stopped after 2
minutes, leaving the app about a second after opening it, and downloading a photo whose name starts with a space. The fix for very
large videos was tested with a 3 GB file outside the app, not with a complete upload to a server. With the changes that
are new in `rufh-rc8`: a background backup and opening the app with a download record that stopped every backup in
`rufh-rc7`, the same with a normal record, and downloading a photo with `:` in its name. Sharing such a photo is covered
by automated tests only. With the changes that are new in `rufh-rc7`: three background backup runs in one process before
and after the fix, watching the app's memory; and in a release build updating an earlier install with the sign-in kept,
background uploads, Stop and resuming from the saved offset, downloading a file, and a second background run. With the
changes that are new in `rufh-rc6`: opening the app while the server cannot be reached, background backups on slow
connections, resuming them afterwards, and the new slider. With an earlier build of this version: updating from
`rufh-v3` without signing in again, the main screens, a 180 MB video sent in several pieces, uploading after pressing
Home and with the screen locked, Stop and resume, and a 20-second network cut. The local address fix and the damaged
upload record fix are covered by automated tests only.

`rufh-rc5` has been used on a physical phone with a `v4.0.1` server. The changes that are new in `rufh-rc6`
to `rufh-rc9` have not been tried on a physical phone yet.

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
