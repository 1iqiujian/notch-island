<p align="center">
  <img src="docs/assets/icon.png" width="112" height="112" alt="Notch Island App Icon" />
</p>

<h1 align="center">Notch Island</h1>

<p align="center">
  A native macOS liquid Dynamic Island anchored to the MacBook hardware notch — combining zero-Screen-Recording menu bar hiding, a File Shelf, and an AI / Terminal Task Capsule.
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-000000?style=flat-square&logo=apple" alt="macOS 26+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.2%20Zero%20Deps-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.2 Zero Dependencies" />
  <img src="https://img.shields.io/badge/Footprint-~27%20MB-2EA043?style=flat-square" alt="Footprint ~27 MB" />
  <img src="https://img.shields.io/badge/License-MITNC--1.0%20(NO%20CLAUDE)-blue?style=flat-square" alt="License MITNC-1.0 (MIT + NO CLAUDE)" />
</p>

---

## Key Features

### 1. 120Hz Liquid Notch & Bottom-Droplet Bubbles
- **Jelly Hover, Click-to-Unfurl**: Hovering the notch gives subtle cursor-coupled gelatinous feedback without annoying auto-expands. Clicking the notch (or dragging files onto it) unfurls the obsidian drawer smoothly from top to bottom at 120Hz ProMotion.
- **C² Signed Distance Field (`sminCubic`) Coalescence & Time-Reversed Spit-Out**: Every floating bubble (unread badge, system HUD, AI/terminal task) drops cleanly **beneath the physical notch**, keeping the native right menu bar completely uncluttered. Powered by a zero-allocation C² `sminCubic` SDF iso-contour solver (~`0.05 ms`/frame), droplets merge organically into the expanding island and spit back out as an exact mathematical time-reversal on collapse.
- **External Display Support**: Hugs the physical notch on built-in MacBook displays and adapts to a centered top obsidian pill on non-notched external monitors.

### 2. Zero-Screen-Recording Native Menu Bar Management
- **No Screen Recording Permission, No Purple Indicator Dot**: Uses a native expandable `NSStatusItem` invisible separator to tuck excess third-party status items behind the notch without linking `ScreenCaptureKit`. Native macOS clock, Control Center, and live telemetry strips (such as Stats) remain 100% native with zero color mismatch.
- **Visual Drag-and-Drop "Persistent Right Bar" with Draft Batch Apply**: Drag status icons or live strips between the **Persistent Right Bar** strip and the **Notch Island** tray with spring sibling shifting. Edits stay in a draft state until you click **Apply**, committing the minimum set of moves via a weighted-LIS reorder planner.
- **In-Place Mirrored Menus**: Click any tucked app icon inside the island to trigger its menu or switch directly to its window without disturbing the top bar.

### 3. Built-in File Shelf
- **Drop-to-Unfurl**: Dragging files or images from Finder or any app toward the notch automatically unfurls the **Shelf** tab to catch them.
- **Reference-Only & Screenshot Capture**: Stores lightweight file references without duplicating data on disk, automatically surfaces new macOS screenshots, supports dragging out or one-click **AirDrop**, clears automatically on relaunch, and allows pinning individual items to keep them across restarts.

### 4. AI & Terminal Task Capsule
- **First-Class Antigravity, Codex, and Terminal Support**: Ships with a bundled zero-dependency `notch-ctl` CLI (~6 ms warm start) and a local `0600` Unix domain socket, plus one-click hook installation/uninstallation for **Antigravity** and **Codex**.
- **Silent Running, Persistent Actionable Bubbles**: Running tasks appear quietly inside the Tasks tab without stealing visual focus. **Needs Attention**, **Failed**, and **Completed** tasks stay bubbled beneath the notch until you handle or dismiss them.
- **Jump Back & Direct Dismiss**: Left-click a task bubble to jump straight back to the originating app window or conversation thread; hover to reveal `×` or right-click to dismiss immediately.

### 5. Lean Footprint & Zero Third-Party Dependencies
- Pure native Swift 6.2 + AppKit + QuartzCore + SwiftUI with **zero third-party SwiftPM packages**.
- ~**27 MB** steady physical memory footprint and ~**0%** idle CPU (`CADisplayLink` pauses automatically when settled; badge polling pauses during system/display sleep).

---

## Requirements

- **OS**: macOS 26.0 (Tahoe) or later
- **Architecture**: Apple Silicon (`arm64`)
- **Toolchain**: Xcode / Swift 6.2+ command line tools

---

## Quick Start

### 1. Clone & Run Specs

```bash
git clone https://github.com/1iqiujian/notch-island.git
cd notch-island
swift run NotchIslandSpecs
```

### 2. Build, Sign & Install to `~/Applications`

```bash
zsh scripts/build-app.sh
open ~/Applications/NotchIsland.app
```

> **Build script options**:
> - `zsh scripts/build-app.sh --no-install`: Build and sign `dist/NotchIsland.app` without copying to `~/Applications`.
> - `NOTCHISLAND_SIGN_IDENTITY="Developer ID Application: ..."`: Sign with a custom certificate (defaults to local ad-hoc signing `-`).

### 3. First-Launch Permission Onboarding (Accessibility Only)

Notch Island does **not** require Screen Recording permission — only **Accessibility** permission to inspect and arrange menu bar status items:

1. If Accessibility is not yet granted at launch, a standalone onboarding panel appears automatically.
2. Click **Open Settings** to jump directly to *System Settings → Privacy & Security → Accessibility*. The onboarding panel automatically docks right beneath the System Settings window.
3. Drag the `NotchIsland.app` chip from the onboarding panel directly into the Accessibility list and enable it; the onboarding window dismisses automatically once granted.

