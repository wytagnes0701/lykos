# Changelog

This file summarizes changes that matter when building, testing or upgrading Lykos. Build 42 is the first revision in the public Git history. Earlier entries record the development lineage.

## 1.1.0 · Build 42 · Lykos

- Added macOS CI, contribution templates, [privacy guidance](PRIVACY.md) and illustrated examples.
- Added [verify-all.sh](verify-all.sh) for local regression, release and Personal Edition image verification.
- Restored checks for the navigation focus effect, accessible selection and historical localization rows. Added synthetic app inventory, update routing, Startup and disk grouping regressions without private machine captures.
- Documented [development](DEVELOPMENT.md), [architecture](ARCHITECTURE.md), [safety](SAFETY.md) and [future work](ROADMAP.md). No change to the production app or build number.
- Renamed Burrow Next to Lykos while preserving the existing bundle ID, settings and recovery records. See [upgrade instructions](docs/INSTALLATION.md#upgrading-from-burrow-next).
- Added GPU and SSD percentage defaults alongside CPU and RAM. The upper red marker shows upload speed and the lower blue marker shows download speed. Explicit user choices take precedence.
- Prepared a standalone source release with Apache 2.0 terms, third-party notices and a public test suite.

## 1.1 · Build 41 · Personal Edition

- Added a locally signed disk image, first-open instructions, checksum and mounted-image checks.
- Explained the signing requirements for privileged cleanup and fan control.

## 1.1 · Build 40 · Dry-Run

- Added a global preview mode with isolated preferences, a visible banner and exportable JSON reports.
- Separated the banner from navigation and unified the in-app wolf artwork.

## 1.1 · Build 39 · Burrow Next

- Added compatibility with existing cleanup exclusions and reinforced confirmation for irreversible actions.
- Separated scanning projections, process evidence and result views. Updated navigation focus and menu artwork.
- Added timed Awake mode switching, low-battery handling, supervised fan recovery and a fallback for stalled speed-test processes.
