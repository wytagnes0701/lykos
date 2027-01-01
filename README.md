# <img src="docs/images/wolf.png" width="48" alt=""> Lykos

**Free up space, monitor performance and keep your Mac awake with one app.**

A free, native macOS utility for Apple silicon Macs running macOS 14 or later. No account or subscription required.

![macOS 14 or later](docs/images/macos.svg) ![Apple silicon](docs/images/chip.svg) ![Swift](docs/images/swift.svg) ![SwiftUI](docs/images/swiftui.svg) [![Apache 2.0 license](docs/images/license.svg)](LICENSE)
[![Documentation and conditional macOS checks](https://github.com/wytagnes0701/lykos/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/wytagnes0701/lykos/actions/workflows/macos.yml) [![Latest release](https://img.shields.io/github/v/release/wytagnes0701/lykos)](https://github.com/wytagnes0701/lykos/releases/latest)

[Features](#features) · [Dry-Run](#dry-run) · [Quick start](#quick-start) · [Documentation](#documentation) · [Credits](#credits)

[![Play the Lykos tour with sound. Silent preview of cleanup, disk usage, app management and the menu bar monitor.](docs/images/lykos-tour.webp)](https://wytagnes0701.github.io/lykos/)

**[Watch the 50-second tour with sound](https://wytagnes0701.github.io/lykos/)** · [Download 4K MP4 (24 MB)](https://raw.githubusercontent.com/wytagnes0701/lykos/main/docs/videos/lykos-tour.mp4) · [View the Clean screen](docs/images/overview.png)

See how to review a cleanup before deleting files, find large folders, manage apps and check system health from the menu bar.

## Features

| I want to… | Where to go |
| --- | --- |
| Check before deleting | [Dry-Run](#dry-run) previews the selection and shows which items are protected. |
| Find large files and folders | [Analyze](docs/USER_GUIDE.md#analyze) maps disk usage by size. |
| Reclaim disk space | [Clean](docs/USER_GUIDE.md#clean) groups caches, logs and developer files for review. |
| Review AI tool data | Click the Moon for [AI Cleanup](docs/USER_GUIDE.md#ai-tool-cleanup-and-care) to inspect caches, chats and worktrees. |
| Manage installed software | [Apps](docs/USER_GUIDE.md#apps) checks updates, reviews startup items and finds related files before uninstalling. |
| Run maintenance | [Optimize](docs/USER_GUIDE.md#optimize) lets you select tasks and review their results. |
| Investigate a slowdown | [Status](docs/USER_GUIDE.md#status) shows processes, resource usage and hardware readings. |
| Check connection speed | [Network](docs/USER_GUIDE.md#network-and-speed-test) tracks app traffic and runs a speed test. |
| Keep a render running | [Awake](docs/USER_GUIDE.md#awake) prevents idle sleep on a timer, with an optional low-battery stop. |

![Live menu bar showing CPU, RAM, GPU, SSD, upload and download](docs/images/menu-bar.gif)

[Menu bar](docs/USER_GUIDE.md#menu-bar) sample with fictional readings. Red shows upload and blue shows download.

## Dry-Run

Turn on **Dry-Run** in the window header before your first scan. Select items and preview the estimated space, protected files and active processes. [See a sample report](docs/images/dry-run.png) or open the [offline demo](docs/demo.html) in a browser.

Live cleanup moves eligible files to Trash by default. Lykos protects Unified Logs and asks for a second confirmation before permanent cache deletion. Scans may still request permissions or check for updates. [Review safety limits](docs/USER_GUIDE.md#scope-and-safety).

## Quick start

**1.1 · Build 42 · Personal Edition** ships as source. Quit any running copy before building. Install Xcode with the macOS SDK and command-line tools. Run these commands in Terminal.

```sh
git clone https://github.com/wytagnes0701/lykos.git
cd lykos
./build.sh
./verify-release.sh --local Lykos.app
LYKOS_SIMULATE=1 ./Lykos.app/Contents/MacOS/Lykos
```

This starts in Dry-Run. For a normal launch, quit the preview and run `open Lykos.app`. Locally signed builds cannot register the privileged cleanup or fan helpers.

## Documentation

- [Installation and upgrades](docs/INSTALLATION.md) · [Troubleshooting](docs/TROUBLESHOOTING.md)
- [User guide](docs/USER_GUIDE.md) · [Keyboard shortcuts](docs/SHORTCUTS.md)
- [Architecture diagram](ARCHITECTURE.md#application-architecture-diagram) · [Testing and release checks](docs/VERIFICATION.md)

[Development](DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md)

## Credits

Built with Swift, SwiftUI and SceneKit through vibe coding with GPT-6.3 Astra. Inspired by [Mole](https://github.com/tw93/Mole), [Caffeine](https://www.caffeine-app.net/) and [Stats](https://github.com/exelban/stats). Lykos runs independently of Mole and the `mo` CLI.

[Project background and artwork credits](docs/BACKGROUND.md) · Planet textures by [Solar System Scope](https://www.solarsystemscope.com/textures/) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)).

[Apache 2.0](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
