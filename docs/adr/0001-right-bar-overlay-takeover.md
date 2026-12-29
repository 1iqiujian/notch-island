---
status: accepted
---

# Partitioned Overlay Takeover: Center Island + Rewritten Right Status Bar, Native Left App Menu Preserved

We take over only the center notch area (Notch Island) and the right-hand status area (Rewritten Status Bar) using an opaque overlay panel at window level 26 (`CGWindowLevelForKey(.statusWindow) + 1`), while leaving macOS's native menu bar unhidden underneath and leaving the left App Menu Zone untouched.

## Considered Options

- **Full-bar takeover (left + center + right)**: Rejected because mirroring complex foreground app menus (`AXMenuBar`) introduces latency, dynamic menu sync edge cases, and keyboard-shortcut rendering mismatches across pro apps.
- **System auto-hide + transparent custom bar (SketchyBar route)**: Rejected as the primary architecture because hiding the native menu bar causes top-edge hover clashes requiring fragile private SkyLight APIs, and hides/offscreens native status windows that FloatBar's `ScreenCaptureKit` live strips and in-place popover triggers rely on.
- **Center island only without rewriting the right bar**: Rejected because the goal is to replace and unify the cluttered right-hand system/app status bar rather than leaving it duplicated alongside the island.

## Consequences

- Native `NSMenu` dropdowns (level 101), window top safe areas, `AXExtrasMenuBar` discovery, and `ScreenCaptureKit` live captures remain intact without disabling SIP.
- Covered regions on the right bar must use an opaque backing (such as a continuous notch-black strip or sampled solid backing) so macOS 26's translucent native menu bar items do not bleed through visually.
- Left-side app menus stay 100% native with zero compatibility overhead.
