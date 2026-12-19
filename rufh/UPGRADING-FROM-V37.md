# Upgrading from `rufh-v37` to Stock Immich `v4.0` + RUFH Immich

This guide moves you from the retired `rufh-v37` fork (server + app on Immich `v3.4.3`) to a stock official
Immich `v4.0+` server with the RUFH Immich mobile app. Full rollback-script details live in the retired fork's
guide:
[rufh-for-immich `MIGRATION.md`](https://github.com/AvonWilliams/rufh-for-immich/blob/main/rufh/MIGRATION.md).

> [!WARNING]
> **Rule #1 — upgrade your server back to stock Immich `v4.0+` BEFORE installing this v4 app.** The RUFH v4 app
> does not speak `rufh-v37`'s old `/api/upload` protocol. Against a `rufh-v37` server it only shows a warning and
> uses standard uploads.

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

**Step 3 — Roll back `rufh-v37` to stock Immich `v3.4.3`.** Follow the rollback section of
[`rufh-for-immich` `MIGRATION.md`](https://github.com/AvonWilliams/rufh-for-immich/blob/main/rufh/MIGRATION.md)
with these rules:

- **Pin `IMMICH_VERSION=v3.4.3`** in `.env` before running `rufh-setup.sh downgrade`. Never target v4 directly
  with `rufh-setup.sh`.
- **Never run `revert-to-immich.sh` against an Immich v4 database.** It is only for leaving the fork while the
  server is still on v3.4.3.
- Verify stock Immich `v3.4.3` starts cleanly and that the `rufh` database schema and `rufh-partial/` folder are
  removed. Skipping the rollback carries `removeStaleUploads=false` into v4 and strands old partial files.

**Step 4 — Upgrade stock Immich `v3.4.3` to stock Immich `v4.0.0+`.** Follow Immich's official upgrade guide
(<https://docs.immich.app/install/upgrading>) using the official `ghcr.io/immich-app/immich-server:v4.0.0+` image
and its matching Redis/Valkey and PostgreSQL images. Do not keep the old fork image or compose override.

**Step 5 — Install the RUFH v4 Android APK.** Download it from
[GitHub Releases](https://github.com/AvonWilliams/immich-rufh-app/releases) and verify it as described in
[INSTALL.md](INSTALL.md). On Android it has the same package id (`app.alextran.immich.rufh`) and signing
certificate as the old RUFH Android app, so it upgrades in place and keeps local app data — or you can do a clean
install. If you also keep the official Immich app installed, disable backup in one of them.
