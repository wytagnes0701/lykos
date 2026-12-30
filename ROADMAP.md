# Roadmap

These proposals have no scheduled release dates. The [changelog](CHANGELOG.md) lists completed work.

## 1. Extend reproducible testing

- Exercise [the automated gate](verify-all.sh) on clean Apple silicon systems running the minimum supported macOS and a newer version. Record OS and Xcode versions alongside pass counts without user paths.
- Add synthetic examples for inaccessible directories and interrupted sizing. Verify that incomplete results remain identifiable and that no protected row becomes eligible for deletion.
- Extend menu rendering checks to the longest transfer labels and constrained widths. Verify that upload and download remain distinguishable with VoiceOver and that a missing sample cannot look like a measured zero.

## 2. Improve recovery evidence

- Exercise permission denial, a failed journal write and a second interruption during recovery using disposable fixtures. Verify that no retry targets a replacement file.
- Add simulated sleep and reconnect sequences around lease renewal. Require verified automatic mode before clearing the recovery marker. Keep physical hardware out of the test loop.

## 3. Prepare wider distribution

- Verify source ZIP extraction and a clean build on a second Mac. Check for missing executable bits and accidental dependencies on ignored files.
- If a Developer ID release is planned, validate signing, notarization, stapling and Gatekeeper on a separate test Mac. Keep the local Personal Edition clearly labeled.
- Establish a private reporting channel before inviting security reports. Follow [SECURITY.md](SECURITY.md) and keep sensitive reports out of public issues.

## Current limits

The automated tests cannot demonstrate physical fan behavior, the delivery of an actual notification or every accessibility interaction. The public suite excludes private machine captures. Disk estimates can differ from space eventually reclaimed. See the [safety contracts](SAFETY.md) before changing these boundaries.
