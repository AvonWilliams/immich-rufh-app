# Upgrading from `rufh-v37` to Stock Immich `v4.0` + RUFH client for Immich

This guide moves you from the retired `rufh-v37` fork (server + app on Immich `v3.4.3`) to a stock official
Immich `v4.0+` server with the RUFH client for Immich mobile app. It includes every rollback step you need; the retired
fork's [MIGRATION.md](https://github.com/AvonWilliams/rufh-for-immich/blob/main/rufh/MIGRATION.md) is kept as
background reference.

> [!WARNING]
> **Rule #1 — upgrade your server back to stock Immich `v4.0+` BEFORE installing this v4 app.** RUFH client for
> Immich does not speak `rufh-v37`'s old `/api/upload` protocol. Against a `rufh-v37` server it only shows a warning
> and uses standard uploads.

**Step 1 — Back up first.** Take an independent backup of your database and media library (for example a stopped
`pg_dump` or the fork's backup command, plus a media copy or snapshot), and verify you can restore them. A database
dump does not include media. Immich `v3` → `v4` and PostgreSQL `14` → `19` upgrades are **one-way**: you cannot
roll back a v4 database by swapping the image back. Record the current image tags.

**Step 2 — Check for empty passwords.** Immich v4 rejects empty passwords for users and shared links. While still
on `v3.4.3`, find and fix any before upgrading:

```sql
SELECT id, email FROM "user" WHERE password = '';
SELECT id, "userId", type FROM shared_link WHERE password = '';
```

**Step 3 — Roll back `rufh-v37` to stock Immich `v3.4.3`.** In the folder that holds `docker-compose.yml` (or
`compose.yaml`) and `.env`:

```sh
curl -fsSLO https://github.com/AvonWilliams/rufh-for-immich/releases/download/rufh-v37/rufh-setup.sh
curl -fsSLO https://github.com/AvonWilliams/rufh-for-immich/releases/download/rufh-v37/revert-to-immich.sh
chmod +x rufh-setup.sh revert-to-immich.sh
```

Use these direct download URLs from the archived `rufh-v37` release if you no longer have the scripts locally.
Then follow these rules:

- **Early adopters — check `docker-compose.yml`:** if `immich-server` in your main `docker-compose.yml` still
  points directly at a fork image (from before `docker-compose.override.yml`), switch it back to
  `ghcr.io/immich-app/immich-server:${IMMICH_VERSION:-release}` first, or `downgrade` will refuse.
- **Pin `IMMICH_VERSION=v3.4.3`** in `.env` before running `./rufh-setup.sh downgrade` (`uninstall` is an alias).
  Never target v4 directly with `rufh-setup.sh`.
- **Never run `revert-to-immich.sh` against an Immich v4 database.** It is only for leaving the fork while the
  server is still on v3.4.3.
- **Do not prune Docker images** until your rollback to stock `v3.4.3` is verified. The retired fork image is no
  longer pullable from GHCR; if you ever restore an old RUFH snapshot after pruning images, run
  `./revert-to-immich.sh --yes` and remove `docker-compose.override.yml` to start stock `v3.4.3`.
- **`rufh-partial/` cleanup:** `./rufh-setup.sh purge-partials` deletes partial files safely, but exits early if
  `0` files remain (leaving empty subdirectories behind) — once you confirm `0` files remain, you can remove the
  empty `rufh-partial/` directory tree.
- Verify stock Immich `v3.4.3` starts cleanly and that the `rufh` database schema and `rufh-partial/` folder are
  removed. Skipping the rollback carries `removeStaleUploads=false` into v4 and strands old partial files.

**Step 4 — Upgrade stock Immich `v3.4.3` to stock Immich `v4.0.1` or newer.** Follow Immich's official upgrade guide
(<https://docs.immich.app/install/upgrading>) and the [v4 migration notes](https://immich.app/blog/v4-migration),
using the official `ghcr.io/immich-app/immich-server:v4.0.1` image (or a newer `v4` version) and its matching Redis/Valkey and PostgreSQL
images. Do not keep the old fork image or compose override.

**Step 5 — Install the RUFH client for Immich Android APK.** Download it from
[GitHub Releases](https://github.com/AvonWilliams/immich-rufh-app/releases) and verify it as described in
[INSTALL.md](INSTALL.md). Its package id is now `io.github.avonwilliams.rufh`, changed from
`app.alextran.immich.rufh` used by `rufh-v37` and `rufh-v1`, so it installs side by side with the older app instead
of updating it in place. Sign in again in RUFH client for Immich, confirm your library loads from the server, then
uninstall the older app; disable backup in any other Immich client so two backups do not run at once. If you track
releases with **Obtainium**, switch your tracked repo URL from `AvonWilliams/rufh-for-immich` (retired) to
`AvonWilliams/immich-rufh-app`, keeping **Include prereleases** off.
