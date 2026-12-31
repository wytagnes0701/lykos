# Installation and upgrades

[Lykos](../README.md) / Installation and upgrades

[Build and run](#build-and-run) · [Upgrading from Burrow Next](#upgrading-from-burrow-next)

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

The default build is ad hoc signed for local use. Rebuilding may cause macOS to ask for permissions again. Check that the entry in System Settings refers to the copy you are running. Moving an ad hoc build to Applications alone cannot enable privileged helpers. See [release checks](VERIFICATION.md#release-checks) for distribution requirements.

### Personal Edition disk image

On an Apple silicon Mac running macOS 14 or later with Xcode installed, run these commands from the project root.

```sh
./build-personal.sh
./Acceptance/personal-dmg.sh
```

The builder stages a separate copy, forces ad hoc signing even when a release identity is configured, and leaves any running app untouched. The second command verifies the checksum, mounts the image read-only, checks the app and installer contents, then ejects the image.

Transfer both files in `dist/` to your other Mac. From the folder containing them, run `shasum -a 256 -c Lykos-1.1-Build42-Personal.dmg.sha256`. Compare the hash with the original on your build Mac if the transfer channel is untrusted.

Open the image and follow [首次開啟授權指南](../Personal/首次開啟授權指南.txt). Quit any previous copy and drag the app to Applications. Back up the old version yourself before replacing it. This build is locally signed and has no Apple notarization. macOS may block it. Only use [Apple’s Open Anyway option](https://support.apple.com/en-us/102445) for a known, trusted copy. Full Disk Access is optional and does not enable FanService or CleanService. Regular cleaning, Analyze, Awake, Network and Dry-Run remain available.

## Upgrading from Burrow Next

Build 42 renames Burrow Next to **Lykos**. The new filename means Finder can keep both apps in the same folder.

1. Quit Burrow Next from its menu bar. Closing the window may leave it running.
2. Install `Lykos.app` and open it. Keep the previous copy as a backup until you have checked your settings.
3. Check Login Items and any Dock shortcuts for the old path. If macOS requests access again, select the new copy in System Settings.

Lykos retains the bundle ID `local.burrow.Cleaner.Next`, service identifiers and preference keys to preserve settings, traffic history and recovery records. It reads the previous operations log until it creates `~/Library/Logs/Lykos/Operations.log`. The original log stays in place.

Use `LYKOS_SIMULATE=1` for previews and `LYKOS_SIGN_IDENTITY` for release signing. The previous `BURROW_SIMULATE=1` and `BURROW_SIGN_IDENTITY` variables still work.
