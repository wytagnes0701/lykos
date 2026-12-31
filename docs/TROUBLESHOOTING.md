# Troubleshooting

[Lykos](../README.md) / [User guide](USER_GUIDE.md)

## Build or launch fails

Use an Apple silicon Mac running macOS 14 or later. In Terminal, run `xcrun --find swiftc` and `xcrun --sdk macosx --show-sdk-path`. If either fails, check the selected command-line tools in Xcode settings. Run the [build commands](INSTALLATION.md#build-and-run) from the folder containing `build.sh`. Quit other copies before rebuilding.

## A scan is incomplete

Check **System Settings → Privacy & Security** for the copy you are running. Rebuilding or moving the app can change its permissions. Grant only the access you need, quit Lykos and scan again. An inaccessible folder can appear incomplete. Never assume it is empty.

## Files remain after cleanup

[Dry-Run](USER_GUIDE.md#dry-run) only previews the operation. In a live cleanup, active apps, exclusions or files that changed after review can prevent a move. Quit the relevant app, scan again and review the new selection. Files moved to Trash still occupy space until Trash is emptied. Check its contents before deciding what to keep.

## Fan or privileged cleanup controls are unavailable

The [Personal Edition](INSTALLATION.md#personal-edition-disk-image) is locally signed. Full Disk Access cannot enable privileged helpers. Keep automatic fan control enabled. For supported configurations, see [temporary system controls](USER_GUIDE.md#temporary-system-controls).

## The window closed but Lykos is still running

Open the menu bar item and choose Quit Lykos. Check the [shortcut settings](SHORTCUTS.md) if ⌘Q only closes the window.

## The preview shows plain text

Switch to Markdown Preview in your editor. For the menu animation and cleanup example, open [the offline demo](demo.html) in a browser. For the [architecture diagram](../ARCHITECTURE.md), use a Mermaid-capable viewer.

## A problem persists

Record your build, macOS version and the step that failed. Use fictional examples and remove private paths, logs, process names and device identifiers before sharing a report.
