---
status: accepted
---

# Native Menu Bar Separator Hiding Instead of Opaque Right-Bar Overlay

We retire the level-26 opaque wallpaper-overlay right status bar (superseding ADR-0001 and ADR-0006) and instead manage the real macOS 26 Tahoe menu bar natively via an invisible `NSStatusItem` wide spacer (`length = 10_000`, persisted with `autosaveName` and initial `NSStatusItem Preferred Position`, verified empirically on macOS 26.5.2 to allocate a 5016pt spacer that pushes all items to its left cleanly off-screen).

## Considered Options

- **Zero-Screen-Recording wallpaper crop overlay + transparent cutouts (ADR-0006)**: Tested live on macOS 26.5.2 and rejected because (a) macOS 26 Tahoe blends Display P3 dynamic wallpaper with a WindowServer 83pt top gradient (`layer -2147483602`), causing visible color mismatch against raw cropped `desktopImageURL`, and (b) cutouts break whenever third-party live strips shift position.
- **ScreenCaptureKit live capture overlay**: Rejected because polling ScreenCaptureKit keeps macOS's purple privacy indicator dot permanently lit.
- **System auto-hide menu bar + transparent custom bar**: Rejected because hiding the native menu bar causes top-edge hover clashes and hides native third-party live strips.

## Consequences

- **0% color mismatch**: Left and right sides of the notch are 100% genuine macOS 26 Tahoe native menu bar glass, dynamic wallpaper, native seconds clock, Control Center, and input source.
- **0 Screen Recording permission / 0 purple dot**: Only Accessibility permission is required.
- **100% freedom for any third-party Live Strip**: Stats, Surge, Clash, RunCat, or any custom menu bar item placed to the right of the separator renders natively at 120Hz sharpness anywhere the user arranges it.
- All icons pushed to the left of the separator remain live in `AXExtrasMenuBar` and are surfaced inside the obsidian Notch Island drawer (with in-place Mirrored Menus, two-zone drag-and-drop between **顶栏** and **灵动岛**, and temporary separator reveal for hidden custom popovers).
- Pressing `⌥⌘B` (or clicking the drawer's `↔` arrange button) immediately collapses the Notch Island drawer and shrinks the separator to a subtle `>` handle so the entire right bar (`x = 848..1512`) is unobstructed for native `⌘+Drag`.
- Cross-zone drag inside the drawer uses empirically verified macOS 26 ControlCenter-targeted teleport events (`windowID` `0x33` + `mouseEventWindowUnderMousePointer` + dual delivery to `.cgSessionEventTap` and `ControlCenter` PID) while temporarily marking `NotchIslandPanel` click-through—relocating even under-notch / off-screen icons across the separator in ~180ms with zero separator flicker. For items hard-unmounted off-bar by macOS 26's capacity cap (`y >= 60`, no layer-25 window), we write `NSStatusItem Preferred Position` and surface a transient one-click relaunch hint.
