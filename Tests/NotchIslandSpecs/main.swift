import Foundation
import NotchIslandDomain

@main
struct NotchIslandSpecsRunner {
    static func main() {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                passed += 1
                print("PASS \(name)")
            } else {
                failed += 1
                FileHandle.standardError.write(Data("FAIL \(name)\n".utf8))
            }
        }

        let alpha = entry("Alpha")
        let bravo = entry("Bravo")
        let charlie = entry("Charlie")
        let aardvark = entry("Aardvark")
        let clock = entry("Clock", width: 160, isSystem: true)
        let discovery = [charlie, clock, bravo, alpha]
        var state = NotchIslandState()
        check("First discovery sorts third-party entries", state.reconcile(discovered: discovery) == [alpha, bravo, charlie])
        check("Shuffled discovery preserves order", state.reconcile(discovered: discovery.reversed()) == [alpha, bravo, charlie])
        check("Closed apps leave the visible list", state.reconcile(discovered: [charlie, alpha]) == [alpha, charlie])
        check("Closed apps retain their stored slot", state.orderedIDs == [alpha.id, bravo.id, charlie.id])
        let reopenedBravo = entry("Bravo", pid: 99)
        let nextDiscovery = [aardvark, charlie, reopenedBravo, alpha]
        let expected = [alpha, reopenedBravo, charlie, aardvark]
        check("Relaunch fills the old slot and new IDs append", state.reconcile(discovered: nextDiscovery) == expected)

        state.hide(bravo.id)
        check("Hidden apps stay out of discovery results", state.reconcile(discovered: nextDiscovery) == [alpha, charlie, aardvark])
        state.unhide(bravo.id)
        check("Unhiding restores the old slot", state.reconcile(discovered: nextDiscovery) == expected)
        state.hide(alpha.id)
        state.hide(charlie.id)
        state.unhideAll()
        check("Unhiding all restores the entire order", state.reconcile(discovered: nextDiscovery) == expected)

        let delta = entry("Delta")
        let echo = entry("Echo")
        state.togglePinnedToRightBar(alpha.id)
        state.togglePinnedToRightBar(bravo.id)
        state.togglePinnedToRightBar(charlie.id)
        state.togglePinnedToRightBar(delta.id)
        check("Up to four entries can be pinned at once", state.pinnedRightBarIDs == [alpha.id, bravo.id, charlie.id, delta.id])
        state.togglePinnedToRightBar(echo.id)
        check("Pinning a fifth entry evicts the oldest", state.pinnedRightBarIDs == [bravo.id, charlie.id, delta.id, echo.id])
        check("Pinned entries use the pin order", state.pinnedRightBarEntries(from: nextDiscovery) == [reopenedBravo, charlie])
        state.hide(bravo.id)
        check("Hiding a pinned entry cancels its pin", !state.isPinnedToRightBar(bravo.id) && state.hiddenIDs.contains(bravo.id))
        state.togglePinnedToRightBar(bravo.id)
        check("Pinning a hidden entry makes it visible", state.isPinnedToRightBar(bravo.id) && !state.hiddenIDs.contains(bravo.id))
        state.togglePinnedToRightBar(charlie.id)
        state.togglePinnedToRightBar(delta.id)
        state.togglePinnedToRightBar(echo.id)
        check("Toggling existing pins removes them cleanly", state.pinnedRightBarIDs == [bravo.id])

        let wide = entry("Wide", width: 60)
        let narrow = entry("Narrow", width: 59.9)
        check("Live strips default on at 60 points", state.isLiveStrip(wide) && !state.isLiveStrip(narrow))
        check("System items stay ordinary icons by default", !state.isLiveStrip(clock))
        state.setLiveStrip(false, for: wide)
        state.setLiveStrip(true, for: narrow)
        check("Explicit live-strip preferences override width", !state.isLiveStrip(wide) && state.isLiveStrip(narrow))
        state.setLiveStrip(true, for: wide)
        state.setLiveStrip(false, for: narrow)
        check("Returning to width defaults clears overrides", state.liveStripIDs.isEmpty && state.suppressedLiveStripIDs.isEmpty)

        state.setShelfPathPinned(true, path: "/tmp/shelf/../image.png")
        state.setShelfPathPinned(true, path: "/tmp/./image.png")
        check("Shelf pins normalize paths and deduplicate aliases", state.pinnedShelfPaths == ["/tmp/image.png"])
        state.setShelfPathPinned(false, path: "/tmp/shelf/../image.png")
        check("Shelf unpinning uses the same normalization", state.pinnedShelfPaths.isEmpty)

        let builtIn = ActiveDisplayGeometry.compute(
            displayID: 1,
            screenFrame: EntryRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: EntryRect(x: 0, y: 64, width: 1512, height: 885),
            safeAreaTop: 32,
            auxiliaryTopLeft: EntryRect(x: 0, y: 950, width: 663, height: 32),
            auxiliaryTopRight: EntryRect(x: 848, y: 950, width: 664, height: 32)
        )
        check("Physical notch spans the gap between auxiliary areas", builtIn.hasPhysicalNotch && builtIn.notchWidth == 185)
        check("Physical right bar starts at the notch edge", builtIn.rightBarMinX == 848 && builtIn.rightBarWidth == 664)
        check("Physical bar covers the 33-point visible-frame gap", builtIn.barHeight == 33 && builtIn.barMinY == 949)

        let externalFrame = EntryRect(x: -1920, y: 120, width: 1920, height: 1080)
        let external = ActiveDisplayGeometry.compute(
            displayID: 2, screenFrame: externalFrame,
            visibleFrame: EntryRect(x: -1920, y: 120, width: 1920, height: 1056),
            safeAreaTop: 0, auxiliaryTopLeft: nil, auxiliaryTopRight: nil
        )
        check("External display centers a 168-point simulated notch", !external.hasPhysicalNotch
            && external.notchWidth == 168 && external.notchMidX == -960 && external.rightBarWidth == 876)
        check("External display uses the actual menu bar height", external.barHeight == 24 && external.barMinY == 1176)
        let autoHidden = ActiveDisplayGeometry.compute(
            displayID: 2, screenFrame: externalFrame, visibleFrame: externalFrame,
            safeAreaTop: 0, auxiliaryTopLeft: nil, auxiliaryTopRight: nil
        )
        check("External auto-hide falls back to a 28-point bar", !autoHidden.hasPhysicalNotch
            && autoHidden.barHeight == 28 && autoHidden.barMinY == 1172 && autoHidden.notchMidX == -960)

        check("HUD clamps out-of-range levels",
              HUDEvent(kind: .volume, value: -0.1).value == 0 && HUDEvent(kind: .brightness, value: 1.1).value == 1)
        let muted = HUDEvent(kind: .volume, value: 0.8, isMuted: true)
        check("Mute uses the muted text and speaker icon", muted.percentageText == "静音" && muted.symbolName == "speaker.slash.fill")
        check("Zero volume uses the slash icon and 0% text", HUDEvent(kind: .volume, value: 0).symbolName == "speaker.slash.fill"
            && HUDEvent(kind: .volume, value: 0).percentageText == "0%")
        check("Volume uses three icon ranges",
              [0.33, 0.34, 0.68].map { HUDEvent(kind: .volume, value: $0).symbolName }
                  == ["speaker.wave.1.fill", "speaker.wave.2.fill", "speaker.wave.3.fill"])
        check("Brightness switches icons at 45%", HUDEvent(kind: .brightness, value: 0.44).symbolName == "sun.min.fill"
            && HUDEvent(kind: .brightness, value: 0.45).symbolName == "sun.max.fill")
        check("Backlight uses an icon for off and another for on", HUDEvent(kind: .keyboardBacklight, value: 0).symbolName == "light.min"
            && HUDEvent(kind: .keyboardBacklight, value: 0.5).symbolName == "light.max")

        check("Empty, missing and zero badge labels are absent", [nil, " ", "0"].allSatisfy { NotificationBadge.parse($0) == .none })
        check("Badge labels parse counts, plus suffixes and dots", NotificationBadge.parse(" 42 ") == .count(42)
            && NotificationBadge.parse("99+") == .count(99) && NotificationBadge.parse("•") == .dot)
        check("Badge aggregation sums counts and ignores dots when a count exists",
              NotificationBadge.aggregate([.none, .count(2), .dot, .count(3)]) == .count(5))
        check("Badge aggregation preserves dots on their own", NotificationBadge.aggregate([.none, .dot]) == .dot
            && NotificationBadge.aggregate([.none, .count(-1)]) == .none)
        check("Large counts display as 99+", NotificationBadge.count(120).displayText == "99+")
        check("Nested helpers resolve to the enclosing app",
              AppBundlePath.enclosingAppPath("/Applications/Lark.app/Contents/Frameworks/Helpers/Lark Helper.app")
                  == "/Applications/Lark.app"
              && AppBundlePath.enclosingAppPath("/Applications/WeChat.app") == "/Applications/WeChat.app")
        check("AX badge formatting filters unread counts and generic noise",
              BadgeFormatter.badge(title: "42", description: "99+", appName: "Chat") == nil
              && BadgeFormatter.badge(title: " MENU ", description: "status", appName: "Chat") == nil)
        check("AX badge formatting preserves metrics with units",
              BadgeFormatter.badge(title: "button", description: "85%", appName: "Battery") == "85%")

        // 120Hz Spring physics, subtle peak overshoot, metaball pinch-off, and backdrop tone specs
        var unfurlSpring = Spring1D(value: 33, target: 190)
        var peakHeight = 33.0
        var settled = false
        for _ in 0..<240 {
            let moving = unfurlSpring.step(dt: 1.0 / 120.0, response: 0.37, dampingRatio: 0.70)
            peakHeight = max(peakHeight, unfurlSpring.value)
            if !moving {
                settled = true
                break
            }
        }
        check("Unfurl spring exhibits a subtle peak overshoot before settling",
              settled && peakHeight > 194.0 && peakHeight < 204.0 && unfurlSpring.value == 190.0)

        let dampedOffset = MotionCurves.rubberband(10, limit: 7)
        check("Rubberband resists smoothly inside its bound", dampedOffset > 0 && dampedOffset < 7)
        check("Metaball bridge narrows with gap and pinches off cleanly",
              (MotionCurves.metaballNeckHalfHeight(gap: 0, bubbleHeight: 26) ?? 0)
                  > (MotionCurves.metaballNeckHalfHeight(gap: 5, bubbleHeight: 26) ?? 0)
                  && MotionCurves.metaballNeckHalfHeight(gap: 9, bubbleHeight: 26) == nil)
        check("Backdrop tone switches ink cleanly around 0.56 luminance",
              MenuBarBackdropTone.fromLuminance(0.30) == .darkBackdropLightInk
                  && MenuBarBackdropTone.fromLuminance(0.78) == .lightBackdropDarkInk)

        // Native Passthrough Cutout specs (zero Screen Recording)
        let liveVisible = StatusEntry(
            id: StatusEntryID(bundleIdentifier: "eu.exelban.Stats", appName: "Stats", axIdentifier: "", itemIndex: 0),
            pid: 42, bundleIdentifier: "eu.exelban.Stats", appName: "Stats", itemIndex: 0,
            axIdentifier: "", axTitle: "", axDescription: "合并模块",
            frame: EntryRect(x: 904, y: 4, width: 200, height: 24),
            isOccludedByNotch: false, isSystemItem: false
        )
        let liveOccluded = StatusEntry(
            id: StatusEntryID(bundleIdentifier: "com.example.Hidden", appName: "Hidden", axIdentifier: "", itemIndex: 0),
            pid: 43, bundleIdentifier: "com.example.Hidden", appName: "Hidden", itemIndex: 0,
            axIdentifier: "", axTitle: "", axDescription: "",
            frame: EntryRect(x: 700, y: 4, width: 120, height: 24),
            isOccludedByNotch: true, isSystemItem: false
        )
        let liveColliding = StatusEntry(
            id: StatusEntryID(bundleIdentifier: "com.example.Overlap", appName: "Overlap", axIdentifier: "", itemIndex: 0),
            pid: 44, bundleIdentifier: "com.example.Overlap", appName: "Overlap", itemIndex: 0,
            axIdentifier: "", axTitle: "", axDescription: "",
            frame: EntryRect(x: 1180, y: 4, width: 180, height: 24),
            isOccludedByNotch: false, isSystemItem: false
        )
        let cutouts = RightBarCutout.compute(
            pinnedLiveEntries: [liveVisible, liveOccluded, liveColliding],
            geometry: builtIn,
            reservedRightWidth: 310
        )
        check("Cutout punches exact local hole for safe visible live strip and rejects occluded/colliding items",
              cutouts == [RightBarCutout(entryID: liveVisible.id, localMinX: 56, localWidth: 200)])

        print("NotchIslandSpecs: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    private static func entry(_ name: String, pid: Int32 = 21, width: Double = 24, isSystem: Bool = false) -> StatusEntry {
        let bundle = "com.example.\(name.lowercased())"
        return StatusEntry(
            id: StatusEntryID(bundleIdentifier: bundle, appName: name, axIdentifier: "", itemIndex: 0),
            pid: pid, bundleIdentifier: bundle, appName: name, itemIndex: 0,
            axIdentifier: "", axTitle: "", axDescription: "",
            frame: EntryRect(x: 100, y: 0, width: width, height: 24),
            isOccludedByNotch: false, isSystemItem: isSystem
        )
    }
}
