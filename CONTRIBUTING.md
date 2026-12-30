# Contributing to Lykos

Start with a small reproducible example. For a possible vulnerability, follow
[private reporting](SECURITY.md) and keep technical details out of public issues.

## Choose a change

- Search existing issues before opening a bug report or feature request. Include the build, macOS version, language and whether Dry-Run was enabled. Replace real paths and process names with fictional examples.
- For a new feature, describe the task and expected behavior first. Explain how users would review, cancel or recover from a change.
- Read the [architecture map](ARCHITECTURE.md), [safety contracts](SAFETY.md) and [privacy policy](PRIVACY.md). Use a topic branch from the latest `main`. Keep unrelated formatting and refactors separate.

## Build and test

Use Apple silicon, macOS 14 or later, Xcode with the macOS SDK and Python 3.9 or later.
Run the following from the repository root.

```sh
python3 Acceptance/verify.py
./build.sh
./verify-release.sh --local Lykos.app
```

For manual previews, quit other copies first. The bundle identifier is shared between builds.
Use a disposable macOS account for sensitive tests. Launch with
`LYKOS_SIMULATE=1 ./Lykos.app/Contents/MacOS/Lykos` and check the orange banner.
Scans may still request permissions or use the network.

Add a regression case for each fix. Use disposable files, mock services and isolated preferences.
Never test by deleting installed software, writing hardware settings or changing live services.
Register new test sources in [test.sh](test.sh). Append translated rows in all 11 languages
and check keyboard navigation and VoiceOver for interface changes.

## Submit a pull request

1. Run `git diff --check` and [the complete local gate](verify-all.sh). See [Development](DEVELOPMENT.md) for focused runs and exclusions.
2. Review staged files and commit metadata. Keep logs, credentials, screenshots of personal data, packages and local paths out of Git. Use a public author email if you want to keep your usual address private.
3. Target `main`. Summarize user impact, tests run and any gaps. Use synthetic data for UI examples. Avoid attaching raw CI logs.
4. Include attribution and licensing information for new dependencies or assets. Review the [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md) before submitting.
