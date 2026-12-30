# Working on Lykos

Lykos is a native macOS utility built with SwiftUI, AppKit, SceneKit and C. Start with the [architecture map](ARCHITECTURE.md) and [safety contracts](SAFETY.md). This checkout is self-contained. Never import private captures or another repository's Git history to make a test pass.

## Before editing

- Read the relevant tests and inspect the current diff. Preserve unrelated work.
- Identify the operation's preview, approval, execution and recovery paths. A UI-only change should not change the underlying transaction.
- Keep the app independent of Mole and the `mo` CLI. Legacy Burrow identifiers still map to preferences, helper identities and recovery records.
- Keep Swift app sources at the top level of Sources unless changing the build scripts. Add test files to the explicit compiler invocation in [test.sh](test.sh).

## Safety and review

- Preserve Trash as the normal destination, Unified Logs protection, exclusion checks, path and file identity checks, and explicit confirmation for irreversible or privileged actions.
- Preserve the order of cancellation checks and published scan results. Never use an uncertain process probe as new evidence that a file is idle.
- Keep preview state out of real history, preferences and recovery records. Cover both preview and live paths with test doubles.
- Test only with disposable files, local transports, simulated hardware and isolated defaults. Never test by removing installed apps, writing SMC or battery settings, changing network configuration or killing an unrelated process.
- Keep the watchdog, lease ownership and verified automatic fan recovery intact. Keep the Awake child bound to its parent.
- Preserve keyboard focus, selection traits and VoiceOver output. Append localization rows in all 11 languages. Keep historical baselines and existing assertions intact.

## Verification and handoff

Run focused tests while editing. Before a release run [verify-all.sh](verify-all.sh) from a clean checkout on Apple silicon. [Development](DEVELOPMENT.md) describes the gates and manual exclusions. Investigate failures before publishing. Report the actual checks, skipped interactions and any outstanding risks. Keep generated packages, test logs and credentials outside Git. Local commits and distribution are separate actions.
