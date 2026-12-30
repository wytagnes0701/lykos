# GitHub setup for maintainers

These settings are a plan. Committing these files cannot enable repository security settings.

## Repository profile

| Field | Suggested value |
| --- | --- |
| Name | `lykos` |
| Default branch | `main` |
| Description | A native macOS utility for disk cleanup, storage analysis, system monitoring, app management and keeping your Mac awake. Built with Swift and SwiftUI. |
| Topics | `macos` `swift` `swiftui` `apple-silicon` `system-monitor` `disk-cleanup` `storage-analyzer` `menu-bar` `caffeinate` `developer-tools` |
| First source tag | `v1.1.0` for Lykos 1.1 Build 42 |

## Before publishing

- [ ] Confirm the checkout and review `git remote -v`, `git status -sb`, `git log --all --format='%h %an %ae %ce %s'` and `git ls-files`. Inspect all history intended for publication. Keep private archives and captures separate.
- [ ] Run [the local release gate](../verify-all.sh) and inspect [the release notes](../CHANGELOG.md). Compare `git rev-parse HEAD` with `git rev-parse 'v1.1.0^{commit}'` for this first release.
- [ ] Once publication is authorized, create an empty repository without an initial README, license or ignore file. Publish only the reviewed branch and release tag. Leave personal DMGs and local logs off Releases.

## After the repository exists

- [ ] Confirm the profile above and the default branch. Under Settings → Rules → Rulesets, import [Protect main](../.github/protect-main.json) or create an equivalent active branch ruleset. Verify the target is exactly `main`, deletions and force pushes are blocked, and no bypass actors were added. See [GitHub rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository).
- [ ] In repository security settings, check [secret scanning](https://docs.github.com/en/code-security/how-tos/secure-your-secrets/detect-secret-leaks/enable-secret-scanning) and push protection. Enable both where needed and review alerts. Never test with a real credential.
- [ ] Enable [private vulnerability reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/configure-vulnerability-reporting/configure-for-a-repository). Verify **Security → Report a vulnerability** is available before inviting reports. Check that [the policy](../SECURITY.md) is visible.
- [ ] Allow [the macOS workflow](../.github/workflows/macos.yml) and its pinned checkout action. Keep workflow permissions read-only and review first-time contributor runs. Confirm **Lykos regression** passes on a [hosted Apple silicon runner](https://docs.github.com/en/actions/reference/runners/github-hosted-runners). The workflow does not publish artifacts or need signing secrets. Require the check for merges only after verifying the hosted run.
- [ ] Preview both issue templates and the pull request template. Check the README images and links from the repository page. Confirm that the source tag resolves to the reviewed commit and that its archive includes executable scripts.
