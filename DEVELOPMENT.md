# Development on another Mac

Use an Apple silicon Mac with macOS 14 or later, Xcode with the macOS SDK, command-line tools and Python 3.9 or later. Run commands from the checkout root. The public repository and source ZIP include the test inputs needed below. No private archive, `mo` executable or Developer ID is required for the local checks.

## First run

```sh
xcrun --find swiftc
xcrun --sdk macosx --show-sdk-path
python3 --version
python3 Acceptance/verify.py
```

The [public verifier](Acceptance/verify.py) rebuilds the test executable, checks navigation focus and translation history, runs the standard suite and executes the mock groups. Synthetic inputs exercise real Swift projections for inventory order, update routes, startup permissions and disk grouping. They do not reconstruct private screenshots or prove parity with an installed third-party app.

To run the app, quit any running checkout copy first. Closing its window may leave the menu bar app running.

```sh
./build.sh
./verify-release.sh --local Lykos.app
LYKOS_SIMULATE=1 ./Lykos.app/Contents/MacOS/Lykos
```

The development build replaces the checkout's app bundle. Different checkouts can share preferences and recovery state through the same bundle ID. Use disposable accounts or isolated fixtures for independent trials.

## Automated release gate

```sh
./verify-all.sh
```

The [entry point](verify-all.sh) stops on the first failure and forces ad hoc signing. It runs these steps in order.

| Command | Coverage |
| --- | --- |
| `python3 Acceptance/verify.py` | At least 258 standard checks, 27 named mock groups, five navigation guardrails, five translation baselines, 11 locales and tab appearance. |
| `./release-check.sh` | Isolated release build, signature and ZIP checks, anonymous XPC, package rejection and retry, standard and event-enabled runs, menu rendering and review layouts. |
| `./build-personal.sh` | Builds a fresh Personal Edition DMG and checksum under `dist/`. Replaces files with the same release name. |
| `./Acceptance/personal-dmg.sh` | Verifies the checksum, mounts the image read-only, verifies the bundled app, licenses, guide and Applications link, then detaches it. |

The release check prints its candidate path under `.build/`. Inspect its build, tests, events and review logs if a step fails. Keep logs private. An injected bad fan sample can emit a warning during a passing mock. Check the exit code and final PASS results. Generated outputs are disposable after processes exit.

## Focused checks and exclusions

After `./test.sh`, run `.build/tests --mock-app-transactions` for synthetic projections or `.build/tests --mock-protection` for approvals and Awake. Use the Python verifier for localized UI checks because it provides a temporary application bundle.

Append translations to [labels.txt](Localization/labels.txt) in header order. Preserve placeholders and previous rows. The hashes cover historical prefixes, including the language header. A failure should prompt a review of the changed rows. Do not regenerate hashes just to silence a failure.

The automated gate excludes real-pointer sessions, comparison against a running reference app, live Trash exercises, two-version replacement, public signing and notarization. See [interactive checks](docs/VERIFICATION.md#interactive-checks) and [release checks](docs/VERIFICATION.md#release-checks) for separate prerequisites. The Personal Edition disk image is for local use.

## Moving between machines

A source ZIP contains files from one revision without Git history. Use a clone when you need shared history. Check `git status -sb`, `git remote -v` and the author identity before publishing. A separate checkout does not update another repository automatically. Keep credentials, personal captures and archives out of commits.

## Repository checks

The [macOS workflow](.github/workflows/macos.yml) runs the local gate for pushes and pull requests targeting `main` and supports manual runs. It uses a hosted Apple silicon runner and does not publish the resulting app, installer or logs as artifacts. Console output can be public. Use synthetic examples and avoid printing credentials or private paths. See the [repository setup checklist](docs/GITHUB.md) for settings that require maintainer access.
