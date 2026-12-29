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

        // JSON escapes keep the exact legacy keys in the fixture without restoring retired identifiers in source.
        let oldStateJSON = Data(#"""
            {
              "orderedIDs": ["com.example.bravo#idx:0", "com.example.alpha#idx:0"],
              "hiddenIDs": ["com.example.alpha#idx:0"],
              "mutedBadgeIDs": ["com.example.bravo#idx:0"],
              "pinnedRightBar\u0049Ds": ["com.example.bravo#idx:0"],
              "showsLeftBezel\u0042ackdrop": true,
              "liveStrip\u0049Ds": ["com.example.bravo#idx:0"],
              "suppressedLiveStrip\u0049Ds": ["com.example.alpha#idx:0"],
              "autoCaptureScreenshots": false,
              "pinnedShelfPaths": ["/tmp/image.png"],
              "isDrawerPinned": true,
              "isHUDInterceptionEnabled": false,
              "enabledTaskSources": ["codex", "terminal"]
            }
            """#.utf8)
        let decodedOldState = try? JSONDecoder().decode(NotchIslandState.self, from: oldStateJSON)
        check("Retired state keys are ignored and all current preferences are preserved", decodedOldState == NotchIslandState(
            orderedIDs: [bravo.id, alpha.id],
            hiddenIDs: [alpha.id],
            mutedBadgeIDs: [bravo.id],
            autoCaptureScreenshots: false,
            pinnedShelfPaths: ["/tmp/image.png"],
            isDrawerPinned: true,
            isHUDInterceptionEnabled: false,
            enabledTaskSources: [.codex, .terminal]
        ))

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

        // 120Hz Spring physics, subtle peak overshoot, and metaball pinch-off specs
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
        let bridgeSubmerged = LiquidBridgeProfile.compute(gap: -0.001, bubbleWidth: 110)
        let bridgeTouch = LiquidBridgeProfile.compute(gap: 0.001, bubbleWidth: 110)
        let bridgeMid = LiquidBridgeProfile.compute(gap: 3.5, bubbleWidth: 110)
        let bridgeNearSnap = LiquidBridgeProfile.compute(gap: 7.7, bubbleWidth: 110)
        let bridgeNarrow = LiquidBridgeProfile.compute(gap: 2.0, bubbleWidth: 54)
        check("Capillary bridge is C0-continuous across gap=0, pinches monotonically, tapers opacity before snap, and detaches cleanly",
              bridgeSubmerged != nil && bridgeTouch != nil && bridgeMid != nil && bridgeNearSnap != nil && bridgeNarrow != nil
                  && bridgeSubmerged!.isSubmerged && !bridgeTouch!.isSubmerged
                  && abs(bridgeSubmerged!.xTop - bridgeTouch!.xTop) < 0.05
                  && abs(bridgeSubmerged!.xAttach - bridgeTouch!.xAttach) < 0.05
                  && abs(bridgeSubmerged!.yAttachOffset - bridgeTouch!.yAttachOffset) < 0.05
                  && bridgeTouch!.neckHalfWidth > bridgeMid!.neckHalfWidth
                  && bridgeMid!.neckHalfWidth > bridgeNearSnap!.neckHalfWidth
                  && bridgeTouch!.opacity == 1.0 && bridgeNearSnap!.opacity < 0.6
                  && bridgeNarrow!.xAttach <= 27.0 && bridgeNarrow!.xTop <= 80.0
                  && LiquidBridgeProfile.compute(gap: 8.1, bubbleWidth: 110) == nil
                  && LiquidBridgeProfile.compute(gap: -25.8, bubbleWidth: 110) == nil)

        // Weighted LIS minimal right-bar reorder planner specs
        let statsID = StatusEntryID(bundleIdentifier: "eu.exelban.Stats", appName: "Stats", axIdentifier: "", itemIndex: 0)
        check("Order planner emits zero steps when already aligned",
              RightBarOrderPlanner.planMoves(
                  currentOrder: [alpha.id, bravo.id, statsID],
                  desiredOrder: [alpha.id, bravo.id, statsID],
                  widths: [alpha.id: 36, bravo.id: 36, statsID: 200]
              ).isEmpty)
        let swapWideSteps = RightBarOrderPlanner.planMoves(
            currentOrder: [alpha.id, statsID],
            desiredOrder: [statsID, alpha.id],
            widths: [alpha.id: 36, statsID: 200]
        )
        check("Order planner keeps wider Live Strip anchored and moves narrow icon around it",
              swapWideSteps == [RightBarReorderStep(sourceID: alpha.id, anchorID: statsID, placeRight: true)])
        let threeItemSteps = RightBarOrderPlanner.planMoves(
            currentOrder: [charlie.id, alpha.id, statsID],
            desiredOrder: [alpha.id, statsID, charlie.id],
            widths: [charlie.id: 36, alpha.id: 36, statsID: 200]
        )
        check("Order planner moves only out-of-order item in three-item permutation",
              threeItemSteps == [RightBarReorderStep(sourceID: charlie.id, anchorID: statsID, placeRight: true)])

        // M2 task sources, task lifecycle, and native hook adapters.
        let legacyState = try? JSONDecoder().decode(NotchIslandState.self, from: Data(#"{"isDrawerPinned":true}"#.utf8))
        check("Legacy state defaults to terminal-only task events", legacyState?.enabledTaskSources == [.terminal]
            && legacyState?.isDrawerPinned == true)

        let taskTime = Date(timeIntervalSince1970: 100)
        let enabledSources: Set<TaskSource> = [.terminal]
        var taskStore = TaskStoreState()
        check("Task events from disabled sources are ignored", !taskStore.apply(
            TaskEventPayload(id: "agy:disabled", source: .antigravity, status: .completed, timestamp: taskTime),
            enabledSources: enabledSources
        ) && taskStore.tasks.isEmpty)

        func applyTask(_ id: String, _ status: TaskStatus, at offset: TimeInterval = 0, pid: Int32? = nil) {
            taskStore.apply(
                TaskEventPayload(id: id, source: .terminal, status: status, sourcePID: pid,
                                 timestamp: taskTime.addingTimeInterval(offset)),
                enabledSources: enabledSources
            )
        }

        applyTask("running", .running)
        check("Running tasks stay listed without a bubble", taskStore.activeRunningCount == 1
            && taskStore.activeBubbleSummary(at: taskTime) == nil)
        applyTask("attention", .needsAttention)
        applyTask("failed", .failed, at: 1)
        applyTask("done", .completed, at: 2)
        let bubbleTime = taskTime.addingTimeInterval(3)
        let summary = taskStore.activeBubbleSummary(at: bubbleTime)
        check("Attention outranks newer failed and completed tasks", summary?.leadTask.id == "attention"
            && summary?.attentionCount == 1 && summary?.failedCount == 1 && summary?.completedCount == 1)
        taskStore.dismissBubble(for: "attention")
        check("Dismissing attention reveals the failed task and keeps the record", taskStore.activeBubbleSummary(at: bubbleTime)?
            .leadTask.id == "failed" && taskStore.tasks.contains { $0.id == "attention" })
        taskStore.dismissBubble(for: "failed")
        check("Completing a task keeps its bubble persistent until dismissed",
              taskStore.activeBubbleSummary(at: taskTime.addingTimeInterval(120))?.leadTask.id == "done"
              && taskStore.nextBubbleExpirationDate(after: bubbleTime) == nil)
        taskStore.dismissBubble(for: "done")
        check("Dismissing a completed bubble hides it while keeping the record in the list",
              taskStore.activeBubbleSummary(at: taskTime.addingTimeInterval(121)) == nil
              && taskStore.tasks.contains { $0.id == "done" && $0.status == .completed })

        applyTask("done", .running, at: 9)
        let restarted = taskStore.tasks.first { $0.id == "done" }
        check("Restarting a completed task resets its start and finish times", restarted?.status == .running
            && restarted?.startedAt == taskTime.addingTimeInterval(9) && restarted?.finishedAt == nil)
        applyTask("finished", .completed, at: 9)
        taskStore.clearFinished()
        check("Clearing finished tasks keeps running and attention records",
              Set(taskStore.tasks.map(\.id)) == ["running", "attention", "done"])

        taskStore = TaskStoreState()
        applyTask("exited", .running, at: 15, pid: 10)
        applyTask("timed-out", .running, pid: 20)
        applyTask("live", .running, at: 15, pid: 30)
        check("Pruning archives exited and timed-out tasks without a completion bubble",
              taskStore.pruneStaleRunning(now: taskTime.addingTimeInterval(25), maxIdle: 20) { $0 != 10 }
              && Set(taskStore.tasks.filter { $0.status == .completed }.map(\.id)) == ["exited", "timed-out"]
              && taskStore.activeRunningCount == 1
              && taskStore.activeBubbleSummary(at: taskTime.addingTimeInterval(25)) == nil)

        func antigravity(_ fields: String) -> TaskEventPayload? {
            let json = "{\"conversationId\":\"agy-test\",\(fields)}"
            return TaskHookAdapterParser.parseAntigravityHook(jsonData: Data(json.utf8), now: taskTime, sourcePID: 42)
        }

        let agyStart = antigravity(#""hookEventName":"SessionStart","workspacePaths":["/tmp/project"]"#)
        check("Antigravity SessionStart initializes a running conversation", agyStart?.status == .running
            && agyStart?.id == "agy:agy-test" && agyStart?.source == .antigravity
            && agyStart?.sourcePID == 42 && agyStart?.cwd == "/tmp/project")
        check("Antigravity PreInvocation is running", antigravity(#""hookEventName":"PreInvocation""#)?.status == .running)
        check("Antigravity asks for attention before ask_question",
              antigravity(#""hookEventName":"PreToolUse","toolCall":{"name":"ask_question"}"#)?.status == .needsAttention)
        check("Antigravity resumes running after ask_question",
              antigravity(#""hookEventName":"PostToolUse","toolCall":{"name":"ask_question"}"#)?.status == .running)
        check("Antigravity fully idle Stop completes the conversation",
              antigravity(#""hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","fullyIdle":true"#)?.status == .completed)
        check("Antigravity Stop keeps a conversation running while background work continues",
              antigravity(#""hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","fullyIdle":false"#)?.status == .running)
        check("Antigravity Stop reports an error as failed",
              antigravity(#""hookEventName":"Stop","terminationReason":"ERROR""#)?.status == .failed)
        check("Antigravity Stop requests attention at the invocation limit",
              antigravity(#""hookEventName":"Stop","terminationReason":"MAX_INVOCATIONS""#)?.status == .needsAttention)

        func codex(_ fields: String) -> TaskEventPayload? {
            let json = "{\"session_id\":\"thread-test\",\(fields)}"
            return TaskHookAdapterParser.parseCodexHook(jsonData: Data(json.utf8), now: taskTime, sourcePID: 42)
        }

        check("Codex SessionStart initializes a running thread", codex(#""hook_event_name":"SessionStart""#)?.status == .running)
        check("Codex UserPromptSubmit is running", codex(#""hook_event_name":"UserPromptSubmit""#)?.status == .running)
        check("Codex Bash tool use stays running",
              codex(#""hook_event_name":"PreToolUse","tool_name":"Bash""#)?.status == .running)
        check("Codex request_user_input tool use needs attention",
              codex(#""hook_event_name":"PreToolUse","tool_name":"request_user_input""#)?.status == .needsAttention)
        let codexStop = codex(#""hook_event_name":"Stop""#)
        check("Codex Stop completes the task and preserves its thread deep link", codexStop?.status == .completed
            && codexStop?.id == "codex:thread-test" && codexStop?.source == .codex
            && codexStop?.deepLinkURL == "codex://threads/thread-test")
        check("Codex Stop reports errors as failed",
              codex(#""hook_event_name":"Stop","stop_reason":"error","error":"Build failed""#)?.status == .failed)

        // All configuration fixtures are in memory.
        func jsonObject(_ data: Data?) -> [String: Any]? {
            guard let data else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        let cliPath = "/tmp/Notch Island's $test/notch-ctl"
        let expectedCLI = #"'/tmp/Notch Island'\''s $test/notch-ctl'"#
        let agyOriginal = Data(#"{"codex-guard":{"enabled":false,"Stop":[{"command":"other-guard","timeout":19}]},"metadata":{"version":2}}"#.utf8)
        let agyInstalled = try? HookConfigEditor.setAntigravityHookInstalled(true, in: agyOriginal, cliPath: cliPath)
        let agyRoot = jsonObject(agyInstalled)
        let agyConfig = agyRoot?["notch-island"] as? [String: Any]
        let agyHandler: [String: Any] = ["type": "command", "command": "\(expectedCLI) hook antigravity", "timeout": 3]
        let agyGroup: [String: Any] = ["matcher": "*", "hooks": [agyHandler]]
        let expectedAGY: [String: Any] = [
            "SessionStart": [agyHandler], "PreInvocation": [agyHandler], "Stop": [agyHandler],
            "PreToolUse": [agyGroup], "PostToolUse": [agyGroup]
        ]
        check("Antigravity uses flat lifecycle handlers and grouped tool handlers",
              agyConfig.map { NSDictionary(dictionary: $0).isEqual(to: expectedAGY) } == true)
        var agyUnrelated = agyRoot
        agyUnrelated?.removeValue(forKey: "notch-island")
        check("Antigravity installation keeps codex-guard and other keys intact",
              agyUnrelated.map { NSDictionary(dictionary: $0).isEqual(to: jsonObject(agyOriginal) ?? [:]) } == true
              && HookConfigEditor.isAntigravityHookInstalled(in: agyInstalled))
        check("Repeated Antigravity installation produces identical JSON", agyInstalled != nil
            && (try? HookConfigEditor.setAntigravityHookInstalled(true, in: agyInstalled, cliPath: cliPath)) == agyInstalled)
        let agyRemoved = try? HookConfigEditor.setAntigravityHookInstalled(false, in: agyInstalled, cliPath: cliPath)
        check("Antigravity uninstall removes only the Notch Island entry",
              jsonObject(agyRemoved).map { NSDictionary(dictionary: $0).isEqual(to: jsonObject(agyOriginal) ?? [:]) } == true
              && !HookConfigEditor.isAntigravityHookInstalled(in: agyRemoved))
        let agyDisabled = Data(#"{"notch-island":{"enabled":false,"Stop":[{"command":"notch-ctl hook antigravity"}]}}"#.utf8)
        let agyUnrelatedCommand = Data(#"{"notch-island":{"Stop":[{"command":"other-tool"}]}}"#.utf8)
        check("Antigravity detection requires an enabled group with a Notch Island command",
              !HookConfigEditor.isAntigravityHookInstalled(in: agyDisabled)
              && !HookConfigEditor.isAntigravityHookInstalled(in: agyUnrelatedCommand))
        let malformedConfig = Data(#"{"hooks":"#.utf8)
        check("Antigravity refuses to overwrite damaged JSON",
              (try? HookConfigEditor.setAntigravityHookInstalled(true, in: malformedConfig, cliPath: cliPath)) == nil)

        let emptyCodex = try? HookConfigEditor.setCodexHookInstalled(true, in: Data(), cliPath: cliPath)
        let codexHooks = jsonObject(emptyCodex)?["hooks"] as? [String: Any]
        let codexHandler: [String: Any] = ["type": "command", "command": "\(expectedCLI) hook codex", "timeout": 3]
        let codexGroup: [String: Any] = ["matcher": "*", "hooks": [codexHandler]]
        let codexEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]
        let expectedCodexHooks = Dictionary(uniqueKeysWithValues: codexEvents.map { ($0, [codexGroup]) })
        check("Codex installation on an empty file adds exactly one group for each required event",
              codexHooks.map { NSDictionary(dictionary: $0).isEqual(to: expectedCodexHooks) } == true
              && HookConfigEditor.isCodexHookInstalled(in: emptyCodex))
        check("Repeated Codex installation produces identical JSON", emptyCodex != nil
            && (try? HookConfigEditor.setCodexHookInstalled(true, in: emptyCodex, cliPath: cliPath)) == emptyCodex)
        do {
            let removed = try HookConfigEditor.setCodexHookInstalled(false, in: emptyCodex, cliPath: cliPath)
            check("Codex uninstall returns nil when only its own handlers remain", emptyCodex != nil && removed == nil)
        } catch {
            check("Codex uninstall returns nil when only its own handlers remain", false)
        }

        let codexOriginal = Data("""
            {"version":2,"hooks":{
              "SessionStart":[{"matcher":"resume","label":"keep","hooks":[
                {"type":"command","command":"my-hook codex","timeout":19},
                {"type":"command","command":"notch-ctl hook antigravity"}]}],
              "Notification":[{"matcher":"*","hooks":[{"type":"command","command":"other-hook"}]}],
              "UserPromptSubmit":[{"matcher":"custom","hooks":[{"type":"command","command":"initialize"}]}]
            }}
            """.utf8)
        let codexOldJSON = String(decoding: codexOriginal, as: UTF8.self)
            .replacingOccurrences(
                of: #"{"type":"command","command":"notch-ctl hook antigravity"}"#,
                with: #"{"type":"command","command":"notch-ctl hook antigravity"},{"type":"command","command":"/old/notch-ctl hook codex"}"#
            )
            .replacingOccurrences(
                of: #""hooks":{"#,
                with: #""hooks":{"OldEvent":[{"matcher":"*","hooks":[{"type":"command","command":"/old/notch-ctl hook codex"}]}],"#
            )
        let codexOldData = Data(codexOldJSON.utf8)
        let mixedCodex = try? HookConfigEditor.setCodexHookInstalled(true, in: codexOldData, cliPath: cliPath)
        let mixedHooks = jsonObject(mixedCodex)?["hooks"] as? [String: Any]
        check("Codex install replaces its old handlers and appends after user matcher groups",
              (mixedHooks?["SessionStart"] as? [[String: Any]])?.map { $0["matcher"] as? String } == ["resume", "*"]
              && (mixedHooks?["UserPromptSubmit"] as? [[String: Any]])?.map { $0["matcher"] as? String } == ["custom", "*"]
              && mixedHooks?["OldEvent"] == nil)
        let codexRemoved = try? HookConfigEditor.setCodexHookInstalled(false, in: mixedCodex, cliPath: cliPath)
        let codexOldRemoved = try? HookConfigEditor.setCodexHookInstalled(false, in: codexOldData, cliPath: cliPath)
        check("Codex uninstall preserves unrelated events, handlers, matcher metadata, and top-level data",
              [codexRemoved, codexOldRemoved].allSatisfy { data in
                  jsonObject(data).map { NSDictionary(dictionary: $0).isEqual(to: jsonObject(codexOriginal) ?? [:]) } == true
                      && !HookConfigEditor.isCodexHookInstalled(in: data)
              })
        check("Codex refuses damaged JSON or a malformed hooks container",
              (try? HookConfigEditor.setCodexHookInstalled(true, in: malformedConfig, cliPath: cliPath)) == nil
              && (try? HookConfigEditor.setCodexHookInstalled(true, in: Data(#"{"hooks":[]}"#.utf8), cliPath: cliPath)) == nil)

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
