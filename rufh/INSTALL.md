# RUFH client for Immich — Install & User Guide

RUFH client for Immich is an unofficial mobile app for stock, unmodified Immich `v4.0+` servers. It installs beside the
official Immich app and uses the server's native resumable upload endpoints (`/api/uploads`).

See also: [README](../README.md) · [Upgrading from rufh-v37](UPGRADING-FROM-V37.md) · [Immich v4 vs rufh-v37](V4-VS-V37.md) ·
[Security](../SECURITY.md)

## Android installation

- **Where to download:** the APK from [GitHub Releases](https://github.com/AvonWilliams/immich-rufh-app/releases).
  Each release also attaches an Android App Bundle (`.aab`) for the Play Store; Android users installing by hand use
  an `.apk`.
- **Which APK:** starting with `rufh-v4`, each release has four. They are the same app with the same build number, so you
  can switch between them without losing anything.
  - `arm64-v8a`: nearly all phones from recent years.
  - `universal`: works on every supported Android phone, but is more than twice the size. Take this one if you are not
    sure.
  - `armeabi-v7a`: older 32-bit phones.
  - `x86_64`: emulators and some Chromebooks.
- **Requirements:** Android 8.0 or newer (minSdk 26).
- **Separate package id & avoiding conflicts:** package id `io.github.avonwilliams.rufh` with launcher name
  **RUFH client for Immich**. Because it has its own package id, it does not overwrite the official Immich app
  (`app.alextran.immich`) or older RUFH Android builds (`app.alextran.immich.rufh`, such as `rufh-v37` and `rufh-v1`).
  However, **disable or archive the official Immich app while `RUFH client for Immich` is installed** to prevent
  duplicate backups and OAuth/deep-link conflicts (`RUFH client for Immich` intentionally keeps
  `app.immich:/oauth-callback` and `immich://` so OAuth works against stock Immich `v4.0+` servers with no server
  changes). If both apps remain enabled during OAuth sign-in, Android may show an app chooser or route the callback to
  the wrong app.
- **Migrating from an older RUFH Android app (`rufh-v37` or `rufh-v1`):** the package id changed from
  `app.alextran.immich.rufh` to `io.github.avonwilliams.rufh`, so `RUFH client for Immich` installs separately
  instead of updating the old app in place. Your photos, albums and users live on your Immich server, while local
  backup settings (selected albums, network rules) live on your phone — sign in again in `RUFH client for Immich`,
  confirm your library loads, re-select your backup albums, then sign out of and uninstall the older app.

### Obtainium

[Obtainium](https://github.com/ImranR98/Obtainium) can track the APK releases directly:

- Add `https://github.com/AvonWilliams/immich-rufh-app` as a GitHub release source (**Releases**).
- Keep **Include prereleases** off (or filter for `.apk` assets), so the experimental `ios-rufh-*` pre-releases,
  which ship no APK, are not picked up.
- When a release has several APKs, Obtainium picks the one for your phone by itself, as long as **Attempt to filter APKs
  by CPU architecture if possible** is on.
- **Coming from `rufh-v37` in Obtainium?** Update or replace your tracked repo URL from
  `https://github.com/AvonWilliams/rufh-for-immich` (retired) to
  `https://github.com/AvonWilliams/immich-rufh-app` after upgrading your server to stock Immich `v4.0+`.

## Verifying your download

Download the APK and its `.sha256` file from the same release into the same folder. Replace `<apk>` and `<tag>`
with the file name and release tag you downloaded.

1. **Checksum** (Linux):

   ```sh
   sha256sum -c <apk>.sha256
   ```

   On macOS:

   ```sh
   shasum -a 256 -c <apk>.sha256
   ```

2. **Signing certificate** (using `apksigner` from the Android SDK build-tools):

   ```sh
   apksigner verify --print-certs <apk> | grep SHA-256
   ```

   The expected certificate SHA-256 fingerprint (the 64 hex digits after any prefix) is
   `4B0475FF85A383E6F5F339E5BB9B5D67480F763D22527FA4531FCE381AADEB82`.

3. **Release and build provenance** (GitHub CLI 2.81 or newer; attestations are available on public
   repositories):

   ```sh
   gh release verify <tag> -R AvonWilliams/immich-rufh-app
   gh attestation verify <apk> --repo AvonWilliams/immich-rufh-app
   ```

Never install an APK whose checksum or certificate does not match.

## Using the app

### Check the upload mode

Open the **Backup** screen or **Backup Options**:

- **`Resumable uploads active (Immich v4)`** — connected to a stock Immich `v4.0+` server; uploads use
  `/api/uploads`.
- **`Standard uploads (manual override enabled)`** — you turned on the **Use standard uploads** toggle.
- **`Standard uploads (server does not advertise v4 resumable uploads)`** — the server is Immich v3.x or does not
  advertise the resumable endpoints. On an Immich v3.x server the Backup screen shows a warning banner.

### Escape hatch: standard uploads

If a future Immich `4.x` update or a reverse proxy ever breaks the Alpha `/api/uploads` endpoints, go to
**Backup Options → Use standard uploads** to force the conventional single-request `/api/assets` path. The setting
is saved immediately and takes effect for the next upload; turn it off to return to resumable uploads.

### How resume behaves

- **App kill, relaunch or device reboot:** the app stores a small upload reservation locally and, on the next run,
  asks the server for the confirmed byte offset with `HEAD /api/uploads/:id` and continues from there.
- **Clearing the app cache:** the upload carries on from the server's confirmed byte offset (`HEAD`). Clearing the app's
  **data** (storage) is different: it also removes your sign-in and the saved upload, so the file starts again from byte 0.
- **Short network drop:** status checks are retried with bounded exponential backoff (2, 4, 8, 15, 20 and 25
  seconds, up to ~74 seconds total on transient `HEAD` drops), then the upload resumes from the server's offset.
- **Server expiry (`404`):** if the server has forgotten the upload (for example, its expiry cleanup removed it),
  the app discards the stale reservation and starts a clean upload from byte 0.
- **Local file edited:** if the local file's size or checksum changed since the upload started, the app restarts
  from byte 0 with the new size and checksum rather than appending mismatched bytes.

### Broken-proxy `104` fallback

Some proxies mishandle the interim `104` response used at upload start. For small files
(`<= min(85 MiB, maxAppendSize)`), if the resumable start fails with a `104` problem or a connection drop, the app
retries once as a conventional single-request `POST /api/uploads` (without `104`). It falls back to the legacy
`POST /api/assets` endpoint only if that is rejected with `404`/`405` or the transport rejects it. Files above
85 MiB do not trigger the single-request fallback, so they do not waste bandwidth into a Cloudflare `413`.

## Recommended stock Immich `v4.0` server settings

All Immich v4 settings can be set with environment variables named `IMMICH_CONFIG_` plus the config path in upper
snake case.

- **`IMMICH_CONFIG_UPLOAD_MAX_SIZE`** — maximum upload size in bytes (optional). Set a sensible cap for your disk
  and quota.
- **`IMMICH_CONFIG_UPLOAD_MAX_AGE`** — lifetime of an incomplete upload in **seconds** (default `259200` = 72
  hours). v4 cleanup counts from upload **creation time**, not last activity, so raise it if your users upload huge
  files over slow links. Keep nightly cleanup of stale uploads enabled so abandoned partial files are removed.
- **Reverse proxy:** allow request bodies of at least **100 MiB** (for example nginx
  `client_max_body_size 100m;`), disable request buffering if possible (`proxy_request_buffering off;`), and pass
  through `OPTIONS`, `PATCH` (`application/partial-upload`, `Upload-Offset`, `Upload-Complete`) and `HEAD` requests
  on `/api/uploads`. A named Cloudflare tunnel enforces an exact 100 MiB single-request body limit; the app's
  default 85 MiB chunks stay under it.
- **Public upload shared links:** stock Immich `v4.0.0` has no cap on open unfinished uploads or reserved bytes
  per user or shared link, and the resumable sidecar upload endpoint has no size or quota limits. Guest uploads
  through a shared link reserve the link owner's quota until completion or cleanup. Leave **Allow Upload**
  disabled on public shared links unless you trust the audience, keep quotas and `IMMICH_CONFIG_UPLOAD_MAX_SIZE`
  sensible, and monitor server disk usage. Keep Redis/Valkey healthy: v4 uses it for the per-upload lock.

## Experimental iOS pre-release

The iOS build is an **experimental pre-release** and has **never been installed on a physical iPhone**; it is
built and exercised on the iOS Simulator only.

- **Files:** an unsigned device `.ipa` and a Simulator `.zip`, each with a `.sha256` sidecar. Sign the `.ipa`
  with your own Apple developer account or sideload it with a tool such as AltStore, SideStore or Sideloadly. With
  a free Apple ID the app must be re-signed every 7 days, and the widget and share extensions may have to be
  removed before it will sign.
- **Verify:** `shasum -a 256 -c <downloaded-file>.sha256` on macOS (`sha256sum -c` on Linux).
- **Requirements:** iOS 15 or later (home-screen widget needs iOS 17, share extension needs iOS 16). Bundle id
  `io.github.avonwilliams.rufh`, display name **RUFH client for Immich**; installs beside the official app.
- **Limits:** foreground uploads are resumable; background uploads are **not** resumable and still use
  single-request `/api/assets` (so behind a Cloudflare tunnel they cannot send files larger than 100 MiB). Photos
  that must first download from iCloud Photos are untested.
- **Reporting:** say whether you installed the `.ipa` or the Simulator `.zip`, whether it was a physical iPhone or
  the Simulator, and what happened.

## Switching back to the official Immich app later

Once the official Immich mobile app supports resumable uploads through `/api/uploads`, you can leave RUFH client for Immich:

1. Install or update the official Immich app and log in to your server.
2. Let it finish scanning, hashing and syncing your existing assets (so it knows what is already uploaded).
3. Disable backup in `RUFH client for Immich`, sign out inside the app (or revoke its device session in the Immich web
   UI under **Account Settings → Devices**), and uninstall it.
4. Confirm no backup is running in both apps at the same time.

## Reporting issues

- **RUFH client for Immich issues:** open an issue at
  [AvonWilliams/immich-rufh-app/issues](https://github.com/AvonWilliams/immich-rufh-app/issues). Include your
  Immich server version, app version, reverse proxy type (if any), and sanitized logs. Remove tokens, passwords,
  server addresses and personal data from logs before posting.
- **Stock Immich server bugs:** report those to the official Immich project at
  [immich-app/immich/issues](https://github.com/immich-app/immich/issues), not here.
- **Security problems:** report privately as described in [SECURITY.md](../SECURITY.md), not in a public issue.
