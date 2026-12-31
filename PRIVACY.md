# Lykos privacy policy

Applies to Lykos 1.1 Build 42. Lykos needs no account. This version has no built-in analytics or crash-report upload service operated by the project. The features below can access sensitive local data and some make network requests.

## What stays on your Mac

| Feature | Data and controls |
| --- | --- |
| Clean and Analyze | Scans inspect names, paths, sizes, file identity, permissions and activity. Clean can save summary totals and times for up to seven days in preferences. Right-click **Review results** and choose **Forget last scan** to clear a saved summary. |
| AI Cleanup | Local checks inspect provider folders, session activity, timestamps and worktree state. Chat inventory uses metadata. A Codex age review can query local thread identifiers, history byte counts and project directories. The inventory does not send transcripts to an AI service. |
| Apps and Startup | Inventory can include bundle identifiers, versions, locations and signing information. Recorded startup permissions expire after seven days. Previously observed app paths may appear for up to 30 days. |
| Status, Network and Awake | Readings can include device details, running processes, network interfaces, proxy configuration and per-app byte counts. Network history defaults to memory. Optional saving retains up to 30 days of minute totals by app name and interface under `~/Library/Application Support/local.burrow.Cleaner.Next/Network`. **Clear history** clears both copies. Turning off saving removes the archive and keeps the current session in memory. |
| Desktop and Finder | Optional Finder cut and external display keyboard controls use Accessibility permission. They start off. Finder handles copying files. Lykos keeps the clipboard change number in memory so an intervening copy cancels a pending move. |
| Operations and recovery | Preferences include settings and exclusions. The operations log at `~/Library/Logs/Lykos/Operations.log` keeps up to 20 recent summaries. An older Burrow Next log can remain. Interrupted operations can leave recovery records containing paths and prior state. Complete recovery before removing these records. |

Builds sharing the same bundle identifier may read the same preferences and records. Removing the app bundle can leave these files, exports, backups and items in Trash on the Mac.

## When data leaves your Mac

- The default update check downloads the Homebrew cask catalog and compares your inventory locally. **Settings → General → Check Mac App Store versions** is off by default. Turning it on allows queries to Apple using app bundle identifiers, product IDs and region. Receipt contents stay on the Mac.
- App Store pages, vendor downloads, installers and external package tools may contact their own services. A request can reveal which app is being checked and the source IP address.
- Starting Speed Test runs macOS `networkQuality`, which exchanges potentially substantial traffic with test servers. Ordinary traffic monitoring reads local counters. Monitoring a proxy can count some traffic more than once.
- Opening an external link uses your browser. macOS, third-party apps, cloud storage and clipboard synchronization follow their own privacy settings.

## Your choices

Grant only the permissions needed for the task. Review or revoke access in **System Settings → Privacy & Security**. Denying access can leave scans incomplete. Full Disk Access is optional and broadens what Lykos can inspect.

[Dry-Run](docs/USER_GUIDE.md#dry-run) previews changes in memory. It can still query update services and prompt for access. Export Report writes JSON to your chosen location and can include paths and process IDs. Copied reports may contain app names, volume names and network details. Check for synced folders and shared clipboards before exporting or copying.

Use fictional data in public reports. Never post raw exports, conversations, logs or system diagnostics. Follow [SECURITY.md](SECURITY.md) for private disclosures.
