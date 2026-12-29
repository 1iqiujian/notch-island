---
status: superseded by ADR-0007
---

# Zero Screen Recording via Native Passthrough Cutouts for Right-Bar Live Strips

Notch Island drops `ScreenCaptureKit` completely—requiring only macOS Accessibility permission and never lighting macOS's purple Screen Recording privacy indicator dot. To display arbitrary third-party custom-drawn Live Strips (such as Stats, Surge, Clash, RunCat, or LyricsX) on the Rewritten Status Bar without coupling to any single app or capturing pixels across processes, the level-26 `RightStatusBarPanel` punches transparent, click-through **Native Passthrough Cutouts** over each pinned visible Live Strip's real-time `AXFrame`, letting the original Layer-25 status bar item shine through at native 120Hz sharpness while keeping all surrounding clutter hidden under an opaque zero-permission wallpaper backdrop (`NSWorkspace.desktopImageURL`).

## Considered Options

- **Keep `ScreenCaptureKit` (`SCScreenshotManager`) live capture**: Rejected because polling any `ScreenCaptureKit` API keeps macOS's purple privacy dot permanently lit, desensitizing users to real unauthorized screen recording and requiring an invasive Screen Recording permission grant.
- **Build custom native telemetry widgets coupled to Stats's metrics**: Rejected because the requirement is a generic mechanism for third-party live strips rather than coupling Notch Island to Stats's specific feature set.
- **On-demand capture only while expanded drawer is open**: Rejected as default because even brief ScreenCaptureKit calls still require Screen Recording permission and flash the purple privacy dot.

## Consequences

- Zero Screen Recording permission, zero purple dot (0 seconds/day), and zero cross-process pixel capture CPU/memory overhead.
- Any third-party live strip pinned to the right bar renders at native vector crispness and receives direct native clicks/hover/popovers at its Layer-25 coordinates.
- Inside the downward-expanded Notch Island drawer (where no Layer-25 window exists underneath), Live Strip apps appear as ordinary status icons (with optional `AXTitle` short text when exposed) and open their native popovers when clicked.
- Cutout placement follows the item's native Layer-25 X coordinate and automatically guards against colliding with the right-hand system status cluster.
