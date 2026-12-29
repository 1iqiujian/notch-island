---
status: superseded by ADR-0007
---

# Partitioned Wallpaper-Matched Overlay Takeover: Center Island + Unified Right Status Bar

We take over the center notch area (Notch Island, level 27) and the right-hand status area (Rewritten Status Bar, level 26) while leaving macOS's native menu bar unhidden underneath and leaving the left App Menu Zone untouched. Crucially, the Rewritten Status Bar paints an **opaque wallpaper-matched backdrop** (sampled from the desktop/menu-bar background layers `windowLayer < 0`, falling back to `NSWorkspace.desktopImageURL`) with automatic light/dark ink adaptation—rather than a solid black strip—so the right bar visually unifies with the native left menu bar and lets the pure-black center Notch Island and its right-budding liquid bubbles stand out cleanly.

## Considered Options

- **Solid pure-black right status bar (initial M1 prototype)**: Rejected after live review because painting the entire right half black turns the MacBook notch into a lopsided half-black bezel, breaking visual unity with macOS 26's bright/translucent left menu bar and erasing the Dynamic Island silhouette.
- **Full-bar takeover (left + center + right)**: Rejected because mirroring complex foreground app menus (`AXMenuBar`) introduces latency, dynamic menu sync edge cases, and shortcut rendering mismatches.
- **System auto-hide + transparent custom bar (SketchyBar route)**: Rejected because hiding the native menu bar causes top-edge hover clashes requiring fragile private SkyLight APIs and hides native status windows that FloatBar's `ScreenCaptureKit` live strips and in-place popover triggers rely on.

## Consequences

- Native `NSMenu` dropdowns (level 101), window top safe areas, `AXExtrasMenuBar` discovery, and `ScreenCaptureKit` live captures remain 100% intact without disabling SIP.
- Because the right bar's backdrop is opaque sampled wallpaper pixels (zero alpha), underlying native layer-25 icons never bleed through as ghosts, yet visually the left and right sides of the notch form one seamless menu bar surface.
- Right-bar text, system symbols, and pinned Live Strips dynamically adapt between light and dark contrast based on sampled backdrop luminance.
- Pure-black budding liquid bubbles (`Notification Bubble` and `Status Capsule Bubble`) emerging to the right of the notch now pop with crisp contrast against the unified menu bar.
