---
status: accepted
---

# Zero-Dependency Pure Swift 6 Foundation Inspired by Open-Source Patterns

We build Notch Island as a zero-dependency Swift Package Manager application (Swift 6 / AppKit / SwiftUI, targeting macOS 26+) structured directly on FloatBar's proven architecture, borrowing interaction patterns and macOS pitfall fixes from open-source references (`DynamicNotchKit`, `NotchDrop`, `boring.notch`, `topnotchers`) as design inspiration only—never as forked bases or third-party package dependencies.

## Considered Options

- **Fork `boring.notch` or `NotchDrop` and graft FloatBar inside**: Rejected because neither repo solves coupled right-bar overlay takeover, `boring.notch` is GPL-3.0 (copyleft viral licensing), and forking drags in Xcode project scaffolding and legacy macOS 13/14 workarounds.
- **Depend on `DynamicNotchKit` via SwiftPM**: Rejected because Notch Island tightly couples the center island window with the seamless right-bar overlay, custom hover/drag hit-testing, and window-level 26 layering; owning the compact `NSPanel` shell directly avoids fighting an external wrapper's lifecycle assumptions.

## Consequences

- Keeps fast Command Line Tools–only builds (`swift build` / `build-app.sh`, no full Xcode requirement), tiny memory footprint, and full control over macOS 26 compatibility.
- Clean license boundary with zero GPL contamination while still benefiting from empirically verified OSS techniques (Bezier notch curves, `NSSharingService` AirDrop shelf, `CGEventTap` media-key HUD, and Unix-socket agent hooks).
