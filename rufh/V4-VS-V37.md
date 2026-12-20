# Stock Immich `v4.0` vs the Retired `rufh-v37`

A plain-English comparison of stock official Immich `v4.0` (used with RUFH client for Immich) and the retired
`rufh-v37` server + app fork (based on Immich `v3.4.3`).

## Strengths of stock Immich `v4.0`

Where official Immich `v4.0` is better than `rufh-v37`:

- **No 5-upload wall or database-pool starvation.** Stock v4 uses Redis/Valkey locking per upload, removing
  `rufh-v37`'s 5-concurrent-upload cap and its held PostgreSQL connections.
- **Standard upstream packaging and upgrades.** Official multi-arch (including ARM64) Docker images and normal
  Immich upgrade paths — no custom server image, no custom `rufh` schema and no rollback scripts to maintain.
- **Better HTTP standards conformance.** RFC 9651 Display Strings, `411`, `415`, `GET` status, and support for
  the final resumable-upload RFC.
- **Simpler server completion.** Single atomic SQL completion and direct staging in the upload folder, with no
  cross-filesystem copy penalty.
- **Shared-link fix.** Stock v4 does not have `rufh-v37`'s shared-link duplicate-linking bug.

## Missing `rufh-v37` features on stock Immich `v4.0`

### 1. Handled for you by the RUFH v4 app (client-side)

| What `rufh-v37` had | What the RUFH v4 app does on stock `v4.0` |
| --- | --- |
| Chunk sizing for proxies | Defaults to **85 MiB** chunks, safely under Cloudflare's 100 MiB request limit. Clamps to the server's advertised `max-append-size` and halves the ceiling on `413 Payload Too Large` (1 MiB floor). |
| Network-drop recovery | Retries status checks with bounded exponential backoff (2, 4, 8, 15, 20, 25 s; up to ~74 s) and resumes from the server's confirmed offset. |
| Handling proxies that mishandle the interim `104` response | For small files (`<= min(85 MiB, maxAppendSize)`), a failed resumable start on `104`/connection drop tries one conventional `POST /api/uploads` without `104`, falling back to `/api/assets` only on `404`/`405` or transport rejection. Larger files do not trigger single-request fallback. |
| Carrying iOS `mobile-app` metadata | Sends `PUT /api/assets/:id/metadata` after upload completion. |
| Duplicate-upload coordination | Serializes uploads per SHA-1 within the active isolate (when the checksum is known) so concurrent duplicates do not race each other. |
| Easy opt-out | Manual **"Use standard uploads"** toggle in Backup Options, plus a visible Upload Mode status line and an Immich v3.x warning banner. |
| Safe diagnostics | Scrubs URLs, hostnames, IP addresses and paths from logged/saved error details and strictly validates server-minted IDs. |

### 2. Server-owned — no longer available on stock `v4.0`

These were features of the `rufh-v37` fork server. They are **not** patched here and cannot be fixed client-side:

| `rufh-v37` server feature | Stock Immich `v4.0` behaviour |
| --- | --- |
| `460` + `/truncate` checksum tail recovery | No tail recovery; on a checksum mismatch the unfinished upload is rejected/deleted and the app cleanly restarts from byte 0. |
| Per-chunk `fsync` of partial files | No per-chunk flush; partial data is flushed only on the final part. |
| Idle expiry from last write (`updatedAt`) | Expiry (default 72 h) counts from upload creation time (`createdAt`), even if the upload is still progressing. |
| Caps on unfinished uploads | No per-user or per-link open-upload caps, and the sidecar `PUT` endpoint has no documented size or quota limits. |
| Atomic quota reservation | Quota is checked from a snapshot and then incremented unconditionally, so concurrent starts can race past the quota. |
| Non-destructive duplicate start | A duplicate `POST` for an unfinished upload opens the file with `flags: 'w'`, truncating the partial file to 0 bytes — a risk across separate devices or a lost-response retry. |
| Server-enforced `max-append-size` | Advertised in `Upload-Limit` but not enforced server-side on resumable appends; the app respects it client-side. |
| `x-rufh-peek` read-only status and Prometheus upload metrics | Not available; `GET`/`HEAD` status aborts an active request, and there are no upload-specific Prometheus metrics. |
| Stable upload API | The stock `/api/uploads` API is marked **Alpha** in Immich `v4.0.0` and may change in a later `4.x` release. |

## Why we chose the stock server plus a custom app

Maintaining a ~16,000-line server fork and custom Docker images to cover these remaining server-side edge cases
is not sustainable for a volunteer project. They are better raised as targeted improvements upstream in Immich.
Keeping the server stock gives users official multi-arch images, normal upstream upgrades and security fixes,
while RUFH client for Immich covers the practical client-side gaps — and can be retired once official Immich mobile
supports resumable uploads.
