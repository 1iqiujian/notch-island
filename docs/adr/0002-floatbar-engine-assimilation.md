---
status: accepted
---

# Assimilate FloatBar Engine Into Notch Island and Retire Standalone Floating Trigger

Notch Island directly assimilates the domain model and platform services pioneered in `/Users/jensen/dev/projects/tools/floatbar` (`AXExtrasMenuBar` discovery, off-main-actor Mirrored Menus, temporary `Cmd+Drag` reveal for notch-occluded popovers, on-demand `SCScreenshotManager` Live Strips, and CoreServices `StatusLabel` badge aggregation), replacing FloatBar as the single daily utility rather than running a standalone floating ball alongside it.

## Considered Options

- **Dual entry points (Notch Island + always-on floating ball)**: Rejected to avoid redundant floating chrome and duplicated background discovery/capture state.
- **Keep FloatBar separate**: Rejected because status bar tray management and notification badges are core responsibilities of the rewritten status bar and island drawer.

## Consequences

- Single process, single Accessibility/Screen Recording permission grant, and unified state persistence (stable order, hidden list, muted badges, live strip pins).
- FloatBar's existing Swift 6 domain/platform design (and empirical macOS 26.5.2 workarounds) serves as the verified baseline for the tray subsystem rather than being rewritten from scratch blindly.
