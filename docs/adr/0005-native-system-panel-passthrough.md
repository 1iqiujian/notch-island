---
status: accepted
---

# Native System Panel Passthrough and Badge-Only Notification Aggregation

Clicking custom-drawn System Status Widgets on the opaque Rewritten Status Bar (Wi-Fi, Battery, Clock, Control Center) triggers the underlying macOS native panels via `AXPress` rather than rebuilding Control Center / Wi-Fi / Bluetooth UIs, backed by an emergency Overlay Bypass hotkey. For notifications, Notch Island strictly aggregates application unread badges via CoreServices `StatusLabel` (matching FloatBar) and intentionally never scrapes macOS Notification Center banner text.

## Considered Options

- **Custom-built system control popovers (Wi-Fi networks, Bluetooth pairing, calendar)**: Rejected for V1 due to high maintenance cost and macOS system-permission edge cases when native Control Center panels are already live immediately underneath our overlay (per ADR-0001).
- **Scraping Notification Center banner text via Accessibility**: Rejected because macOS Notification Center's internal AX tree shifts across OS releases and displaying message previews in the notch introduces privacy exposure.

## Consequences

- Zero duplicated system settings UI while preserving 100% native macOS 26 Control Center, Wi-Fi, Battery, and Notification Center fidelity.
- Notification aggregation stays sub-millisecond, zero-privacy-risk, and resilient across macOS 26 point updates.
- Input Source remains directly toggleable or menu-backed, and the Overlay Bypass hotkey guarantees an escape hatch if any native top-bar item ever needs direct pointer access.
