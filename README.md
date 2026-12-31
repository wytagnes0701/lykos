# Lykos

**A native macOS utility for disk cleanup, storage analysis, system monitoring, app management and keeping your Mac awake. Built with Swift and SwiftUI.**

![macOS 14 or later](docs/images/macos.svg) ![Apple silicon](docs/images/chip.svg) ![Swift](docs/images/swift.svg) ![SwiftUI](docs/images/swiftui.svg) [![Apache 2.0 license](docs/images/license.svg)](LICENSE)

[![macOS regression tests](https://github.com/wytagnes0701/lykos/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/wytagnes0701/lykos/actions/workflows/macos.yml) [![Latest release](https://img.shields.io/github/v/release/wytagnes0701/lykos)](https://github.com/wytagnes0701/lykos/releases/latest)

**Version 1.1 · Build 42 · Personal Edition**

Lykos was built through vibe coding with the GPT-6.3 Astra model. It draws inspiration from [Mole](https://github.com/tw93/Mole) for Mac cleanup, [Caffeine](https://www.caffeine-app.net/) for keeping your Mac awake, and [Stats](https://github.com/exelban/stats) for menu bar monitoring.

Lykos uses SceneKit for visualizations and runs independently of Mole.app, its privileged helper and the `mo` CLI.

| Tab | What you can do |
| --- | --- |
| [Clean](#clean) | Review caches and old logs. Choose the Moon for AI tool cleanup. |
| [Apps](#apps) | Review related files before uninstalling, check updates and inspect startup services. |
| [Optimize](#optimize) | Choose checks or maintenance tasks, then review the results. |
| [Analyze](#analyze) | Explore a disk or folder by size and review selected items. |
| [Status](#status) | Inspect resource usage, processes and hardware readings. |

Open **More** with the wolf button or ⇧⌘M for Settings, Awake, [Network & Speed Test](#network-and-speed-test) and other utilities. All available features are free. No account, activation or trial is required. Some features depend on permissions, hardware or separately installed tools.

## Table of Contents

- **Get started** · [Demo](#see-lykos-in-action) · [Upgrade](#upgrading-from-burrow-next) · [Build and run](#build-and-run) · [Personal Edition DMG](#personal-edition-disk-image)
- **Review changes** · [Dry-Run](#dry-run) · [Scope and safety](#scope-and-safety) · [Review controls](#review-controls)
- **Clean and analyze** · [Clean](#clean) · [AI Tool Cleanup](#ai-tool-cleanup-and-care) · [Optimize](#optimize) · [Analyze](#analyze)
- **Manage apps** · [Apps](#apps) · [Uninstall](#uninstall) · [Updates](#updates) · [Startup](#startup-services) · [Leftover alerts](#app-leftover-alerts) · [Local updates](#local-updates)
- **Monitor your Mac** · [Status](#status) · [Menu bar](#menu-bar) · [Network and speed test](#network-and-speed-test) · [Temporary system controls](#temporary-system-controls)
- **Tools and preferences** · [Awake](#awake) · [Doctor and desktop tools](#doctor-and-desktop-tools) · [Navigation and shortcuts](#navigation-and-shortcuts) · [Language](#language)
- **Project** · [Architecture](#application-architecture-diagram) · [Verification](#verification) · [Background](#project-background) · [License and security](#license-and-security) · [Artwork](#artwork)

## See Lykos in action

[Open the offline browser demo](docs/demo.html) · [View the animated GIF](docs/images/menu-bar.gif) · [View the Dry-Run screenshot](docs/images/dry-run.png)

If you see Markdown source, open `docs/demo.html` in a web browser or switch to Markdown Preview in your editor.

![Menu bar showing upload in red and download in blue](docs/images/menu-bar.gif)

The readings change once a second. The Dry-Run example excludes the busy player cache from the estimate. Both views use fictional data.

![Dry-Run preview with one protected cache](docs/images/dry-run.png)

[Privacy](PRIVACY.md) · [Contributing](CONTRIBUTING.md) · [Development](DEVELOPMENT.md) · [Security](SECURITY.md)

## Application Architecture Diagram

```mermaid
flowchart TD
    app["Lykos.app<br/>SwiftUI · AppKit · SceneKit"]
    app --> scans["Store instances<br/>Clean · AI · Apps · Analyze"]
    app --> jobs["MaintenanceState<br/>Optimize"]
    app --> tools["Status and tools<br/>Hardware · Network · Awake"]

    scans --> action["User requests a change"]
    jobs --> action
    tools --> action
    action --> mode{"Dry-Run enabled?"}
    mode -->|Yes| preview["In-memory preview<br/>Estimates and protected items"]
    preview -.->|Optional export| report["JSON file"]
    mode -->|No| checks["Feature-specific checks<br/>Approvals and target validation"]
    checks -->|Local| localOps["Native APIs · ProcessRunner<br/>Dedicated child processes"]
    checks -->|Privileged XPC| helpers["CleanService · FanService<br/>Requires an authorized installation"]
```

[Lykos.swift](Sources/Lykos.swift) coordinates the main window and menu bar. Clean, AI, Analyze and the three Apps sections each keep their results in a separate [Store](Sources/Files.swift). Read-only scans and monitoring can return results directly to the UI. The lower half of the diagram follows a request to change something.

For example, when you review a cleanup, [Dry-Run](Sources/DryRun.swift) can show the estimated size and protected items without moving files. A live removal checks the reviewed selection and exclusions again. Eligible user files go to Trash by default.

[ProcessRunner](Sources/ProcessRunner.swift) handles ordinary commands. [Awake](Sources/Tools.swift) and [Speed Test](Sources/Network.swift) manage their own long-running processes. Privileged cleanup and fan control use [CleanClient](Sources/CleanClient.swift) and [FanClient](Sources/FanClient.swift) to contact separate services. The locally signed Personal Edition cannot register these helpers.

## Upgrading from Burrow Next

Build 42 renames Burrow Next to **Lykos**. The new filename means Finder can keep both apps in the same folder.

1. Quit Burrow Next from its menu bar. Closing the window may leave it running.
2. Install `Lykos.app` and open it. Keep the previous copy as a backup until you have checked your settings.
3. Check Login Items and any Dock shortcuts for the old path. If macOS requests access again, select the new copy in System Settings.

Lykos retains the bundle ID `local.burrow.Cleaner.Next`, service identifiers and preference keys to preserve settings, traffic history and recovery records. It reads the previous operations log until it creates `~/Library/Logs/Lykos/Operations.log`. The original log stays in place.

Use `LYKOS_SIMULATE=1` for previews and `LYKOS_SIGN_IDENTITY` for release signing. The previous `BURROW_SIMULATE=1` and `BURROW_SIGN_IDENTITY` variables still work.

## Build and run

Install Xcode with the macOS SDK and command-line tools. To get the current development version, clone the repository in Terminal.

```sh
git clone https://github.com/wytagnes0701/lykos.git
cd lykos
```

For a tagged version, see the [source releases](https://github.com/wytagnes0701/lykos/releases). Extract the source archive and open its folder in Terminal if you prefer to build without Git.

Run these commands from the project root. If a workspace copy is already running, quit it before rebuilding. When the menu bar is enabled, closing the window may leave the app running.

```sh
./test.sh
./build.sh
./verify-release.sh --local "Lykos.app"
open "Lykos.app"
```

If you already have a build, only the last command is needed. The builder writes `Lykos.app` to the project root. It does not install it in `/Applications`. The app uses the bundle identifier `local.burrow.Cleaner.Next` and keeps its own preferences and startup snapshots.

The default build is ad hoc signed for local use. Rebuilding may cause macOS to ask for permissions again. Check that the entry in System Settings refers to the copy you are running. Moving an ad hoc build to Applications alone cannot enable privileged helpers. See [release checks](#release-checks) for distribution requirements.

### Personal Edition disk image

On an Apple silicon Mac running macOS 14 or later with Xcode installed, run these commands from the project root.

```sh
./build-personal.sh
./Acceptance/personal-dmg.sh
```

The builder stages a separate copy, forces ad hoc signing even when a release identity is configured, and leaves any running app untouched. The second command verifies the checksum, mounts the image read-only, checks the app and installer contents, then ejects the image.

Transfer both files in `dist/` to your other Mac. From the folder containing them, run `shasum -a 256 -c Lykos-1.1-Build42-Personal.dmg.sha256`. Compare the hash with the original on your build Mac if the transfer channel is untrusted.

Open the image and follow [首次開啟授權指南](Personal/首次開啟授權指南.txt). Quit any previous copy and drag the app to Applications. Back up the old version yourself before replacing it. This build is locally signed and has no Apple notarization. macOS may block it. Only use [Apple’s Open Anyway option](https://support.apple.com/en-us/102445) for a known, trusted copy. Full Disk Access is optional and does not enable FanService or CleanService. Regular cleaning, Analyze, Awake, Network and Dry-Run remain available.

## Dry-Run

Turn on **Dry-Run** in the window header or General settings, or start the executable with `--simulate` or `LYKOS_SIMULATE=1`. The switch defaults to off each launch. Finish active tasks before switching. The orange banner identifies a preview session.

Review a selection and choose the preview action. Lykos skips the real transaction, including Trash, permanent removal, privileged changes, installs and hardware writes. Simulation settings and reports stay in memory and are discarded when you switch back. **Export Report** explicitly saves a JSON file that may contain private paths and process IDs.

Estimates use scan results and detected running applications. They cannot predict final checks, actual disk space reclaimed or delayed Trash removal. Read-only scans can still prompt for access or query update servers. External tools that may modify state, including Homebrew, are blocked, so fresh inventories may be incomplete. Dry-Run controls Lykos operations and does not provide an OS sandbox.

## Scope and safety

**Settings → General → Cache removal** defaults to Move to Trash. Delete permanently applies only to eligible user caches and old app logs. The confirmation lists each action and requires acknowledgment. Permanently deleted data cannot be restored from Trash. App removal, related files, Analyze, transcripts, worktrees and shared system items stay outside this option.

Permanent cache removal, administrator cleanup and simulator runtime removal use a red warning and a second confirmation with **Cancel** as the default. Review the full paths and counts before proceeding. Unified Logs are protected.

A confirmation applies to the exact set of reviewed paths, file identities and groups. If the selection changes before execution, review it again. During a batch, **Stop after current task** lets the current operation finish and skips pending items. A Homebrew batch runs as one external operation. Completed moves stay in Trash and completed permanent actions cannot be restored from Trash. Normal quit is blocked during removal, Optimize and package upgrades.

Each new Clean or AI scan preselects recommended caches. In Clean, click a selectable item’s name, path, size or checkbox to toggle it. Choose **None** to clear the selection or **Recommended** to restore the defaults.

The standard Clean scan lists Gradle daemon folders and older wrapper distributions under Developer Tools. They start unchecked. While a Gradle daemon is detected, a standard scan skips those folders and an extended scan shows them locked.

The review shows the first 40 groups in each category. Use **Show more** to see the rest. Category totals and Select all include eligible rows on every page.

A new AI scan resets age filters and collapses the groups. Reopening the same review retains its filters.

Installers, locked items, incomplete scans and detected in-use caches are excluded from the defaults. Review the full paths before approving a move to Trash. Quit affected apps first. Lykos checks the selected item's identity, modification time and resolved parent again before moving it. It does not verify every descendant of selected folders. Folder moves include everything inside. Restore files using Finder’s Put Back where available. Lykos never empties Trash.

macOS privacy settings can exclude locations. Incomplete results may be missing or shown with ≥ and are unavailable for removal when flagged. Allocated sizes are estimates. Hard links are deduplicated within each scanned item. Shared blocks, links across items and APFS snapshots can change the space actually recovered.

### Cleaning exclusions

Use the shield on a result or **Settings → General → Items excluded from cleaning**. Use **+** to add files or folders. Protected entries can remain visible as locked rows. A protected path also blocks cleanup of its descendants and enclosing folders. Analyze and Uninstall have separate review rules.

Lykos merges local exclusions with `~/.config/mole/whitelist` when present. Imported entries are read-only. Editing Lykos’s list never writes to the Mole file.

- Use UTF-8, one absolute path or path pattern per line. Home paths may start with `~/`, `$HOME/` or `${HOME}/`.
- Blank lines, comments starting with `#`, relative paths and entries containing `..` or `//` are ignored.
- If the file is missing, local exclusions still apply. If it cannot be read safely, changes while being read, exceeds 1 MiB or contains invalid UTF-8 or NUL bytes, Lykos protects all paths. Check the file if everything unexpectedly appears locked.

Use Back or Close to return to General. In Build 39, Escape can dismiss the entire Settings panel.

## Awake

Choose **More → Keep Screen On**, click **Awake** in the menu bar monitor or use an assigned shortcut. Each uses **Settings → Tools → Default Awake duration**. The initial default is **Until Stopped**.

For a single timed session, right-click the menu bar icon and choose **Keep Screen On**, or right-click **Awake** in the monitor. Choose **15 min**, **30 min**, **1**, **2**, **4**, **8** or **12 hours**, or **Until Stopped**. A one-time choice leaves the saved default unchanged.

| Mode | Native flags | Behavior |
| --- | --- | --- |
| Screen and tasks (default) | `-di` | Prevents both display and system idle sleep. |
| Tasks only | `-i` | Keeps background work running while allowing the display to sleep. |
| Screen only | `-d` | Prevents display idle sleep without requesting a separate system assertion. |

Change **Keep Screen On mode** in Settings → Tools or in the menu bar tools menu. During a session Lykos waits for its previous child to exit, then starts the new mode with the remaining seconds. An expired timer cannot restart as an indefinite session. Closing the lid, choosing Sleep or reaching critical battery levels can still put the Mac to sleep.

- **Status and stop controls.** The monitor shows **On** or the remaining minutes rounded up. Click it again, choose **Stop Keeping Awake** or click the optional coffee cup to stop. Enable **Show Keep Screen On icon** in Settings → Tools to display the cup during a session.
- **Stop on low battery** is off by default. When enabled, Lykos checks at startup of the session, when protection is enabled and every 30 seconds while active. It stops or blocks Awake below 15% on battery power. Notification permission controls the alert only. The protection works even if you decline the alert.
- **Quitting.** Lykos runs `/usr/bin/caffeinate` with `-w` bound to its own PID and adds `-t` for timed sessions. Quitting requests termination of its own child. The PID binding also releases the assertions if Lykos crashes. Closing the window can leave Awake running.

To check a session without changing it, run `pmset -g assertions` and `ps -axo pid,ppid,command | grep '[c]affeinate'`. Match the child PID and the `-w` owner PID to Lykos. System-wide totals may include other apps. See [Awake arguments](Sources/Awake.swift) and [session handling](Sources/Tools.swift).

## Navigation and shortcuts

**Shortcuts** support recording a key with two or more modifiers, using a suggestion, or removing the assignment. Press Escape to cancel recording. Key labels follow US keyboard positions. Global shortcuts operate while Lykos is running.

Use ⌘1 through ⌘5 to switch tabs, or ⇧⌘[ and ⇧⌘] for adjacent tabs. Unmodified left and right arrows also switch tabs when no editor, review or overlay has focus. Press ⌘, to open Settings. In More, use ↑ and ↓ or Home and End, then Return or Space. Hover and keyboard focus use a neutral highlight. The selected tab uses a white background.

Settings remembers its last tab while the window is open. Tab shortcuts pause while More or Settings is open. If you press ⌘, with More open, Escape dismisses More to reveal Settings. In a choice list, use the arrow keys to move, Return to choose and Escape to cancel.

Shortcut assignments are grouped with their controls under General, Tools and Menu Bar. General includes totals of items moved to Trash. With the menu bar enabled, **Hide Dock icon** hides the Dock icon when the window closes. Enable **Cmd+Q closes the window** to keep Lykos running in the menu bar after pressing ⌘Q. To exit, use Quit Lykos in the menu-bar tools menu.

## Language

Open Settings → General → Language and restart Lykos. Follow system uses your preferred languages. Choices include English, Simplified and Traditional Chinese, Japanese, Korean, French, German, Italian, Spanish, Brazilian Portuguese and Dutch. Language selection is local to Lykos. Some detailed descriptions, reports and system messages still appear in English.

The build converts the translation table in Localization into native strings resources. The compiler checks each row for missing translations and mismatched value placeholders. Internal scan identifiers and filenames stay unchanged when switching languages.

## Menu bar

Left-click the menu icon for status and right-click for tools. Swap these in Menu Bar preferences.

The compact status panel shows a health summary, six live cards, up to two Bluetooth battery readings and five processes. Click Memory or % CPU to sort. The compact monitor uses activity flags without identifying apps.

The Menu Bar preferences control the compact monitor and its process and tool sections. Click the health score to reopen the current tab. Click a process to inspect it in Status or use its ellipsis for actions. Escape closes the actions first and then the panel. Hovering over Top Processes holds the row order while current CPU and memory readings update. Click the network chart for per-app traffic.

The Eject menu appears for eligible physical external disks and single-volume read-only disk images. Review the names before confirming. Ejecting a disk may disconnect other volumes on the same device. The monitor scrolls on shorter displays.

Cleaned opens the Clean review, Uninstalled opens Apps → Uninstall and Optimized opens Optimize. The shortcuts never remove files or start maintenance. Cleaned counts successful Clean and AI removals. Moving an app or an Analyze selection to Trash only affects the separate Trash total and any applicable uninstall count.

The Trash totals track counts and estimated bytes. A separate local operations log keeps the latest 20 cleanup and Optimize summaries with timestamps and counts, without item names or paths.

### Appearance and readings

The default menu bar shows CPU, RAM and GPU usage, plus the percentage of disk space used on your home volume (SSD). The red dot on the top row marks upload speed and the blue dot below marks download speed. Rates refresh about once per second. Saved choices take precedence.

Menu Bar offers Icon, Network only, Live data and Icon and data. The two data modes offer four metric slots, column or stacked display, and an independent network readout. Unavailable sensors show a dash. Accessory battery shows the lowest reported Bluetooth HID level. On Macs reporting an internal battery, the metric picker also offers battery level, estimated time until empty (hours and minutes) and charging power. Charging power measures battery voltage times positive charging current. It can differ from the power adapter rating. The time estimate appears only on battery power, and charging watts appear only while charging with valid readings.

The character picker includes 18 options, a live preview, direction reversal and pause. Reduce Motion stops animation. Existing Hare, Rabbit and Mole selections all display Wolf Mask. Tortoise, Bird and Dog map to Turtle, Chicken and Beagle.

The menu bar can display a recent Status sample while refreshing. It excludes the dashboard process list and network configuration. Menu previews expire after 15 seconds and accessory previews after two seconds.

The menu bar monitor shows connected Bluetooth accessories, including headphones and speakers. It combines input-device battery readings with the connected list reported by macOS. If the earbuds report separate levels only, the monitor shows the lower one. When the Bluetooth report omits a level, Lykos checks present Bluetooth power sources by device address or unique name. It also checks pmset for a single exact name match. Power readings cannot add a disconnected device or replace a known percentage. “Connected” means no battery percentage is available. Those devices do not trigger low-battery alerts. If macOS times out, the last connected list is retained for up to six seconds from the last successful reading. A valid empty report immediately clears that list. The compact panel shows up to five devices on desktops and two on notebooks.

### Alerts

The optional camera and microphone switch controls both alerts on supported systems. Its adjacent menu also lets you keep just one input alert active. Alerts poll macOS activity flags every three seconds without recording audio or video. Virtual devices can trigger them. Brief activity may be missed. Audio input detection requires macOS 14.2 or later.

When microphone alerts are enabled, Lykos reads the active audio process’s bundle identifier where available. Choose Mute this app on its notification to suppress further microphone alerts from that identifier. Restore them in Settings → Menu Bar → Notifications. Lykos saves muted identifiers locally. Camera and unidentified input alerts remain device-wide. Optional resource alerts check every minute for Bluetooth HID devices reporting less than 20% battery or a startup volume with less than both 10% and 30 GB free. Devices without battery telemetry are omitted.

### Screen and desktop tools

Clean Screen offers one, two or five minutes and manual exit. Previously selected ten-minute sessions remain available until you change the duration. The default is two minutes with a countdown. Choose Exit manually for an untimed overlay. Press Escape, double-click, or click Exit to dismiss it. With Accessibility, Lykos also suppresses brightness, volume, mute, playback, track navigation and keyboard-backlight events during cleaning. Some system shortcuts, Dictation and function keys may remain active. Hide Desktop temporarily covers desktop items with the desktop picture where available.

The Displays submenu can blank an individual external display. Double-click the black cover to restore it.

## Network and speed test

**Network & Speed Test** opens a floating panel. Network shows recent per-process byte counters from macOS nettop. Lykos groups helpers by application bundle and attributes standalone helpers to their responsible application when macOS identifies one in an Applications folder. Standalone tools such as Codex keep their own names when running outside a bundle.

Sampling runs about once a second. Live shows all active senders and fills up to 12 rows with recent idle names. Across closes, only senders with matching process IDs and start times can return as idle. Those names expire after 30 days in the current session. When a start time is unavailable, the idle name expires after a minute or when tracking stops. Rates reset when tracking stops. Nonzero rates below 1 KB/s appear as <1 KB/s.

Short-lived processes can be missed. The header and chart show live 64-bit en-interface rates. Time range switches the app rows between Live and observed totals for one hour, one day, seven days or thirty days. App totals exclude loopback and Lykos’s active speed-test process. The **Interfaces** line in each historical view counts measured interface bytes independently. App rows can overlap through a VPN or proxy and should not be added together. A warning appears if the app counters exceeded the interface reading in either direction. Timing can also cause that difference. Older archives and counter resets can leave interface totals partial or unavailable.

History stays in memory by default. Two separate options are available under **Time range**.

- **Track while closed** samples about every 30 seconds while Lykos runs. It resets on quit.

- **Save 30 days of app totals on this Mac** stores minute totals by app name, separate interface totals and coverage flags under `~/Library/Application Support/local.burrow.Cleaner.Next/Network`. This includes observed data from the current session. It saves on the minute, on panel close, before sleep and on normal quit. Turning it off removes the saved archive and leaves the current session in memory. Clear history resets both copies. Only sampled intervals count. Coverage may be shorter than the selected range.

**Speed Test → Start** runs macOS networkQuality in sequential mode with a 30-second runtime option and can use substantial network data. If the process stalls beyond 40 seconds, Lykos cancels the test and offers a retry. The running graph includes other interface activity. The final result uses the test command’s own measurements. When the command reports separate responsiveness scores, Under Load uses the slower direction. Cancel requests termination. If the same child is still running after 1.5 seconds, Lykos force-stops it. Results remain available in memory when you reopen the panel in the same session. Copy Report copies the test output to the clipboard.

## Doctor and desktop tools

**Run Doctor** opens a local diagnostic snapshot with issue links, system load, process names, storage, permissions and configuration. Refresh takes another sample. Copy Report places the report on your clipboard only when clicked. Review process and volume names before sharing it. Show Operations Log in Finder becomes available after a cleanup or Optimize run. Full Disk Access is estimated using a protected file, so an absent file can also give an unverified result.

**Desktop & Finder** lives in Settings → Tools. Cut in Finder and External Display Keyboard Control start off. Enable Accessibility for Lykos itself to use either. macOS may ask again after an ad hoc rebuild.

- With Finder frontmost, ⌘X copies selected files through Finder and arms ⌘V for Finder’s Move Item Here command. Changing the clipboard cancels that move. Finder handles conflicts and Undo. Lykos stores the clipboard change number in memory. Text editing uses Finder’s ordinary Cut and Paste actions.

- Assign the external display shortcut to cover external screens in black. At least one screen stays visible. Use the shortcut again or double-click a covered screen to restore it. Under Displays in the menu bar, the per-screen software brightness slider dims external screens. Move it fully right to remove dimming. This keeps display power, layout and connections unchanged.

- External Display Keyboard Control directs brightness keys to the external screen under the pointer. Lykos uses macOS brightness control when available and a dimming overlay otherwise. Turn off the setting to remove software dimming. Volume and mute use writable controls on supported USB, HDMI and DisplayPort outputs. Unsupported controls pass through to macOS.

- The fan shortcut opens the fan controls when idle and requests restoration of automatic control during an active session.

## Clean

**Returning to a scan** — Clean remembers whether you last viewed Earth or the Moon. During a session, closing and reopening a review keeps its expanded sections and age filters. A new scan clears those choices. Each screen saves its scan type, time and total in app preferences. After relaunch, Clean keeps totals for up to seven days. When the disk-access warning is shown, hover over Review results to see the scan time. New AI summaries use the same expiry and also save a fixed category for Codex, runtime installers or both, so the Moon can name the sources. Review results checks the filesystem again before listing candidates. To clear a saved total after relaunch, right-click Review results and choose Forget last scan. No file paths or cleanup selections are saved in these summaries.

**Clean** runs 13 concurrent scan tasks. The counter shows completed tasks plus one, capped at 13. A scan finishes when the review opens. Additional app, cloud, design, browser and messaging cache locations appear under Manage Separately for inspection only. Existing cleanup rules determine what can be selected.

Clean scans accessible user caches, logs, Xcode build data and simulator caches, Homebrew downloads, stale updater packages, npm caches and device support folders. Clean recommends only recognized npm debug logs at least 24 hours old and always sends those logs to Trash. It leaves diagnostic logs from Lykos and Mole alone. Java Updater caches must pass a database layout check, including a seven-day age check for UUID-named payloads. Both the scan and the removal check enforce those rules.

New scans open Ready to clean automatically. Dated Codex Desktop logs older than seven days are grouped by app, as are other old application logs. Recognized GameKit, PassKit and iCloud Mail asset caches require a known directory layout and are restricted to Trash. Clean includes the Chrome and Brave cache directories and locks them while the browser runs. Retired diagnostic reports are skipped.

Google Updater is recommended only for the recognized cache database layout. Lykos checks the layout and open files again before removal. Dart’s inventory includes the entire Pub cache. Only the hosted package directory can be selected, leaving global tools intact.

### Extended scans and review

Extended Clean scan adds installer packages in Downloads, older JetBrains indexes and caches, and additional caches. Copy List for Agent copies a review of selected and skipped paths to the clipboard. Paths can contain private information. Click the moon to open Scan AI data. Click the small Earth to return to Clean.

Some system data, temporary files and virtual machines are displayed only for context. The total found includes locked caches and excludes virtual machines, power logs and log support files. The selected amount is a separate estimate. Scanning alone changes no files.

Codex coverage includes browser cache partitions, old versions with a newer active sibling, and week-old runtime installers. Superseded Codex versions are recommended when eligible and checked again before removal. Runtime installers stay outside recommendations. Eligible old shared simulator caches appear in System Data.

### System logs and simulator runtimes

System Logs groups compressed installer and Wi-Fi archives older than seven days into one recommendation. Expand it to review or deselect individual files. Confirmation lists each file, and the entire log directory is never a cleanup target. These archives only go to Trash. Lykos asks macOS to recycle these, eligible shared caches and selected apps.

Eligible simulator runtimes can be selected individually, with Developer Tools or with All. They are never recommended. The review requires separate acknowledgment for permanent runtime removal through Xcode, even in Trash mode. macOS can refuse the request. Quit requests a normal exit from the listed foreground apps after confirmation.

Potential app leftovers are a heuristic based on age, identifiers and registration. They can contain personal data. All includes eligible leftovers. Recommended omits them. Check each path before confirming.

- **System cleanup** lists accessible system files that match specific age, location and file rules. Select each file individually. These actions require a separate permanent-deletion acknowledgment and macOS administrator approval. Canceling approval stops the batch. The optional **Clean helper** under Settings → General → System Permissions can scan protected caches and stale macOS installer data after one-time approval. It requires a Developer ID build in Applications and the active administrator account. You can uninstall it in the same place. Each item still requires review. Other actions may still prompt. Scope and safeguards.

- **Orphaned services** requires individual selection and separate confirmation. Eligible inactive launch registrations and a limited set of signed application helpers move to Trash through macOS. Supported products include Docker, Zoom, Microsoft Office, Charles, Stats, Brave, Google Chrome and Microsoft Edge. Installed Office apps protect shared licensing helpers. Browser prerelease channels and separate updaters can also keep a helper in use. The change affects all users. Scan again after removing a registration to check whether a helper is still referenced. Unified Logs is a read-only size estimate.

- **System folders** offers verified Adobe Bridge staging and unused Apple sound libraries for individual review. Moving a sound library to Trash includes custom loops and presets.

### AI Tool Cleanup and Care

**AI Tool Cleanup & Care** opens a grouped review when the scan finishes. Caches, temporary files and old versions appear first. Click a group’s name, size or chevron to expand or collapse it. Each eligible installer counts toward the category total. Runtime installers share one row. Click the installer name, checkbox or size to select or clear eligible installers. Right-click the row to review individual files. Click the folder icon to reveal them in Finder. With nothing selected, the header shows the amount found and the action footer stays hidden. With a selection, the header shows the amount to clean and the footer counts selected groups. Expand the groups to see individual files. Right-click the review title to show other caches, scan again or open database maintenance. The AI review always uses Trash.

**Chats and worktrees** counts recognized files using metadata. It does not open conversation bodies. Pick an age for each source to list chats older than 15, 30, 90 or 120 days. Worktrees start at 30 days. Each age preview shows the count and size of matching items, or “No chats” or “No worktrees” when empty.

The menu follows the app language. Use the arrow keys and Return to choose, or Escape to dismiss. Selecting an age does not select any files. Choosing Don't list removes that source’s selections.

Codex recognition includes standard rollout files ending in .jsonl and .jsonl.zst, including archived copies. Related Codex files with a second UUID count toward the same chat. The newest modification date controls when the group is listed. Cursor previews include the lengths of recognized nested subagent transcripts under their parent chat. The nested files are never selected for cleanup. Cleanup estimates use allocated storage, which can differ from the preview.

For Codex, inventory totals include the logical transcript file sizes and the byte length of indexed history once per chat. The history query returns only thread identifiers and byte counts. After you choose a Codex age, a separate read-only query looks up working directories for the listed threads in the local Codex state database. The summary shows up to two common project folder names when available. If that index is unavailable, the review uses file sizes alone. Selections and Trash confirmations use the allocated file sizes and never include the shared database.

Expand the category to see the largest chats first. Each Codex chat has one row. Expand a multi-file chat to inspect its files. The category checkbox selects eligible Codex chats or Cursor transcripts within the chosen age range. It skips a whole chat if one of its files is unavailable. Check the selection before confirming a move to Trash. Only listed history paths appear in Copy List for Agent. Transcript files may be your only record of a conversation. Worktree checks include registration, local branch references, Git status, file use and recent changes. Git may retain a missing-worktree record after a checkout moves to Trash.

## Apps

**Apps** lists apps in Applications and the user Applications folder. Uninstall and Updates omit Mole by default to match its own inventory. Right-click Refresh and choose Show Mole in Apps to include it. The Uninstall, Updates and Startup tabs each keep their scan during the session. Search accepts words in any order across the display name and bundle identifier. Startup also searches paths and service details.

### Startup snapshots

Startup expires saved permission states after seven days. For up to 30 days after the check, it can show previously recorded paths that still correspond to installed apps with signing metadata. Changed apps without a confirmed permission and expired records show “Refresh macOS startup records”. These rows offer Settings only and are excluded from both permission filters. A recorded team or signing identifier mismatch suppresses the row. Older snapshots without identity information can identify a path only.

If no records are usable, Startup lists bundled helpers. Right-click Refresh and choose Refresh macOS records to recheck them.

### Sorting and last use

Uninstall and Updates share their sort column and direction across launches. App Size and Installed start with the largest or most recently installed apps first. Name and Last Used start in ascending order. Use Refresh after changing installed apps or update preferences.

Last Used preserves subsecond timestamps and includes estimated activity from preference, container and Application Support folder modification dates when newer than the Spotlight launch record. If Spotlight has no launch record, Lykos also checks modification dates on known Chromium and editor cache directories using the app filename and internal bundle name. Activity does not prove a user opened the app. An app can show active now when a bundled widget is running. Last Used displays completed calendar units.

Menu bar utilities with sandbox preferences use the container modification date when Spotlight has no launch date, falling back to the preference timestamp if needed. When a sandbox preference file and a Spotlight launch date are both available, the launch date takes precedence over background preference writes. Undated apps appear last in ascending order and first in descending order. Intel indicates an Intel-only executable.

Top-level applications use their bundle filenames to distinguish apps with conflicting display names. When multiple installed apps use the same bundle identifier, the related files are locked against removal.

### Uninstall

Click a row to select an app and start sizing its related files. Expand the chevron to review the matched paths. The list also checks the macOS user cache directory. Shared group names come from the app’s signed entitlements. Group containers are listed without walking their contents.

VS Code and Cursor show editor caches, support folders and user data. IntelliJ IDEA Community Edition and JetBrains Toolbox show separate settings, log and cache folders. The review total counts each support folder once, even when individual cache folders are shown inside it. File counts include links and sockets, without following the links or counting their targets.

Additional locations for Android Studio, Sublime Text, Slack, Chrome, Brave, Teams and Office are read-only. The Brave profile stays unmeasured and locked. Shared groups, developer settings and extension folders are locked.

Selecting an app preselects eligible caches in Ready to remove. Deselect any cache to keep it. Settings, HTTP storage, cookies and application support are never selected automatically. Excluded paths stay locked. Select all in Needs review affects only eligible items in that section.

### Related data and safeguards

Uninstall stays disabled until the scan finishes, even if you scroll or filter the selected app out of view. Apple bundle data is shown for review and cannot be selected for removal. For Xcode, this includes companion service caches, developer extension folders and system preferences. For sandboxed apps it looks up Containers and Application Scripts for the app and its embedded extensions. Containers are shown as Unmeasured and locked to protect documents.

Scripts are optional. Matching folders under /Library/Application Support, including those for Apple apps, are locked because multiple apps may share them. VirtualBox user data, its web service launch item and companion preferences are also locked. Review totals include protected locations.

Only checked eligible items count toward removal. File counts and folder counts are measured alongside sizes, with the parent directory counted once. Under Needs review, use Select all or the individual checkboxes to include related files. Hover over a path for file and folder counts, or use the icons to copy it or reveal it in Finder. App data is selected separately and can include personal documents or preferences.

At confirmation you can ask selected apps to quit. Apps that stay open are skipped, along with their related data. Quick uninstall displays the completion report in the list.

### Updates

Updates downloads the [public Homebrew cask catalog](https://formulae.brew.sh/api/cask.json) and compares local app paths and version strings. The default catalog check sends no inventory.

Settings → General → Check Mac App Store versions is off by default. If enabled, scanning Updates also queries Apple with each receipt-bearing app’s bundle identifier and the region code. For up to 50 matched products it also checks their public App Store IDs in one request to Apple for the same region. A newer result must match both the bundle and product identifiers.

For identified App Store updates, Lykos also reads the matching public Mac product pages on apps.apple.com using the product ID and storefront. It accepts a newer current version only when the product, bundle, region and Mac platform match. A failed or unrecognized page leaves the prior catalog result intact. The App Store handles installation and final compatibility checks.

### App Store updates

Only receipt presence and the presence of App Store attributes are checked. Receipt contents stay on this Mac. A receipt without storefront metadata leaves the update status Unknown. A newer Apple result for such an app is available under Filter → More filters → Other matches. It stays out of bulk selection.

Open in App Store opens the product listing. Update in App Store opens the Store’s Updates page for multiple apps. When Lykos regains focus, it checks the installed versions of those apps and clears completed selections. The Store controls installation. Lykos remembers the Apps tab across launches and keeps update selections in memory until you refresh or quit.

### Reminders and compatibility

Expand an update with a chevron to read Apple’s release notes. Hover over a row or use its context menu to ignore reminders for that app. Filter → More filters → Ignored → Resume Updates restores it. Ignoring a reminder removes the app from bulk selection.

The Requires newer macOS filter lists releases whose published minimum OS exceeds the running version. Those releases stay out of bulk actions. A BlueStacks package migration links to the vendor, and Brave comparisons separate the Chromium engine version from the browser version. These are candidate updates only, since a name match does not establish compatibility, product edition or license eligibility.

The Installed Apps section shows apps with no known newer version, including unknown versions. Updates omits an unmatched copy if another copy with the same bundle identifier has an available update. Uninstall keeps both paths. Homebrew requires a verified local cask link.

### External and managed updates

External shows vendor-managed migrations and in-app update routes. Sublime Text opens the installed app for its own update check. Unmanaged casks need a recognized bundle identifier and catalog token pair to appear in bulk updates. Filter → More filters → Other matches also shows filename matches and ambiguous package revisions for WeChat and UTM, with a link to the developer for manual review.

An exact catalog build match resolves an extra packaging suffix without offering an update. The mapping is intentionally limited and additional products may require manual review. Select All applies only to available updates in the filtered list. Review updates includes all selected items, even those hidden by filters.

Update All starts a fresh review of the visible list. The review can download eligible installers to a folder you choose and verify their SHA-256 hashes against the catalog. Downloads are never launched automatically.

A separate confirmation offers Homebrew upgrades for managed casks whose local Caskroom link points to the selected app. Homebrew can update dependencies. Refresh after upgrading. Other updates link to the developer website or the App Store.

### Startup services

Startup separates apps with bundled login helpers from services in the user and shared Library folders. Load macOS records requests the registered background app list. macOS may require administrator approval. Lykos caches app paths, permission flags and the observation time locally for seven days. When available, it also records signing identifiers and team IDs.

If an app changes after a check, the same path and matching signing metadata allow a read-only “Refresh macOS startup records” row. This row has no permission indicator, editable switch or Enabled/Disabled filter membership. Changed apps without that match are omitted. Filter → More filters → Refresh macOS records updates this snapshot.

The Filter menu also opens Login Items. If unavailable, Lykos lists bundled helpers without inferring permission. Startup includes read-only entries for shared links and incomplete definitions. Running lists services running at scan time. Error shows nonzero last exit codes.

A missing executable is flagged separately. Hover for identifiers or exit codes. Product names are label-based hints, not verified identities. Right-click a service to copy its identifier or open Login Items.

Eligible personal and shared LaunchAgents and registered login helpers use the current login domain. Eligible system LaunchDaemons require confirmation and macOS administrator approval and affect all users. Lykos checks the definition, label, ownership and current override before applying a change and verifies the result. The switches do not stop running processes. Changes can take effect at the next login or restart.

Linked or incomplete services stay read-only. An unknown permission is shown with a settings icon. The Enabled filter includes definitions without a recorded disable override. Vendor-managed TeamViewer services appear without switches.

### Update batches, search and command-line tools

- **Managed app updates** stop at the first failure or unverified version. After an upgrade attempt, dismissing the review refreshes the app inventory, including any dependency changes. App and command-line updates share a single lock across windows. A stopped batch leaves previous changes in place.

- **Apps → Updates → Up to Date** groups apps with no supported update available on this Mac. Check the row for exceptions. A newer release may require a later macOS version. For discontinued entries the last catalog version can be newer than the installed copy. Neither case is eligible for bulk updates. UTM packaging revisions with the same app version remain visible under Other matches.

- **Apps search** opens with ⌘F and closes with Escape or Clear. Deleting all text leaves the field open and hides Clear. The query follows you between Uninstall, Updates and Startup and survives a visit to another tab. Updates and Startup each retain their own filter in the current window. Every word must match the app name or bundle identifier. Startup also checks service labels, product and publisher names, registration paths and executable paths. It uses the original path of linked registrations and the relative program for bundled agents. It excludes command arguments, generic service subtitles and exit messages. When no direct results match, letters can be separated as long as they occur in order, so “vrtlbx” finds VirtualBox. Sort controls stay available during search.

- **Apps → Uninstall → Command Line Tools** lists explicitly installed Homebrew formulae using local installation receipts. Mole is excluded. Expand the section or search for a tool by name. Sizes include runtime dependencies used by only that tool in the recorded inventory. Shared dependencies are omitted. The estimate can differ from space recovered. Selecting a tool adds it to the uninstall review. Homebrew removal requires a separate acknowledgment because it cannot be undone from Trash. Lykos checks the installed versions again and runs Homebrew without forcing removal. If Homebrew reports a failure, refresh the inventory before retrying. TeamViewer uses [the vendor’s uninstall instructions](https://www.teamviewer.com/en-us/global/support/knowledge-base/teamviewer-remote/download-and-installation/uninstall-teamviewer-remote-on-windows/) instead of direct app removal.

- **Command-line tools** appears in Apps → Updates when supported packages have updates. Expand the row to inspect current and available versions. The Homebrew filter includes outdated unpinned formulae and command-line casks with linked binaries. Standalone Codex appears when the local installation matches the expected release layout and a newer version is listed in the Homebrew catalog. The separate package Update All button reviews only the filtered tools and asks for confirmation. Homebrew may also upgrade dependencies. Standalone Codex uses its own updater. Lykos checks installed versions and refreshes the package list after each group. If a dependency changed a later selection or a version cannot be confirmed, the remaining updates stop for review. Earlier successful changes remain in place. Refresh to recheck installed versions. Checking for updates never launches an upgrade.

## App leftover alerts

More → Settings → General → App leftover alerts is off by default. When enabled, Lykos watches macOS filesystem events while it runs. It keeps an in-memory index of supported apps from /Applications and ~/Applications. A direct move to the current user’s ~/.Trash must match the indexed bundle and Info.plist identities. Lykos never lists the Trash, opens a trashed app’s files or catches up on past events. Turning alerts off stops the stream and closes pending reviews.

Eligible app moves arriving together share a prompt after 700 milliseconds without another matching event. New moves during an open review wait for the next prompt. Skip dismisses the entire prompt. Mute this app removes that app and its selections from the current review, leaving other choices intact. Only the muted bundle identifier is saved. Use Re-enable under Apps with leftover alerts turned off in General to receive future prompts. Review starts with no paths selected. Select individual paths and check their app identifiers in the confirmation sheet. Cancel returns to the review with those selections intact. Lykos rechecks every path against its own app before moving it to Trash. If a check or move fails, processing stops and the panel reports how many items moved. Earlier moves remain in Trash. Settings and support folders may contain documents or other data worth keeping. This feature always uses Trash even when permanent cache removal is enabled.

Only exact bundle identifier matches under ~/Library/Application Support and ~/Library/Preferences qualify. The support directory or preferences plist must be over 30 days old. A recently edited child can still exist in an old directory. Exclusions, installed apps sharing the vendor prefix, running or registered copies, restores, changed files, links and incomplete inventories can block a move. Reviews skip trees over 50,000 entries. Lykos does not run Homebrew or handle other volumes’ Trash. macOS privacy restrictions, missed events, moves before the index is ready and unsupported identifiers can prevent an alert. No additional permissions are requested by the watcher.

To exercise event delivery in a temporary fixture, run `LYKOS_TEST_REMNANT_EVENTS=1 ./test.sh`. This renames a synthetic bundle between test directories without enabling live alerts or touching the user’s Trash.

## Local updates

Open More → Check for Updates to compare this edition with local app bundles. By default Lykos checks the Releases folder beside the app. Choose Folder lets you select a different directory for this check. Lykos compares the bundle identifier, numeric version and build number. Settings → General → Receive beta updates opts into local previews. Use a version suffix such as `-beta.2` or set `LykosReleaseChannel` in the bundle metadata to `alpha`, `beta`, `preview` or `rc`. Stable versions outrank previews of the same version. Show in Finder reveals the newest matching candidate. This is a metadata comparison only. It does not verify the publisher, install a build or contact a release server. Use Apps → Updates for third-party software.

More → About Lykos shows the installed version and five rotating worlds. The information button opens the texture credits. Reduce Motion disables globe rotation.

## Optimize

**Optimize** runs only selected commands. Select checks replaces the selection with local inspections for memory pressure, broken command links, missing login items and agents, old saved windows, home folder ownership and access, mounted disk images, indexing, local snapshots and sleep assertions. These still require confirmation. Run periodic maintenance is separate and requires administrator approval to run daily, weekly and monthly scripts. It stays disabled on macOS installations without /usr/sbin/periodic. Canceling administrator authorization stops the queue.

An unavailable command is skipped, and a failed folder listing or unreadable disk-image inventory is reported separately from an empty result. Quit Mail and Messages before database compaction. Lykos checks for running apps again before each database. Login-item inspection uses the dated Apps → Startup snapshot if available. No records are changed.

Switching tabs and reopening Optimize details keeps your choices. Escape closes the top review first. In a run, selected tasks waiting their turn show Pending. The report separates failed commands from checks that found problems and database tasks that need attention. Choose Failed or Needs attention to select available tasks in that category for a further review.

No task runs until you confirm. Skipped includes unselected work and tasks left after a stop. Unavailable saved tasks stay visible but cannot be selected. Expand Details for output from the current session. Only the last run’s outcome labels, time and stop status survive relaunch. Clear report removes this summary. The separate operations log retains its aggregate counts.

Glitch fixes cover Spotlight, Notification Center, input switching and Universal Clipboard. Additional restarts cover the Dock, SystemUIServer and Control Center. These actions require confirmation and can interrupt the selected controls or sharing sessions. Stop after current task leaves the running command to finish. Copy Report copies the task outcomes without command output.

Under System maintenance, use the separate Review buttons for broken user launch agents pointing into missing app bundles, saved window states older than 90 days and malformed third-party preference files older than a day. Each button scans only its own category. These reviews are separate from Run selected tasks. Removing preferences can reset app settings. A separate disk image review offers normal ejection for read-only DMGs with one volume under /Volumes. Items are opt-in and checked again before moving.

New tasks check user command links, run Launch Services garbage collection, purge inactive memory with administrator approval and compact compatible idle Mail and Messages databases. SQLite compaction uses exclusive locking and integrity checks. Databases that rely on implicit row identifiers are skipped. Back up important data before maintenance.

The two Quick Look actions reset generated state. Other options check memory pressure, indexing, local snapshots, sleep assertions, disk integrity, Homebrew configuration and macOS updates. Some checks can take several minutes or contact their respective services.

## Analyze

**Analyze** opens a progressive treemap covering Applications, Library, /opt, /private/tmp and Users. Users covers your home folder and /Users/Shared on a standard setup. Other accounts are excluded. Whole Disk is limited to these locations. Analyze requests file allocations in batches on supported volumes. The home and Shared measurements appear together under Users while the scan is running. macOS may request access to the media library or other protected folders.

Cancel in Analyze stops the scan without answering a system permission prompt. An inaccessible root marks the result incomplete. A failed refresh preserves the previous measurement. Whole Disk and the home folder show the bytes measured so far while scanning. The ≥ symbol marks lower bounds.

Scan progress and partial measurements can change as new items are counted. Lykos skips dataless placeholders and marks the measurement incomplete. macOS may pause a scan for a permission decision. Cancel stops the review without answering a system prompt.

Click Whole Disk from a child folder to return to the last completed map in this window. Use Refresh to remeasure. Whole Disk compares only complete measurements of the same locations. Partial scans show a lower bound and leave the last complete comparison intact. Select keeps the map visible and shows locks for protected folders.

### Largest Files

Open Applications from the map to continue selecting there. Largest Files shows up to 30 large files outside app bundles and .Trash. Review is available there for eligible files you own under your home folder. Library, hidden paths, links, excluded paths and changed files are protected.

Lykos checks identity, allocation and whether a file is in use before moving it. Selecting a folder and a file inside it counts the folder once. After a nested move Lykos discards affected totals and remeasures. You can also measure a chosen folder.

### Folders and refresh

Use the Applications shortcut for a ranked app list. When Applications was the last folder measured, opening Analyze after relaunch scans it again. Right-click a breadcrumb to open it in Finder or copy its path. Right-click Refresh or empty space in the path bar to switch between Treemap and List, choose a folder, open Applications or go Back to Analyze.

Custom folders are never automatically reopened. Refresh keeps the previous results visible until the scan completes. Cancel returns to the prior scan. A refresh clears any pending selection. Zero-byte entries are omitted when fully measured.

Incomplete measurements remain visible. The ranked list and review sidebar mark partial sizes with About. If no parent estimate is available and the total changed, Previously shows the baseline size. Hover over it to see its date.

Folder rows show a chevron. Click a folder to drill down. Individual file rows show file length capped at the allocated size so sparse files do not inflate the total. Folders, app bundles and the selection estimate use allocated disk blocks. The Kind, Modified and Size breakdowns summarize the ranked list.

Smaller items under 1 MB can be expanded as a group. Select keeps the group collapsed until you expand it. Switching tabs keeps your expansion for that folder. Refresh collapses the group again. Click an ancestor in the path bar to go back.

### Snapshots and changes

On complete scans Lykos stores the date, total size and up to 300 hashed item identifiers with sizes for each of the last 24 folders. Each snapshot can also record up to 300 hashed component identifiers and sizes for files of at least 100 MB inside app bundles. Lykos keeps up to two daily snapshots per folder. Refreshes compare against the first measurement of the previous recorded day, or the first reading today when there is no earlier day. Changes of at least 1 MB appear below the affected names.

Click the change total to see large changed app components first, followed by other changed items. Each group is sorted by the magnitude of the change. A versioned framework can be matched across app updates when its path is unambiguous. Click a result to reveal it in Finder. The size bars use square-root scaling for readability.

### Selection and review

Used space accounts for macOS’s estimate of reclaimable storage when available. Select lets you check rows for review. Review opens a sidebar with the selected paths and sizes. This Folder returns to the breakdown without clearing your selection. Switching away and back also returns to the breakdown, preserving Select mode even with no rows checked.

Done or Escape clears the selection when no menu or dialog is open. Right-click a row to copy its path, reveal it in Finder or review an eligible item for Trash. In selection mode the same menu lets you select or deselect the row. Canceling a single-item confirmation restores the earlier selection. Analyze retains up to 256 hashed child directory paths with their filesystem identities, sizes and measurement dates to show the parent estimate when you revisit a folder.

## Status

**Status** refreshes hardware cards about once per second and the process list about every two seconds in the foreground. Inactive dashboard sampling slows to about five seconds. The menu bar label and open compact panel refresh about once per second. A quick reopen can show a panel snapshot less than two seconds old while fresh data arrives. The CPU card shows core count until a power interval is available.

The two views share process enumeration and power readings when open together. A quick return to the tab displays the last snapshot while fresh measurements load. After 15 seconds it waits for a new sample. Process actions and open inspectors are never restored.

Memory combines an app memory estimate (anonymous pages less purgeable pages), wired memory and compressed memory. Memory and swap use binary units. Click the pressure badge for app, wired and compressed memory and memory power. Right-click Memory for the expanded breakdown.

Network plots both directions on the same scale. Click Network to switch the main rate between download and upload across en interfaces. Click the connection badge for interface and proxy details, Wi-Fi generation, band, signal strength and link rate when available. The Thermal badge shows storage and Wi-Fi temperatures.

The Free Space badge shows read and write speeds. Right-click Free Space to compare immediately free space with the capacity macOS estimates is available for important usage, which may include reclaimable storage. The disk card alternates between used capacity and read/write rates every six seconds when counters are available. Disk rates aggregate reporting block devices. GPU availability depends on the driver.

Click anywhere on the Health card for hardware, OS details and uptime. Escape closes the details. Doctor shows the score deductions. The dashboard estimates low space below 20% free. The usage bar turns red at 85% used. The notification threshold is separate.

### Process inspector

Right-click a process row or click its ellipsis to open the actions menu. Click the row to inspect its parent, helpers, owner, thread count, elapsed time, launch service and launch reason when available, disk I/O, executable and working directory. Open Files shows the descriptor list capacity reported by macOS. Hover over the value for the actual descriptor count. Copy Summary uses the actual count.

Long application service labels show their final three components when ending with two numeric identifiers. Hover for the full label. For grouped rows the PID and initial details refer to the main process when identified, otherwise the largest member by measured memory. CPU and memory totals cover the whole group until you select a member. Copy Summary can include private paths, the parent chain and member names and PIDs.

Terminate and Force Quit require confirmation and are limited to regular foreground apps owned by the current user. Force Quit can lose unsaved work. The CPU bars show individual cores and the thermal card shows the peak over the last five minutes of viewing. The first CPU sample averages activity since boot.

### Process groups and resource usage

App rows group helpers by the responsible app reported by macOS when available, including external runtimes. A separate app bundle keeps its own group even when launched from another app. Nested helpers that report themselves as their own owner join the outer app when it has a single identifiable main process. Loaded older versions of frameworks remain separate.

The table sums physical footprints. When macOS withholds a reading, the dashboard checks the memory value from macOS top for the same PID and full executable name after checking that the process started before the snapshot. It refreshes that snapshot every 30 seconds while the dashboard is visible. If neither source supplies a match, it uses resident memory.

The default view includes the 100 largest groups by memory, pinned rows and processes with CPU activity in the latest sample. A small burst can round to 0.0% and still make a row visible for that sample. It omits Lykos itself. Right-click NAME and choose Show all processes to include Lykos and idle services.

App rows show distinct executable names beside their display names. Standalone widgets use the short process name from macOS. Process CPU uses changes in user and system time between samples when available, falling back to the system’s ps reading.

Search also checks hidden services, helper names and exact helper PIDs. For a protected service, Lykos can show the owner, parent PID, elapsed time, child count and executable if the PID and executable path match a read-only system listing. That fallback never authorizes a quit request. While the pointer is over the list, rows stay in place and matching processes keep updating their CPU, memory and power readings. Move the pointer outside the list to refresh membership and order.

The ellipsis on a process row opens actions to pin the row, inspect it, reveal it in Finder, copy its name or PID, or request a quit. Pins stay above the current sort order while the Status view is open. Terminate and Force Quit require confirmation and are available only for eligible apps owned by the current user. When the displayed PID belongs to a helper, use the inspector to review individual processes. Right-click the Name heading to open Activity Monitor.

A visible Status window keeps its normal update schedule when you work in another app. Lykos can reduce sampling when macOS reports the window as minimized, hidden or fully covered. The menu bar uses a native template image so macOS can dim the strip independently on each display.

CPU and GPU show average watts between samples when macOS provides energy counters. The GPU percentage in Status and the menu panel uses up to four readings per refresh. Missing readings are skipped and zero counts as idle. The CPU percentage uses the latest interval. Load labels average up to six refreshes.

Hover over Memory to see app, wired and compressed memory plus DRAM power when available. Click the CPU and GPU temperature badges for power and clock readings. The CPU panel also shows the hottest measured CPU sensor and the one-, five- and fifteen-minute load averages. The Health badge includes Neural Engine power when available. Unavailable energy readings are omitted.

Doctor and Status deduct three points after seven days of uptime. The threshold is estimated from a report at seven days and 18 hours. On the base M2, hover over CPU or GPU for average clock speeds during active time. PWR shows the macOS top power score for the app and its grouped helpers. Scores can exceed 100.

While Status is visible, power is sampled about every 29 seconds. Scores expire after 30 seconds. A measured zero is shown as zero. The grouped scores update as soon as each interval finishes. A dash means no matching sample is available. Free Space calculates read and write rates from the elapsed time between disk counter readings. If counters reset, rates clear until another valid interval is available. Hover over a value for a separate milliwatt estimate when energy counters are available. Energy and responsible-app lookups use optional system interfaces that may change across macOS releases. Missing system counters fall back to core information. These readings can differ from Activity Monitor. The health score is an independent estimate based on CPU, thermal state, memory pressure and free space. CPU and GPU temperatures and fan speed use read-only AppleSMC queries. Sensor keys vary across models. Missing readings show a dash.

## Temporary system controls

Both Status and the Tools panels offer these controls. They request administrator approval through macOS only after confirmation. No credentials are stored. Do not use a second fan controller at the same time.

- **Low Lag** asks macOS to bring down awdl0 for up to 30 minutes. This can interrupt AirDrop, AirPlay, Handoff and iPhone Mirroring. Stop Low Lag to restore AWDL. Lykos also requests restoration on Wi-Fi disconnect, observable network change and exit. Network identification can be limited by macOS privacy settings.

- Open **Settings → Tools → Fan & charging helper → Check**. Opening the sheet inspects support without registering a service or changing a device. Refresh discards old readings. Each write requires confirmation.

  - **Helper** supervises all manual fan modes. A previously installed service may need Repair before it accepts supervised sessions. Install requires a notarized Developer ID build in Applications, administrator approval and a compatible single fan. Check fan reads the registered service. Restore automatic ends its session. Repair and Uninstall first require the service to release its fan session. If repair removes the helper but cannot register it again, retry Install. If approval is pending, check Login Items & Extensions. The ad-hoc workspace build disables registration.

  - **Charging** can read a compatible, already configured [Batt](https://charlie0129.github.io/batt/usage/) service with non-root access on an Apple silicon notebook. Set 80%, charge to full once or resume the previous limit. A pre-existing supported limit such as 85% is preserved during the override. Turn limit off is available for any supported active limit after the override ends. A one-time full charge requires external power. Lykos rechecks the policy after a lost reply without repeating the change. Read the policy again after a restart. A policy reading does not measure the eventual charge. Opening [Battery settings](https://support.apple.com/en-mo/102338) is an independent option.

  - **Displays** uses DDC/CI via a running [BetterDisplay](https://betterdisplay.pro/guide/integration/cli-examples/) installation. On Apple silicon the app includes [m1ddc 1.3.4](https://github.com/waydabber/m1ddc/tree/v1.3.4) as a signed, unprivileged fallback when BetterDisplay is unavailable. Its [MIT license](Sources/ThirdParty/m1ddc/LICENSE) is included in the app. Display names come from macOS and the suffix identifies the selected display. Read power before choosing Power off or Wake. Keep another verified screen active. If the monitor stops responding, wake it with its physical button, refresh and read it again. This differs from covering a display with a black window.

- **Fan Cooling** requires the approved Lykos Fan Service, the signed Stats smc utility at its standard location and a supported single fan in automatic mode. Auto stops a Lykos session. Max requests the fan’s reported maximum for up to ten minutes. Cool uses a linear curve from 40% of maximum at 50°C to 100% at 75°C based on the hottest reported CPU or GPU sensor. It also respects the initial fan speed, target and minimum. By default it stops early when both dashboard readings drop below 50°C. Settings → Tools → End fan boost after cooling controls early termination. The ten-minute timeout remains in effect. It stops if temperature readings disappear. The signed utility is checked before use. No Stats helper service or Mole helper is called.

The app renews its fan lease every two seconds. The service requests automatic control on disconnect, before sleep, after ten seconds without renewal or on recovery of a previous lease. Zero or missing RPM readings trigger immediate recovery. After four seconds of spin-up, two consecutive readings below 30% of target also trigger recovery. The service keeps its recovery marker until it verifies automatic mode.

Low Lag and Fan Cooling run in temporary sessions. Lykos retains a verification flag across relaunch if it cannot confirm restoration. Check Again reads the current state without changing it. Dismissing a warning does not clear this flag. Restoration attempts and status checks can fail. If Lykos reports an unconfirmed restoration, verify automatic cooling in Stats or Wi-Fi availability in macOS before relying on it. Hardware changes were not exercised in development. The installed utility’s argument format was checked against [Stats’ command source](https://github.com/exelban/stats/blob/master/SMC/main.swift).

## Review controls

In Uninstall, Escape closes search first and then clears the selection. In Analyze, Escape dismisses an open menu or change list first. From Select or Review, Escape clears the selection and returns to the folder, just like Done. In Status, press Command-F to search by name or full PID. Escape or an outside click closes process details and preserves your search. Press Escape again to close search. When inspecting an individual helper, use the group name at the top of its details to return to the group. Copy Summary becomes available when the detail lookup finishes. For a protected service it includes the verified parent, child count, elapsed time and executable when available. In Clean → AI Cleanup & Care, open a chat or worktree age menu to see how many items and bytes each cutoff includes. Choosing an age lists matching items for review.

In Optimize, choose All and scroll to System maintenance. Click Review… beside Broken command links to inspect missing targets in ~/bin and ~/.local/bin. Check that external drives are mounted before deciding whether to move an individual link to Trash. Lykos checks the link and target again after confirmation.

## Verification

For the complete automated local release gate, run [verify-all.sh](verify-all.sh) on an Apple silicon Mac. It builds and replaces the Personal Edition image in `dist/`. It does not install the app or run interactive pointer tests.

```sh
./verify-all.sh
```

See [Development](DEVELOPMENT.md) for individual commands, generated files, exclusions and troubleshooting. [Architecture](ARCHITECTURE.md) maps the main code paths. Review [Safety](SAFETY.md) and [agent instructions](AGENTS.md) before modifying an operation.

For just the standard suite, run `./test.sh`. The standard suite uses disposable fixtures, injected operations and read-only system probes. It does not remove installed applications. The Awake tests use unlaunched process objects and simulated battery readings.

For a fresh checkout, run the [public verification suite](Acceptance/verify.py) with Python 3.9 or later. It rebuilds the tests, runs the standard checks, checks compiled translations and exercises mock services and offscreen interfaces. It checks the navigation focus rules, historical translation prefixes and synthetic inventory, update, startup and disk cases without private captures. Historical comparisons against another installed app and archived machine-specific readings are excluded.

```sh
python3 Acceptance/verify.py
```

Build 42 passed 258 regression checks and 27 mock groups locally. The [localization compiler](Localization/compile.swift) applies the Lykos name to both keys and translations across 837 labels in 11 languages. The [source table](Localization/labels.txt) retains the original wording for historical audit checks.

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

On the clean test Mac, copy the standalone [archive check](Acceptance/check-archive.sh) and run `bash check-archive.sh "/path/to/Lykos.zip" "$EXPECTED_SHA256" "$EXPECTED_TEAM_ID"`. Supply the SHA-256 digest of the final ZIP and the ten-character signing team ID from trusted release records. The script uses built-in macOS tools, extracts a temporary copy, verifies the app and helper, and requests Gatekeeper assessment. It does not install or launch the app. Keep the original downloaded ZIP for the separate first-launch test. The source-side release check still validates the stapled ticket.

### Interactive checks

Use `./pointer-test.sh --network --processes --repeat-health` on an idle desktop with Lykos open at Clean to repeat the Network to Health transition and eight Health open and close cycles. Each cycle checks nine points across the Health card before clicking its center. The network step switches tabs without starting a speed test.

For repeated live menu checks, compile with `swiftc Tests/MonitorTiming.swift -o .build/monitor-timing` and run `.build/monitor-timing --stress`. Start with the panel closed and the English CPU label enabled. This opens the panel 20 times and checks for a CPU reading within 600 ms each time. Add `--mole` to measure the reference.

For an optional real-pointer check, start a fresh copy of the workspace app on Clean, keep the moon enabled, grant Accessibility to the host running the test, and leave the keyboard and pointer idle. The test requires three seconds without input before activation and stops on a detected focus change. Run `./pointer-test.sh` for moon navigation, Settings and the exclusion manager.

Add `--reviews` when both Clean and AI have saved results. It checks that only shifted Command brackets switch tabs, opens both reviews, and tests Escape through AI back to Clean. Reopening saved results can trigger fresh read-only scans. Run `./pointer-test.sh --updates` to also fetch the public catalog and check bulk review.

The update check requires at least one available update. Add `--processes` to check Status badges, exact PID search, inspector dismissal and reversible row pins. Add `--network` to switch Network and Speed Test tabs without starting a speed test. Add `--settings` to check nested menus, Escape, tab shortcuts behind Settings and returning from the exclusions manager.

It opens the shortcut choices without assigning a key. Add `--optimize` to open the task list, select local checks, switch tabs, reopen the list, clear the selection and verify Escape. The test never starts maintenance. Add `--analyze` to scan Applications, select an app, review the sidebar and clear the selection without removing anything. With App Store lookups enabled, this test also contacts Apple for receipt-bearing apps.

## Project background

See the [changelog](CHANGELOG.md) for the release history and the [roadmap](ROADMAP.md) for proposed improvements.

Mole, Caffeine and Stats inspired Lykos. Lykos has its own bundle identifier and runs independently. Some controls require separate utilities. See [Temporary system controls](#temporary-system-controls) for prerequisites.

## License and security

Lykos source code is licensed under the [Apache License 2.0](LICENSE). See the [notices](THIRD_PARTY_NOTICES.md) for components and artwork. Review the [security policy](SECURITY.md) before reporting a vulnerability.

## Artwork

The [original](Design/Branding/Midnight-Wolf-1024.png) and [transparent](Design/Branding/Midnight-Wolf-Transparent-1024.png) PNGs are design assets. The build uses the packaged icon.

The [Midnight Wolf app icon](Assets/Lykos.icns) appears in Finder and the Dock. [WolfMark](Sources/WolfMark.swift) draws the monochrome mark used in the main window, About and menu bar.

Earth day and cloud maps, Moon, Mars, Mercury, Jupiter and Sun textures by [Solar System Scope](https://www.solarsystemscope.com/textures/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The app projects the maps onto rotating spheres with custom lighting and combines the Earth layers in a surface shader. [Earth cloud map](https://www.solarsystemscope.com/textures/download/2k_earth_clouds.jpg) © Solar System Scope.
