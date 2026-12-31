# Testing and release checks

[Lykos](../README.md) / Testing and release checks

[Verification](#verification)

Run commands from the repository root.

## Verification

For the complete automated local release gate, run [verify-all.sh](../verify-all.sh) on an Apple silicon Mac. It builds and replaces the Personal Edition image in `dist/`. It does not install the app or run interactive pointer tests.

```sh
./verify-all.sh
```

See [Development](../DEVELOPMENT.md) for individual commands, generated files, exclusions and troubleshooting. [Architecture](../ARCHITECTURE.md) maps the main code paths. Review [Safety](../SAFETY.md) and [agent instructions](../AGENTS.md) before modifying an operation.

For just the standard suite, run `./test.sh`. The standard suite uses disposable fixtures, injected operations and read-only system probes. It does not remove installed applications. The Awake tests use unlaunched process objects and simulated battery readings.

For a fresh checkout, run the [public verification suite](../Acceptance/verify.py) with Python 3.9 or later. It rebuilds the tests, runs the standard checks, checks compiled translations and exercises mock services and offscreen interfaces. It checks the navigation focus rules, historical translation prefixes and synthetic inventory, update, startup and disk cases without private captures. Historical comparisons against another installed app and archived machine-specific readings are excluded.

```sh
python3 Acceptance/verify.py
```

Build 42 passed 258 regression checks and 27 mock groups locally. The [localization compiler](../Localization/compile.swift) applies the Lykos name to both keys and translations across 837 labels in 11 languages. The [source table](../Localization/labels.txt) retains the original wording for historical audit checks.

Separate live Awake checks verified mode changes, countdown continuity, a three-second test timeout, a simulated 14% battery reading with a real child process and cleanup after the isolated parent was killed. The three-second timeout is a test fixture. Notification dispatch and error handling were exercised with test doubles. A visible macOS low-battery banner remains unverified.

### Release checks

The personal DMG check, architecture check, extended release checks and pointer tests are tracked in Git. The optional pointer tests require a running app and Accessibility access.

The local builder compiles and signs a new bundle in a temporary directory. After signature verification it publishes the entire bundle by rename or atomic swap. Quit the running app before replacing it so a live process cannot load resources from a different build. The distribution check also verifies read and execute access for other accounts.

The release check uses a private XPC listener to test fan messages across client reconnection, restoration and removal with simulated hardware. It never registers a system service. The standard suite launches a disposable child process to check interrupted Optimize recovery. The child exits during an injected job and never runs actual maintenance commands. The parent checks saved outcomes and removes the isolated preferences.

Run `./release-check.sh` from the repository to build a fresh local candidate, check its bundle before and after ZIP extraction, run both test suites and render the menu, Status and review layouts offscreen. The script prints the candidate directory. It leaves the running application alone. Run `./Acceptance/review.sh` separately for the Status panel sizing and cleanup confirmation checks in each supported language. The equipment readout is read-only.

The release check also builds a script-free macOS package from the signed app and feeds its bytes through the installer download code using local test transport. It verifies rejection of a truncated download, retries, expands the intact package and checks the extracted signature and files. To rerun this part inside a candidate folder, use `.build/tests --package-acceptance "$PWD/Lykos.app"`. The test never invokes Installer.

With two signed builds available, run `./Acceptance/replacement.sh "/path/to/old.app" "/path/to/new.app"`. It operates on temporary copies. It rejects a missing helper and forces a child process to exit immediately before and after the swap. It checks both copies after each exit, restores the original and retries. It does not launch either copy or change a real installation.

For the additional live local check, run `.build/tests --release-local` **inside the candidate directory**. This runs three read-only macOS commands, reloads a temporary Optimize report and sends a newly created, inert app bundle and three disposable text files to the real Trash. It never empties Trash. Standard runs skip this check.

`./verify-release.sh --local "/absolute/path/Lykos.app"` checks the executable, helper, launch definition, assets, source metadata, signatures and all translation tables. For public distribution set `LYKOS_SIGN_IDENTITY` to the intended Developer ID Application identity before building, complete notarization and staple the ticket. Run `./verify-release.sh "/absolute/path/Lykos.app"` without the local flag on that bundle. This additional check requires matching team identities, hardened runtime, timestamps, a valid ticket and Gatekeeper acceptance. Neither script uploads an app or approves macOS permissions.

On the clean test Mac, copy the standalone [archive check](../Acceptance/check-archive.sh) and run `bash check-archive.sh "/path/to/Lykos.zip" "$EXPECTED_SHA256" "$EXPECTED_TEAM_ID"`. Supply the SHA-256 digest of the final ZIP and the ten-character signing team ID from trusted release records. The script uses built-in macOS tools, extracts a temporary copy, verifies the app and helper, and requests Gatekeeper assessment. It does not install or launch the app. Keep the original downloaded ZIP for the separate first-launch test. The source-side release check still validates the stapled ticket.

### Interactive checks

Use `./pointer-test.sh --network --processes --repeat-health` on an idle desktop with Lykos open at Clean to repeat the Network to Health transition and eight Health open and close cycles. Each cycle checks nine points across the Health card before clicking its center. The network step switches tabs without starting a speed test.

For repeated live menu checks, compile with `swiftc Tests/MonitorTiming.swift -o .build/monitor-timing` and run `.build/monitor-timing --stress`. Start with the panel closed and the English CPU label enabled. This opens the panel 20 times and checks for a CPU reading within 600 ms each time. Add `--mole` to measure the reference.

For an optional real-pointer check, start a fresh copy of the workspace app on Clean, keep the moon enabled, grant Accessibility to the host running the test, and leave the keyboard and pointer idle. The test requires three seconds without input before activation and stops on a detected focus change. Run `./pointer-test.sh` for moon navigation, Settings and the exclusion manager.

Add `--reviews` when both Clean and AI have saved results. It checks that only shifted Command brackets switch tabs, opens both reviews, and tests Escape through AI back to Clean. Reopening saved results can trigger fresh read-only scans. Run `./pointer-test.sh --updates` to also fetch the public catalog and check bulk review.

The update check requires at least one available update. Add `--processes` to check Status badges, exact PID search, inspector dismissal and reversible row pins. Add `--network` to switch Network and Speed Test tabs without starting a speed test. Add `--settings` to check nested menus, Escape, tab shortcuts behind Settings and returning from the exclusions manager.

It opens the shortcut choices without assigning a key. Add `--optimize` to open the task list, select local checks, switch tabs, reopen the list, clear the selection and verify Escape. The test never starts maintenance. Add `--analyze` to scan Applications, select an app, review the sidebar and clear the selection without removing anything. With App Store lookups enabled, this test also contacts Apple for receipt-bearing apps.
