<!-- The notes of the iOS pre-release. The iOS build workflow fills in the values in double braces. -->

**RUFH client for Immich (`{{TAG}}`), the iOS app: an experimental pre-release build for testing.**

> [!WARNING]
> This build has **never been installed on a physical iPhone**. It is built and exercised on the iOS Simulator
> only. The device build is unsigned and this is not a finished release. Use it only if you are willing to test
> it and report what happens.

RUFH client for Immich is the unofficial mobile app for stock Immich `v4.0+` servers. It is based on the official Immich
`v4.0.0` mobile app and uses the stock server's native `/api/uploads` resumable upload protocol. It is not
affiliated with, endorsed by, or supported by the Immich project.

## The two files

- **Device build (unsigned, untested on a physical iPhone):** `{{IPA}}` (SHA-256 `{{IPA_SHA256}}`, also in
  `{{IPA}}.sha256`). The `.ipa` is unsigned. Sign it with your own Apple developer account, or sideload it with
  your own Apple ID using a tool such as AltStore, SideStore or Sideloadly. With a free Apple ID the app has to
  be re-signed every 7 days, and the widget and share extensions may have to be removed before it will sign.
- **Simulator build:** `{{SIMULATOR}}` (SHA-256 `{{SIMULATOR_SHA256}}`, also in `{{SIMULATOR}}.sha256`). For a
  Mac with Xcode. Unzip it, then install the application it contains with
  `xcrun simctl install booted <path to the .app>`. It is a debug build, because Flutter builds Simulator
  applications in debug mode only.

Both files were built from commit `{{COMMIT}}` ([the run]({{RUN_URL}})). Verify a downloaded file against its
sidecar checksum on macOS before installing:

```sh
shasum -a 256 -c <downloaded-file>.sha256
```

On Linux, use `sha256sum -c <downloaded-file>.sha256`. To check the GitHub build provenance attestation on public
repositories (GitHub CLI 2.81 or newer):

```sh
gh attestation verify {{IPA}} --repo AvonWilliams/immich-rufh-app
gh attestation verify {{SIMULATOR}} --repo AvonWilliams/immich-rufh-app
```

## What it does

The app installs beside the official Immich app, with its own name (`RUFH client for Immich`), bundle id
(`io.github.avonwilliams.rufh`) and its own data. It needs iOS 15 or later (the home-screen widget needs iOS 17,
and the share extension iOS 16).

Against a stock Immich `v4.0+` server, foreground uploads use native resumable uploads through `/api/uploads`.
Against an Immich `v3.x` server the app shows a warning and falls back to standard single-request uploads.

## Known limits

- It has been tested in the iPhone Simulator only, never on a physical iPhone.
- Background uploads use standard uploads and are not resumable. Behind a Cloudflare tunnel they also cannot
  send a file larger than Cloudflare's 100 MiB request limit, so large videos upload only while the app is
  open.
- Photos whose originals first have to download from iCloud Photos are untested.
- The device build is unsigned and CI has never run it on real hardware, so early testers are the first to
  exercise it.

## Reporting problems

Report problems in [GitHub Issues](https://github.com/AvonWilliams/immich-rufh-app/issues). Say which of the
two files you installed, whether it was a physical iPhone or the Simulator, and what happened. Security problems
go through [SECURITY.md](https://github.com/AvonWilliams/immich-rufh-app/blob/{{TAG}}/SECURITY.md), not a
public issue.

Help: the [Discord server](https://discord.gg/Wk5yu89vD2).