---

## Usage Guide

### Basic Interactions

| Action | Behavior |
| --- | --- |
| Hover over the notch | Tactile jelly micro-squish feedback (no auto-expand) |
| Left-click the notch | Expand / collapse the Notch Island drawer |
| Press `Esc` or click outside | Collapse the drawer (when unpinned) |
| Pin button in drawer header | Keep the drawer pinned open |
| Drag files onto the notch | Auto-unfurl and switch to the **Shelf** tab |

### Managing Status Items & Persistent Right Bar

1. Click the notch to open the **Tray** tab:
   - Top strip (**Persistent Right Bar**): Items kept visible on the native macOS right menu bar.
   - Lower grid (**Notch Island**): Tucked third-party menu bar icons.
2. **Reordering & Pinning**:
   - Drag items into, out of, or within the Persistent Right Bar (neighboring items shift smoothly to make room).
   - Changes stay in draft mode so the menu bar never flickers mid-edit. Click **Apply** to commit all moves in one minimal batch (or **Cancel** to discard).
3. **Menus & Hiding**:
   - Click any tucked icon to trigger its menu or open its window; right-click to hide unwanted items (restorable anytime in settings).

### Interacting with Bottom Liquid Bubbles

- **Unread Notification Bubble** (automatically excludes apps already visible on the native right bar):
  - Single unread app: Click to jump straight to that app.
  - Multiple unread apps: Click to open an inline unread picker menu.
- **System HUD Bubble** (Volume / Brightness / Keyboard Backlight):
  - Drops out smoothly when pressing system media/brightness keys; click the volume bubble to toggle mute.
- **AI / Terminal Task Bubble**:
  - Left-click: Focus the source app window or deep-link straight to the active Antigravity/Codex thread.
  - Hover `×` or right-click: Dismiss the bubble immediately (the task record remains available in the **Tasks** tab).

### Using File Shelf

1. Drag files, folders, or images onto the notch to store references in the **Shelf** tab.
2. Newly captured macOS screenshots are added automatically for quick sharing.
3. Drag items straight out into messaging apps, browsers, or email; use item actions for **AirDrop**, pinning across relaunches, or clearing the shelf.

### Integrating AI Agents & Terminal Tasks

#### Option 1: One-Click Hooks for Antigravity & Codex (Recommended)

1. Open Notch Island → switch to the **Tasks** tab.
2. Enable the desired per-source toggles (`Antigravity`, `Codex`, `Terminal`).
3. Click **Install Hook** for Antigravity or Codex. Notch Island safely merges its hook entry into `~/.gemini/config/hooks.json` or `~/.codex/hooks.json` while preserving all existing user hooks and configuration, and supports clean one-click removal.

#### Option 2: Reporting Any Terminal Script via `notch-ctl`

The bundled CLI lives at `~/Applications/NotchIsland.app/Contents/MacOS/notch-ctl` (symlink it into your `PATH` for convenience):

```bash
ln -sf ~/Applications/NotchIsland.app/Contents/MacOS/notch-ctl ~/.local/bin/notch-ctl
```

Usage examples:

```bash
# 1. Start a task (quietly tracked in Tasks tab without bubbling)
notch-ctl start --id build-1 --source terminal --title "Release Build" --detail "swift build"

# 2. Request user attention (amber bubble beneath the notch)
notch-ctl attention --id build-1 --source terminal --title "Approval Needed" --detail "Push production image?"

# 3. Mark completed (green persistent bubble until dismissed)
notch-ctl done --id build-1 --source terminal --title "Release Build Done" --detail "Finished in 18s"

# 4. Mark failed (red failure bubble)
notch-ctl fail --id build-1 --source terminal --title "Release Build Failed" --detail "Exit code 1"
```

Supported flags:
- `--id <id>` (required): Unique task identifier; subsequent events with the same `id` update in place.
- `--source antigravity|codex|terminal`: Task source (defaults to `terminal`).
- `--title <text>` / `--detail <text>`: Display title and detail text.
- `--cwd <path>`: Working directory (defaults to current directory).
- `--url <deepLink>` / `--bundle <bundleID>` / `--pid <pid>`: Target deep link, bundle ID, or PID for click-to-focus.
- `--socket <path>`: Custom Unix socket path (defaults to `~/Library/Application Support/NotchIsland/task.sock`).

> Note: Make sure the **Terminal** source toggle is enabled in the **Tasks** tab before sending `terminal` events.

---

## Project Structure

```text
notch-island/
├── Package.swift                      # Swift 6.2 package manifest (zero external dependencies)
├── CONTEXT.md                         # Domain ubiquitous language & naming conventions
├── scripts/build-app.sh               # arm64 Release build, strip, strict codesign & atomic install
├── Resources/                         # Info.plist & symmetrical bottom-droplet AppIcon.icns
├── docs/adr/                          # Architecture Decision Records (ADR-0001 ~ ADR-0007)
├── Sources/
│   ├── NotchIslandDomain/             # Pure Swift domain models, 120Hz springs, C² SDF solver, LIS planner & hook editor
│   ├── NotchIslandApp/                # AppKit panel, 120Hz liquid canvas, native separator, Tray/Shelf/Tasks UI & socket server
│   └── NotchCtlCLI/                   # Lightweight CLI tool notch-ctl (hook adapter & task reporter)
└── Tests/
    └── NotchIslandSpecs/              # Unit specs for domain, physics, SDF topology, LIS planner & hook editing
```

---

## License

This project is licensed under the **[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)** (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`). See [LICENSE](LICENSE) for the full text.
