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

        let liquidSolver = LiquidFieldSolver()
        let submergedSol = liquidSolver.solve(LiquidFieldParams(
            notchHalfWidth: 92.5, notchHeight: 33, notchTopRadius: 8, notchBottomRadius: 11,
            bubbleFlatHalf: 4, bubbleCenterY: 31, bubbleRadius: 12, hasBubble: true,
            smoothRadius: 18, neckFocus: 16
        ))
        let connectedNeckSol = liquidSolver.solve(LiquidFieldParams(
            notchHalfWidth: 92.5, notchHeight: 33, notchTopRadius: 8, notchBottomRadius: 11,
            bubbleFlatHalf: 14, bubbleCenterY: 50, bubbleRadius: 13, hasBubble: true,
            smoothRadius: 18, neckFocus: 18
        ))
        let detachedSol = liquidSolver.solve(LiquidFieldParams(
            notchHalfWidth: 92.5, notchHeight: 33, notchTopRadius: 8, notchBottomRadius: 11,
            bubbleFlatHalf: 40, bubbleCenterY: 53.5, bubbleRadius: 13, hasBubble: true,
            smoothRadius: 8, neckFocus: 36
        ))
        check("C2 liquid SDF solver stays a single unified loop while merging/necking and splits cleanly across the saddle",
              submergedSol.isConnected && submergedSol.detachedLoop == nil && submergedSol.notchChain.count >= 20
                  && connectedNeckSol.isConnected && connectedNeckSol.detachedLoop == nil && connectedNeckSol.notchChain.count >= 24
                  && !detachedSol.isConnected && (detachedSol.detachedLoop?.count ?? 0) >= 16
                  && abs((submergedSol.notchChain.first?.x ?? 0) - 92.5) < 0.25
                  && abs((submergedSol.notchChain.last?.x ?? 0) + 92.5) < 0.25)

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

        // Coexisting multi-bubble stack ordering and overflow folding specs
        let agyCompleted = TaskRecord(
            id: "agy:1", source: .antigravity, title: "notch-island", detail: "已完成",
            status: .completed, startedAt: taskTime, updatedAt: taskTime.addingTimeInterval(10),
            finishedAt: taskTime.addingTimeInterval(10)
        )
        let codexAttention = TaskRecord(
            id: "codex:1", source: .codex, title: "codex-task", detail: "等待确认",
            status: .needsAttention, startedAt: taskTime, updatedAt: taskTime.addingTimeInterval(5)
        )
        let terminalFailed = TaskRecord(
            id: "term:1", source: .terminal, title: "build", detail: "失败",
            status: .failed, startedAt: taskTime, updatedAt: taskTime.addingTimeInterval(8),
            finishedAt: taskTime.addingTimeInterval(8)
        )
        let wechatUnread = UnreadAppBubbleItem(
            entryID: alpha.id, dedupKey: "/Applications/WeChat.app", appName: "微信",
            badge: .count(2), updatedAt: taskTime.addingTimeInterval(20)
        )
        let feishuUnread = UnreadAppBubbleItem(
            entryID: bravo.id, dedupKey: "/Applications/Lark.app", appName: "飞书",
            badge: .count(5), updatedAt: taskTime.addingTimeInterval(15)
        )
        let mailUnread = UnreadAppBubbleItem(
            entryID: charlie.id, dedupKey: "/System/Applications/Mail.app", appName: "邮件",
            badge: .dot, updatedAt: taskTime.addingTimeInterval(12)
        )

        let agyThenWechat = BubbleStackSnapshot(items: [.task(agyCompleted), .unread(wechatUnread)])
        check("Newer unread message rises to front of stack while coexisting with completed AI task",
              agyThenWechat.isStackable && agyThenWechat.hiddenStackCount == 1
              && agyThenWechat.items.map(\.id) == ["unread:/Applications/WeChat.app", "task:agy:1"])

        let mixedOverflow = BubbleStackSnapshot(items: [
            .task(agyCompleted), .unread(mailUnread), .unread(wechatUnread),
            .task(terminalFailed), .unread(feishuUnread), .task(codexAttention)
        ])
        check("Stack ranks attention > failed > newest routine notifications and folds overflow past 4",
              mixedOverflow.visibleItems.map(\.id) == [
                  "task:codex:1", "task:term:1",
                  "unread:/Applications/WeChat.app", "unread:/Applications/Lark.app"
              ]
              && mixedOverflow.overflowItems.map(\.id) == [
                  "unread:/System/Applications/Mail.app", "task:agy:1"
              ]
              && mixedOverflow.hiddenStackCount == 5)

        var multiTaskStore = TaskStoreState()
        multiTaskStore.apply(
            TaskEventPayload(id: "agy:1", source: .antigravity, status: .completed, timestamp: taskTime),
            enabledSources: [.antigravity, .codex]
        )
        multiTaskStore.apply(
            TaskEventPayload(id: "codex:1", source: .codex, status: .needsAttention, timestamp: taskTime.addingTimeInterval(1)),
            enabledSources: [.antigravity, .codex]
        )
        multiTaskStore.apply(
            TaskEventPayload(id: "agy:2", source: .antigravity, status: .running, timestamp: taskTime.addingTimeInterval(2)),
            enabledSources: [.antigravity, .codex]
        )
        check("actionableBubbleTasks returns every non-running non-dismissed task in priority order",
              multiTaskStore.actionableBubbleTasks(at: taskTime.addingTimeInterval(3)).map(\.id) == ["codex:1", "agy:1"])

        // Cropped task bubble title formatting & resolved title update specs
        let longCJKTask = TaskRecord(
            id: "agy:long", source: .antigravity, title: "灵动岛标签页切换失灵分析", detail: "已完成",
            status: .completed, startedAt: taskTime, updatedAt: taskTime
        )
        check("CJK task titles crop compactly with source prefix",
              longCJKTask.compactBubbleText == "AGY·灵动岛标签页…")
        let compositeTitleTask = TaskRecord(
            id: "agy:comp", source: .antigravity, title: "notch-island · 优化通知气泡体验", detail: "已完成",
            status: .completed, startedAt: taskTime, updatedAt: taskTime
        )
        check("Composite folder-prompt titles surface the prompt segment in bubbles",
              compositeTitleTask.compactBubbleText == "AGY·优化通知气泡…")
        let genericFallbackTask = TaskRecord(
            id: "agy:fallback", source: .antigravity, title: "Antigravity 对话", detail: "已完成",
            status: .completed, startedAt: taskTime, updatedAt: taskTime
        )
        check("Generic fallback titles retain compact status label",
              genericFallbackTask.compactBubbleText == "AGY 完成")
        check("updateResolvedTitle updates task title cleanly for sidebar enrichment",
              multiTaskStore.updateResolvedTitle(for: "agy:1", title: "灵动岛标签页切换失灵分析")
              && multiTaskStore.tasks.first(where: { $0.id == "agy:1" })?.title == "灵动岛标签页切换失灵分析")

        // Unread bubble dismissal watermark (temporary dismiss without swallowing new messages)
        var unreadDismiss = UnreadBubbleDismissalTracker()
        let wxKey = "/Applications/WeChat.app"
        unreadDismiss.dismiss(key: wxKey, badge: .count(3))
        check("Dismissed unread app stays hidden while count is unchanged",
              unreadDismiss.isDismissed(key: wxKey, currentBadge: .count(3)))
        check("Unchanged poll does not re-surface dismissed app",
              unreadDismiss.reconcile(liveBadges: [wxKey: .count(3)]).isEmpty
              && unreadDismiss.isDismissed(key: wxKey, currentBadge: .count(3)))
        check("Decreasing unread count ratchets watermark downward while staying hidden",
              unreadDismiss.reconcile(liveBadges: [wxKey: .count(1)]).isEmpty
              && unreadDismiss.isDismissed(key: wxKey, currentBadge: .count(1)))
        check("New message after partial read (3 -> 1 -> 2) immediately re-surfaces bubble",
              unreadDismiss.reconcile(liveBadges: [wxKey: .count(2)]) == [wxKey]
              && !unreadDismiss.isDismissed(key: wxKey, currentBadge: .count(2)))
        unreadDismiss.dismiss(key: wxKey, badge: .dot)
        check("Dismissed dot stays hidden on dot and re-surfaces when upgraded to count",
              unreadDismiss.isDismissed(key: wxKey, currentBadge: .dot)
              && unreadDismiss.reconcile(liveBadges: [wxKey: .count(1)]) == [wxKey]
              && !unreadDismiss.isDismissed(key: wxKey, currentBadge: .count(1)))
        unreadDismiss.dismiss(key: wxKey, badge: .count(2))
        check("Clearing all unread messages resets baseline so next dot surfaces",
              unreadDismiss.reconcile(liveBadges: [:]).isEmpty
              && !unreadDismiss.isDismissed(key: wxKey, currentBadge: .dot))

        // Built-in system monitor models, formatting, heat thresholds & state persistence
        check("Compact network rate formatter scales K/M/G cleanly without jitter",
              SystemMonitorSnapshot.formatCompactRate(0) == "0K"
              && SystemMonitorSnapshot.formatCompactRate(500) == "0K"
              && SystemMonitorSnapshot.formatCompactRate(420_000) == "420K"
              && SystemMonitorSnapshot.formatCompactRate(2_400_000) == "2.4M"
              && SystemMonitorSnapshot.formatCompactRate(34_200_000) == "34M"
              && SystemMonitorSnapshot.formatCompactRate(1_250_000_000) == "1.2G")

        let calmSnap = SystemMonitorSnapshot(cpuPercent: 22, temperatureCelsius: 48, memoryPercent: 60, diskPercent: 70)
        let warmTempSnap = SystemMonitorSnapshot(cpuPercent: 25, temperatureCelsius: 86, memoryPercent: 89, diskPercent: 89)
        let criticalSnap = SystemMonitorSnapshot(cpuPercent: 90, temperatureCelsius: 91, memoryPercent: 90, diskPercent: 90)
        check("Overall heat respects enabled metrics and only enters critical red at 90%+",
              calmSnap.overallHeat(enabledMetrics: SystemMonitorMetric.defaultEnabled) == .calm
              && warmTempSnap.overallHeat(enabledMetrics: [.cpu]) == .calm
              && warmTempSnap.overallHeat(enabledMetrics: [.cpu, .memory, .disk, .temperature]) == .warm
              && criticalSnap.overallHeat(enabledMetrics: [.cpu]) == .critical
              && criticalSnap.overallHeat(enabledMetrics: [.memory]) == .critical
              && criticalSnap.overallHeat(enabledMetrics: [.disk]) == .critical
              && criticalSnap.overallHeat(enabledMetrics: [.temperature]) == .critical)

        check("Percentage color gradient stays calm below 50% and steps cleanly every 5% with red starting at 90%",
              SystemMonitorSnapshot.percentColorStep(for: 0) == 0
              && SystemMonitorSnapshot.percentColorStep(for: 49.9) == 0
              && SystemMonitorSnapshot.percentColorStep(for: 50.0) == 1
              && SystemMonitorSnapshot.percentColorStep(for: 55.0) == 2
              && SystemMonitorSnapshot.percentColorStep(for: 70.0) == 5
              && SystemMonitorSnapshot.percentColorStep(for: 85.0) == 8
              && SystemMonitorSnapshot.percentColorStep(for: 89.9) == 8
              && SystemMonitorSnapshot.percentColorStep(for: 90.0) == 9
              && SystemMonitorSnapshot.percentColorStep(for: 95.0) == 10
              && SystemMonitorSnapshot.temperatureColorStep(for: 54.0) == 0
              && SystemMonitorSnapshot.temperatureColorStep(for: 90.0) == 9)

        let rightRoomy = SystemMonitorSpaceStatus.evaluate(
            placement: .rightOfNotch,
            screenMinX: 0, screenMaxX: 1512, notchMinX: 663, notchMaxX: 848,
            capsuleWidth: 190, leftOccupiedRightEdge: nil, rightOccupiedLeftEdge: 1249
        )
        let rightCrowded = SystemMonitorSpaceStatus.evaluate(
            placement: .rightOfNotch,
            screenMinX: 0, screenMaxX: 1512, notchMinX: 663, notchMaxX: 848,
            capsuleWidth: 190, leftOccupiedRightEdge: nil, rightOccupiedLeftEdge: 1000
        )
        let leftCrowded = SystemMonitorSpaceStatus.evaluate(
            placement: .leftOfNotch,
            screenMinX: 0, screenMaxX: 1512, notchMinX: 663, notchMaxX: 848,
            capsuleWidth: 190, leftOccupiedRightEdge: 520, rightOccupiedLeftEdge: nil
        )
        check("System monitor placement space check gates crowded sides with exact width explanation",
              rightRoomy.fits && rightRoomy.availableWidth == 385
              && !rightCrowded.fits && rightCrowded.availableWidth == 136
              && rightCrowded.refusalMessage.contains("136pt") && rightCrowded.refusalMessage.contains("190pt")
              && !leftCrowded.fits && leftCrowded.availableWidth == 127)

        var expireStore = TaskStoreState()
        let tBase = Date(timeIntervalSince1970: 5_000)
        expireStore.apply(
            TaskEventPayload(id: "agy:live-chat", source: .antigravity, status: .completed, title: "当前对话", timestamp: tBase),
            enabledSources: [.antigravity]
        )
        let flashDeadline = tBase.addingTimeInterval(2.5)
        check("Active-session arrival sets transient 2.5s bubble flash that auto-dismisses on schedule",
              expireStore.hasPersistentActionableBubble(for: .antigravity, at: tBase)
              && expireStore.setBubbleExpiration(flashDeadline, for: "agy:live-chat")
              && !expireStore.hasPersistentActionableBubble(for: .antigravity, at: tBase)
              && expireStore.nextBubbleExpirationDate(after: tBase) == flashDeadline
              && expireStore.actionableBubbleTasks(at: tBase.addingTimeInterval(1.0)).count == 1
              && expireStore.actionableBubbleTasks(at: flashDeadline).isEmpty)

        var monitorState = NotchIslandState()
        check("Legacy state defaults system monitor to left of notch with all 5 metrics",
              decodedOldState?.systemMonitorPlacement == .leftOfNotch
              && decodedOldState?.enabledSystemMonitorMetrics == SystemMonitorMetric.defaultEnabled
              && monitorState.systemMonitorPlacement == .leftOfNotch)
        for metric in [SystemMonitorMetric.temperature, .memory, .disk, .network, .cpu] {
            monitorState.toggleSystemMonitorMetric(metric)
        }
        check("Toggling metrics preserves at least one active metric",
              monitorState.enabledSystemMonitorMetrics == [.cpu])

        // Status discovery candidate filtering & race-free incremental/full merge specs
        check("Discovery filter skips system agents, XPCs, WebKit, and Electron renderer workers",
              StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.apple.controlcenter",
                  bundlePath: "/System/Library/CoreServices/ControlCenter.app",
                  appName: "控制中心"
              )
              && StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.apple.WebKit.WebContent",
                  bundlePath: nil,
                  appName: "Cockpit Tools Web Content"
              )
              && StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.apple.dock.external.extra.arm64",
                  bundlePath: "/System/Library/CoreServices/Dock.app/Contents/XPCServices/com.apple.dock.external.extra.arm64.xpc",
                  appName: "Dock Extra (cmux.app)"
              )
              && StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.tencent.flue.helper.renderer",
                  bundlePath: "/Applications/WeChat.app/Contents/MacOS/WeChatAppEx.app/Contents/Frameworks/Helpers/WeChatAppEx Helper (Renderer).app",
                  appName: "WeChatAppEx Helper (Renderer)"
              ))
        check("Discovery filter preserves LSUIElement apps, regular apps, and tray helpers like Lark Helper",
              !StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.electron.lark.helper",
                  bundlePath: "/Applications/Lark.app/Contents/Frameworks/Lark Framework.framework/Versions/147/Helpers/Lark Helper.app",
                  appName: "Lark Helper"
              )
              && !StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: "com.Snipaste",
                  bundlePath: "/Applications/Snipaste.app",
                  appName: "Snipaste"
              )
              && !StatusDiscoveryFilter.shouldSkipDiscovery(
                  bundleIdentifier: nil,
                  bundlePath: nil,
                  appName: "swift-frontend"
              ))

        let liveAlpha = entry("Alpha", pid: 101)
        let dyingBravo = entry("Bravo", pid: 102)
        let freshCharlie = entry("Charlie", pid: 103)
        let prunedList = StatusDiscoveryMerger.removeEntries(in: [liveAlpha, dyingBravo], forPIDs: [102])
        check("Incremental removal drops terminated PIDs immediately",
              prunedList == [liveAlpha])
        let addedList = StatusDiscoveryMerger.replaceEntries(in: prunedList, forPID: 103, with: [freshCharlie])
        check("Incremental upsert adds newly discovered PID entries without clobbering others",
              addedList == [liveAlpha, freshCharlie])
        let mergedFull = StatusDiscoveryMerger.mergeFullScan(
            scanned: [liveAlpha, dyingBravo],
            current: addedList,
            livePIDs: [101, 103],
            incrementalGenerations: [103: 5],
            scanStartGeneration: 4
        )
        check("Full scan merge drops already-terminated zombies and preserves fresher incremental PID discoveries",
              mergedFull == [liveAlpha, freshCharlie])
        let settledCharlie = StatusEntry(
            id: freshCharlie.id, pid: 103, bundleIdentifier: freshCharlie.bundleIdentifier,
            appName: "Charlie", itemIndex: 0, axIdentifier: "", axTitle: "", axDescription: "",
            frame: EntryRect(x: -4100, y: 4, width: 32, height: 24),
            isOccludedByNotch: true, isSystemItem: false
        )
        let mergedWithFullCharlie = StatusDiscoveryMerger.mergeFullScan(
            scanned: [liveAlpha, settledCharlie],
            current: addedList,
            livePIDs: [101, 103],
            incrementalGenerations: [103: 5],
            scanStartGeneration: 4
        )
        check("Full scan merge prefers scanned entries when the newer PID is already included in the full scan",
              mergedWithFullCharlie == [liveAlpha, settledCharlie])

        let larkHelperEntry = StatusEntry(
            id: StatusEntryID(bundleIdentifier: "com.electron.lark.helper", appName: "Lark Helper", axIdentifier: "", itemIndex: 0),
            pid: 2190,
            bundleIdentifier: "com.electron.lark.helper",
            appBundlePath: "/Applications/Lark.app/Contents/Frameworks/Lark Framework.framework/Versions/147/Helpers/Lark Helper.app",
            appName: "Lark Helper",
            itemIndex: 0, axIdentifier: "", axTitle: "", axDescription: "",
            frame: EntryRect(x: -3840, y: 4, width: 36, height: 24),
            isOccludedByNotch: true, isSystemItem: false
        )
        check("Status entry matches enclosing host app even when tray icon belongs to a nested helper bundle",
              larkHelperEntry.matchesApplication(bundlePath: "/Applications/Lark.app", bundleIdentifier: "com.electron.lark")
              && !larkHelperEntry.matchesApplication(bundlePath: "/Applications/WeChat.app", bundleIdentifier: "com.tencent.xinWeChat")
              && liveAlpha.matchesApplication(bundlePath: nil, bundleIdentifier: "com.example.alpha"))

        // Outside-click classifier specs (transparent canvas passthrough, Dock layer-20, popovers & menus)
        let ownPID: Int32 = 8000
        let islandWinNum = 9001
        let ownCanvas = ScreenWindowHit(windowNumber: islandWinNum, ownerPID: ownPID, layer: 27, width: 660, height: 360)
        let ownMenu = ScreenWindowHit(windowNumber: 9002, ownerPID: ownPID, layer: 101, width: 220, height: 280)
        let dockOverlay = ScreenWindowHit(windowNumber: 200, ownerPID: 25614, ownerName: "Dock", layer: 20, width: 1512, height: 982)
        let wonderBoxPopover = ScreenWindowHit(
            windowNumber: 301, ownerPID: 57962, ownerAppBundlePath: "/Applications/WonderBox.app",
            layer: 3, width: 340, height: 420
        )
        let wonderBoxMain = ScreenWindowHit(
            windowNumber: 302, ownerPID: 57962, ownerAppBundlePath: "/Applications/WonderBox.app",
            layer: 0, width: 960, height: 700
        )
        let larkMainPopover = ScreenWindowHit(
            windowNumber: 303, ownerPID: 2047, ownerAppBundlePath: "/Applications/Lark.app",
            layer: 8, width: 280, height: 320
        )
        let nativePopupMenu = ScreenWindowHit(windowNumber: 304, ownerPID: 9999, layer: 101, width: 200, height: 240)
        let topMenuBarStrip = ScreenWindowHit(windowNumber: 305, ownerPID: 25079, ownerName: "Window Server", layer: 24, width: 1512, height: 33)

        check("Click inside transparent padding of island canvas over a normal app window collapses the drawer",
              !OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [ownCanvas, dockOverlay, wonderBoxMain],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: 57962,
                  triggeredAppBundlePath: "/Applications/WonderBox.app",
                  screenWidth: 1512,
                  screenHeight: 982
              ))
        check("Click inside triggered app's floating popover underneath Dock layer-20 keeps the drawer open",
              OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [ownCanvas, dockOverlay, wonderBoxPopover, wonderBoxMain],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: 57962,
                  triggeredAppBundlePath: "/Applications/WonderBox.app",
                  screenWidth: 1512,
                  screenHeight: 982
              ))
        check("Click inside helper-matched app popover or native popup menu extending outside the drawer keeps it open",
              OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [dockOverlay, larkMainPopover],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: 2190,
                  triggeredAppBundlePath: "/Applications/Lark.app/Contents/Frameworks/Helpers/Lark Helper.app",
                  screenWidth: 1512,
                  screenHeight: 982
              )
              && OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [nativePopupMenu, wonderBoxMain],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: nil,
                  triggeredAppBundlePath: nil,
                  screenWidth: 1512,
                  screenHeight: 982
              )
              && OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [ownMenu, wonderBoxMain],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: nil,
                  triggeredAppBundlePath: nil,
                  screenWidth: 1512,
                  screenHeight: 982
              ))
        check("Click on empty top menu bar outside the drawer collapses the drawer",
              !OutsideClickClassifier.shouldKeepDrawerOpen(
                  windowsUnderPoint: [topMenuBarStrip],
                  ownPID: ownPID,
                  ignoredOwnWindowNumbers: [islandWinNum],
                  triggeredPID: nil,
                  triggeredAppBundlePath: nil,
                  screenWidth: 1512,
                  screenHeight: 982
              ))

        // Dual closed-body C2 liquid SDF fission & coalescence specs (System Monitor capsule <-> detail card)
        let dualSolver = DualLiquidFieldSolver()
        let fusedDual = dualSolver.solve(DualLiquidFieldParams(
            topCenterX: 160, topCenterY: 16.5, topHalfWidth: 92, topHalfHeight: 13, topRadius: 13,
            bottomCenterX: 160, bottomCenterY: 84, bottomHalfWidth: 112, bottomHalfHeight: 52, bottomRadius: 15,
            smoothRadius: 19.0, neckCenterX: 160, neckFocus: 66
        ))
        let splitDual = dualSolver.solve(DualLiquidFieldParams(
            topCenterX: 160, topCenterY: 16.5, topHalfWidth: 92, topHalfHeight: 13, topRadius: 13,
            bottomCenterX: 170, bottomCenterY: 145, bottomHalfWidth: 146, bottomHalfHeight: 105, bottomRadius: 16,
            smoothRadius: 6.0, neckCenterX: 160, neckFocus: 66
        ))
        let fusedTopY = fusedDual.unifiedLoop?.map(\.y).min() ?? 999
        let fusedBotY = fusedDual.unifiedLoop?.map(\.y).max() ?? 0
        let splitTopMaxY = splitDual.topLoop?.map(\.y).max() ?? 999
        let splitBotMinY = splitDual.bottomLoop?.map(\.y).min() ?? 0
        check("Dual liquid SDF fuses capsule underside without bulging the top edge and splits cleanly past the saddle",
              fusedDual.isConnected
              && (fusedDual.unifiedLoop?.count ?? 0) >= 24
              && abs(fusedTopY - 3.5) < 0.25 && fusedBotY > 130.0
              && !splitDual.isConnected
              && (splitDual.topLoop?.count ?? 0) >= 16
              && (splitDual.bottomLoop?.count ?? 0) >= 20
              && splitTopMaxY < splitBotMinY)

        // Tray multi-select batch management & individual unhide specs
        var batchState = NotchIslandState()
        _ = batchState.reconcile(discovered: [alpha, bravo, charlie, clock])
        let mutedAll = batchState.batchToggleBadgeMute(for: [alpha.id, bravo.id])
        check("Batch mute mutes all selected entries when any is unmuted",
              mutedAll && batchState.isBadgeMuted(alpha.id) && batchState.isBadgeMuted(bravo.id) && !batchState.isBadgeMuted(charlie.id))
        let unmutedAll = batchState.batchToggleBadgeMute(for: [alpha.id, bravo.id])
        check("Batch mute restores all selected entries when every selected entry is already muted",
              !unmutedAll && !batchState.isBadgeMuted(alpha.id) && !batchState.isBadgeMuted(bravo.id))
        let hidBatch = batchState.batchToggleHidden(for: [alpha.id, charlie.id])
        check("Batch hide hides selected entries and exposes them in stable order via hiddenEntries",
              hidBatch
              && batchState.reconcile(discovered: [alpha, bravo, charlie, clock]) == [bravo]
              && batchState.hiddenEntries(discovered: [alpha, bravo, charlie, clock]) == [alpha, charlie])
        let unhidSingle = batchState.batchToggleHidden(for: [alpha.id])
        check("Batch unhide restores an individual hidden entry without disturbing other hidden entries",
              !unhidSingle
              && batchState.reconcile(discovered: [alpha, bravo, charlie, clock]) == [alpha, bravo]
              && batchState.hiddenEntries(discovered: [alpha, bravo, charlie, clock]) == [charlie])

        // Zero-teleport offscreen L/R routing + self-learning in-place menu strategy, popover anchoring & contrast specs
        check("Visible native right-bar items always forward direct left and right clicks",
              TrayClickPlanner.plan(isVisibleOnNativeRightBar: true, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: true, rightClick: false)
                  == .nativeDirectClick(rightClick: false)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: true, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: true, rightClick: true)
                  == .nativeDirectClick(rightClick: true))
        check("Unlearned mounted hidden items always use zero-teleport offscreen direct clicks without hijacking action buttons",
              TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: false, rightClick: false)
                  == .offscreenDirectClick(rightClick: false)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: false, rightClick: true)
                  == .offscreenDirectClick(rightClick: true)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: false, isLearnedStaticMenuButton: false, rightClick: false)
                  == .offscreenDirectClick(rightClick: false)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: false, isLearnedStaticMenuButton: false, rightClick: true)
                  == .offscreenDirectClick(rightClick: true))
        check("Learned static-menu buttons fast-path in-place per mouse button without affecting the opposite button",
              TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: true, rightClick: false)
                  == .learnedMirroredMenuInPlace(rightClick: false)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: false, rightClick: true)
                  == .offscreenDirectClick(rightClick: true)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: true, isLearnedStaticMenuButton: true, rightClick: true)
                  == .learnedMirroredMenuInPlace(rightClick: true))
        check("Learned WindowServer-locked popovers fast-path to single-icon reveal while visible right-bar stays direct",
              TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: false, isLearnedStaticMenuButton: false, isLearnedLockedPopover: true, rightClick: false)
                  == .lockedPopoverTemporaryReveal(rightClick: false)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: true, hasNativeMenu: false, isLearnedStaticMenuButton: false, isLearnedLockedPopover: true, rightClick: true)
                  == .lockedPopoverTemporaryReveal(rightClick: true)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: true, isMountedOnMenuBar: true, hasNativeMenu: false, isLearnedStaticMenuButton: false, isLearnedLockedPopover: true, rightClick: false)
                  == .nativeDirectClick(rightClick: false))
        check("Hard-unmounted off-bar items fall back without teleporting and avoid AXPress on right-click",
              TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: false, hasNativeMenu: true, isLearnedStaticMenuButton: false, rightClick: false)
                  == .offBarFallback(allowAXPress: true)
              && TrayClickPlanner.plan(isVisibleOnNativeRightBar: false, isMountedOnMenuBar: false, hasNativeMenu: true, isLearnedStaticMenuButton: false, rightClick: true)
                  == .offBarFallback(allowAXPress: false))
        let anchor = PopoverAnchorTarget(
            anchorCenterX: 720,
            preferredTopY: 186,
            displayMinX: 0,
            displayMinY: 0,
            displayWidth: 1512,
            displayHeight: 982
        )
        let centeredOrigin = anchor.targetOrigin(forPopoverWidth: 360, height: 420)
        let clampedRight = PopoverAnchorTarget(
            anchorCenterX: 1460,
            preferredTopY: 700,
            displayMinX: 0,
            displayMinY: 0,
            displayWidth: 1512,
            displayHeight: 982
        ).targetOrigin(forPopoverWidth: 360, height: 420)
        check("Popover anchor centers beneath clicked icon and clamps safely within display bounds",
              centeredOrigin.x == 540 && centeredOrigin.y == 186
              && clampedRight.x == 1140 && clampedRight.y == 550)
        check("Contrast policy lifts dark monochrome glyphs from light menu bars while keeping white and colorful icons untouched",
              StatusIconContrastPolicy.shouldInvertForDarkBackdrop(meanLuminance: 0.12, meanChroma: 0.02)
              && !StatusIconContrastPolicy.shouldInvertForDarkBackdrop(meanLuminance: 0.92, meanChroma: 0.02)
              && !StatusIconContrastPolicy.shouldInvertForDarkBackdrop(meanLuminance: 0.30, meanChroma: 0.55))

        let lazyParent = MirroredMenuNode(path: [4], title: "分钟", isSeparator: false, isEnabled: true, hasSubmenu: true)
        let eagerChild = MirroredMenuNode(path: [4, 0], title: "15 分钟", isSeparator: false, isEnabled: true)
        let eagerParent = MirroredMenuNode(path: [4], title: "分钟", isSeparator: false, isEnabled: true, children: [eagerChild])
        let leafItem = MirroredMenuNode(path: [3], title: "无限期", isSeparator: false, isEnabled: true)
        check("Mirrored menu nodes support lazy submenu flags alongside eager child trees",
              lazyParent.hasSubmenu && lazyParent.children.isEmpty
              && eagerParent.hasSubmenu && eagerParent.children.count == 1
              && !leafItem.hasSubmenu)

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
