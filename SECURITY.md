# Security policy

## What this repository covers

RUFH client for Immich is the unofficial **mobile app** fork in this repository: the official Immich `v4.0.1`
mobile app adapted to use a stock Immich `v4.0+` server's native `/api/uploads` resumable upload
endpoints.

The server is **stock official Immich**. This repository does not modify `server/`, does not publish
a server image, and does not ship server patches. If a problem is in Immich's server, web app, CLI,
official mobile app, or the upstream `/api/uploads` implementation itself, report it to the Immich
project, not here:

- Immich security policy: <https://github.com/immich-app/immich/security/policy>
- Immich issues: <https://github.com/immich-app/immich/issues>

If you are not sure whether a problem is in RUFH client for Immich or in stock Immich, report it here
and mention whether it also happens in the official Immich `v4.0.1` app.

## Reporting a vulnerability in RUFH client for Immich

Please report vulnerabilities privately through GitHub's private vulnerability reporting:

<https://github.com/AvonWilliams/immich-rufh-app/security/advisories/new>

Do not open a public issue with exploit details, proof-of-concept code, or anything that could put
users at risk before a fix is available. If private reporting is unavailable, contact the
maintainer through the [Discord server](https://discord.gg/Wk5yu89vD2) and ask for a private channel.

Useful details to include:

- The RUFH client for Immich release tag or APK/AAB/iOS file you tested, and the platform (Android or iOS).
- The Immich server version and setup (for example, whether a reverse proxy sits in front of it).
- The steps that reproduce the problem, what an attacker could do, and whether the official Immich
  `v4.0.1` app has the same behaviour.
- Any relevant logs or crash details, with tokens, passwords, server addresses and personal data
  removed.

This is a volunteer-maintained project with no bug bounty. Reports are handled on a best-effort
basis, and a fix and disclosure timeline will be agreed with the reporter.

## Privacy and network traffic

RUFH client for Immich has no analytics, advertising or crash-reporting SDK. It does not send your credentials,
photos, metadata or backups to the fork author or to any third party other than the Immich server
you configure.

The app talks only to the Immich server address you enter. As in the official Immich app, the map
view can load map tiles from the map style URL your server provides (Immich's default is
`tiles.immich.cloud`). The app does not run automatic GitHub update checks; GitHub is contacted
only when you tap a link (such as the server update link or repository/issues link) or download a
release yourself.

Release files are published as drafts that the maintainer publishes by hand, with SHA-256 checksums
and, on public repositories, GitHub build provenance attestations. Verification commands are in the
release notes and in the project README.
