import Foundation

/// Supported AI agent and terminal task producers feeding Notch Island's Task Capsule.
public enum TaskSource: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case antigravity
    case codex
    case terminal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .terminal: "终端命令"
        }
    }

    public var shortLabel: String {
        switch self {
        case .antigravity: "AGY"
        case .codex: "Codex"
        case .terminal: "终端"
        }
    }

    public var symbolName: String {
        switch self {
        case .antigravity: "sparkles"
        case .codex: "terminal"
        case .terminal: "apple.terminal"
        }
    }

    public var defaultAppBundleID: String {
        switch self {
        case .antigravity: "com.google.antigravity"
        case .codex: "com.openai.codex"
        case .terminal: "com.apple.Terminal"
        }
    }
}

/// Lifecycle state of an external AI or terminal task.
public enum TaskStatus: String, Codable, Equatable, Sendable {
    case running
    case needsAttention = "needs_attention"
    case completed
    case failed

    public var displayLabel: String {
        switch self {
        case .running: "运行中"
        case .needsAttention: "待确认"
        case .completed: "已完成"
        case .failed: "失败"
        }
    }

    public var isTerminal: Bool {
        self == .completed || self == .failed
    }

    /// Bubble surfacing priority when collapsed (silent-running policy: `.running` never buds a bubble).
    public var bubblePriority: Int {
        switch self {
        case .needsAttention: 3
        case .failed: 2
        case .completed: 1
        case .running: 0
        }
    }

    /// Sort priority inside the expanded「任务」drawer list.
    public var drawerSortRank: Int {
        switch self {
        case .needsAttention: 0
        case .failed: 1
        case .running: 2
        case .completed: 3
        }
    }
}

/// Shared Unix domain socket location agreed by both `NotchIsland.app` and `notch-ctl`.
public enum TaskSocketAddress {
    public static let relativeDirectory = "Library/Application Support/NotchIsland"
    public static let socketFilename = "task.sock"

    public static func defaultSocketPath(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        homeDirectory
            .appending(path: relativeDirectory)
            .appending(path: socketFilename)
            .path
    }
}

/// Non-blocking NDJSON wire event sent from `notch-ctl` to Notch Island over the local Unix socket.
public struct TaskEventPayload: Codable, Equatable, Sendable {
    public let id: String
    public let source: TaskSource
    public let status: TaskStatus
    public let title: String?
    public let detail: String?
    public let cwd: String?
    public let sourcePID: Int32?
    public let deepLinkURL: String?
    public let appBundleID: String?
    public let timestamp: Date

    public init(
        id: String,
        source: TaskSource,
        status: TaskStatus,
        title: String? = nil,
        detail: String? = nil,
        cwd: String? = nil,
        sourcePID: Int32? = nil,
        deepLinkURL: String? = nil,
        appBundleID: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.status = status
        self.title = title
        self.detail = detail
        self.cwd = cwd
        self.sourcePID = sourcePID
        self.deepLinkURL = deepLinkURL
        self.appBundleID = appBundleID
        self.timestamp = timestamp
    }
}

/// Live task record displayed inside the Notch Island「任务」tab and key-node budding bubble.
public struct TaskRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: TaskSource
    public var title: String
    public var detail: String
    public var cwd: String?
    public var status: TaskStatus
    public var startedAt: Date
    public var updatedAt: Date
    public var finishedAt: Date?
    public var sourcePID: Int32?
    public var deepLinkURL: String?
    public var appBundleID: String?
    public var isBubbleDismissed: Bool
    /// Optional auto-dismiss deadline (e.g. brief 2.5s confirmation flash when the user is already
    /// viewing the corresponding conversation). `nil` keeps the bubble persistent until clicked or dismissed.
    public var bubbleExpiresAt: Date?

    public init(
        id: String,
        source: TaskSource,
        title: String,
        detail: String = "",
        cwd: String? = nil,
        status: TaskStatus,
        startedAt: Date,
        updatedAt: Date,
        finishedAt: Date? = nil,
        sourcePID: Int32? = nil,
        deepLinkURL: String? = nil,
        appBundleID: String? = nil,
        isBubbleDismissed: Bool = false,
        bubbleExpiresAt: Date? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.detail = detail
        self.cwd = cwd
        self.status = status
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.finishedAt = finishedAt
        self.sourcePID = sourcePID
        self.deepLinkURL = deepLinkURL
        self.appBundleID = appBundleID
        self.isBubbleDismissed = isBubbleDismissed
        self.bubbleExpiresAt = bubbleExpiresAt
    }

    public var workspaceName: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    public var effectiveAppBundleID: String {
        if let appBundleID, !appBundleID.isEmpty { return appBundleID }
        return source.defaultAppBundleID
    }

    /// Compact pill text rendered inside a single task notification bubble:
    /// `状态图标` (rendered beside text) + `来源前缀·裁剪标题` (e.g. `AGY·灵动岛标签页…`),
    /// falling back to `AGY 完成` / `Codex 待确认` when no meaningful title is available.
    public var compactBubbleText: String {
        if let snippet = Self.croppedBubbleTitle(from: title, source: source) {
            return "\(source.shortLabel)·\(snippet)"
        }
        switch status {
        case .needsAttention: return "\(source.shortLabel) 待确认"
        case .failed: return "\(source.shortLabel) 失败"
        case .completed: return "\(source.shortLabel) 完成"
        case .running: return "\(source.shortLabel) 运行中"
        }
    }

    private static func croppedBubbleTitle(from rawTitle: String, source: TaskSource) -> String? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let genericFallbacks: Set<String> = [
            "Antigravity 对话",
            "Codex 会话",
            "\(source.displayName) 任务",
            "\(source.shortLabel) 任务"
        ]
        guard !genericFallbacks.contains(trimmed) else { return nil }

        // If `composeTitle` joined `folder · prompt`, prefer the prompt/topic part when present
        // so multiple tasks inside the same workspace don't all look identical.
        let candidate: String
        if let range = trimmed.range(of: " · ") {
            let suffix = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            candidate = suffix.isEmpty ? prefix : suffix
        } else {
            candidate = trimmed
        }
        guard !candidate.isEmpty else { return nil }

        // Keep bubble compact (~152pt max width): allocate display-width units (CJK=2, ASCII=1).
        let prefixUnits = displayWidthUnits(of: source.shortLabel) + 1
        let maxTitleUnits = max(8, 17 - prefixUnits)
        return truncateByDisplayWidth(candidate, maxUnits: maxTitleUnits)
    }

    private static func displayWidthUnits(of text: String) -> Int {
        var total = 0
        for scalar in text.unicodeScalars {
            total += isWideScalar(scalar) ? 2 : 1
        }
        return total
    }

    private static func truncateByDisplayWidth(_ text: String, maxUnits: Int) -> String {
        guard displayWidthUnits(of: text) > maxUnits else { return text }
        let targetUnits = max(2, maxUnits - 1) // reserve 1 unit for "…"
        var used = 0
        var result = ""
        for ch in text {
            let w = ch.unicodeScalars.reduce(0) { $0 + (isWideScalar($1) ? 2 : 1) }
            if used + w > targetUnits { break }
            result.append(ch)
            used += w
        }
        let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? String(text.prefix(1)) : cleaned) + "…"
    }

    private static func isWideScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE10...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF:
            return true
        default:
            return false
        }
    }

    /// True if this record should currently bud a visual capsule next to the physical notch.
    /// Running tasks stay strictly silent; `needs_attention`, `failed`, and `completed` persist
    /// until clicked, dismissed, auto-dismissed on session entry, or past an optional `bubbleExpiresAt`.
    public func isActionableForBubble(at now: Date = Date(), completedDwell: TimeInterval = .infinity) -> Bool {
        guard !isBubbleDismissed else { return false }
        if let bubbleExpiresAt, now >= bubbleExpiresAt {
            return false
        }
        switch status {
        case .running:
            return false
        case .needsAttention, .failed, .completed:
            return true
        }
    }
}

/// Compact summary rendered inside the right-side budding liquid capsule for key AI task milestones.
public struct TaskBubbleSummary: Equatable, Sendable {
    public let leadTask: TaskRecord
    public let attentionCount: Int
    public let failedCount: Int
    public let completedCount: Int

    public var totalActionableCount: Int {
        attentionCount + failedCount + completedCount
    }

    public var compactText: String {
        if attentionCount > 1 {
            return "\(attentionCount) 项待确认"
        }
        switch leadTask.status {
        case .needsAttention:
            return "\(leadTask.source.shortLabel) 待确认"
        case .failed:
            return failedCount > 1 ? "\(failedCount) 项失败" : "\(leadTask.source.shortLabel) 失败"
        case .completed:
            return completedCount > 1 ? "\(completedCount) 项完成" : "\(leadTask.source.shortLabel) 完成"
        case .running:
            return "\(leadTask.source.shortLabel) 运行中"
        }
    }

    public init(
        leadTask: TaskRecord,
        attentionCount: Int,
        failedCount: Int,
        completedCount: Int
    ) {
        self.leadTask = leadTask
        self.attentionCount = attentionCount
        self.failedCount = failedCount
        self.completedCount = completedCount
    }
}

/// Pure deterministic state reducer for AI and terminal tasks.
public struct TaskStoreState: Equatable, Sendable {
    public static let maxRetainedTasks = 30
    public static let defaultCompletedBubbleDwell: TimeInterval = 6.0
    public static let defaultStaleRunningTimeout: TimeInterval = 900.0

    public private(set) var tasks: [TaskRecord]

    public init(tasks: [TaskRecord] = []) {
        self.tasks = Self.sorted(tasks)
    }

    public var activeRunningCount: Int {
        tasks.count { $0.status == .running }
    }

    public var needsAttentionCount: Int {
        tasks.count { $0.status == .needsAttention || $0.status == .failed }
    }

    public var hasFinishedTasks: Bool {
        tasks.contains { $0.status.isTerminal }
    }

    /// Applies an incoming task event if its `source` is currently enabled by user configuration.
    @discardableResult
    public mutating func apply(_ payload: TaskEventPayload, enabledSources: Set<TaskSource>) -> Bool {
        let trimmedID = payload.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, enabledSources.contains(payload.source) else { return false }

        let fallbackTitle = Self.defaultTitle(for: payload)
        if let index = tasks.firstIndex(where: { $0.id == trimmedID }) {
            var existing = tasks[index]
            let wasTerminal = existing.status.isTerminal
            let statusChanged = existing.status != payload.status

            if let incomingTitle = Self.cleanNonEmpty(payload.title) {
                existing.title = incomingTitle
            } else if existing.title.isEmpty {
                existing.title = fallbackTitle
            }
            if let incomingDetail = Self.cleanNonEmpty(payload.detail) {
                existing.detail = incomingDetail
            } else if statusChanged {
                existing.detail = payload.status.displayLabel
            }
            if let cwd = Self.cleanNonEmpty(payload.cwd) {
                existing.cwd = cwd
            }
            if let pid = payload.sourcePID, pid > 0 {
                existing.sourcePID = pid
            }
            if let link = Self.cleanNonEmpty(payload.deepLinkURL) {
                existing.deepLinkURL = link
            }
            if let bundleID = Self.cleanNonEmpty(payload.appBundleID) {
                existing.appBundleID = bundleID
            }

            if wasTerminal && payload.status == .running {
                existing.startedAt = payload.timestamp
                existing.finishedAt = nil
            } else if payload.status.isTerminal {
                existing.finishedAt = payload.timestamp
            } else {
                existing.finishedAt = nil
            }

            existing.status = payload.status
            existing.updatedAt = payload.timestamp
            if payload.status == .needsAttention || payload.status == .failed || payload.status == .completed {
                if statusChanged || payload.status == .needsAttention {
                    existing.isBubbleDismissed = false
                    existing.bubbleExpiresAt = nil
                }
            } else {
                existing.isBubbleDismissed = false
                existing.bubbleExpiresAt = nil
            }

            tasks[index] = existing
        } else {
            let record = TaskRecord(
                id: trimmedID,
                source: payload.source,
                title: Self.cleanNonEmpty(payload.title) ?? fallbackTitle,
                detail: Self.cleanNonEmpty(payload.detail) ?? payload.status.displayLabel,
                cwd: Self.cleanNonEmpty(payload.cwd),
                status: payload.status,
                startedAt: payload.timestamp,
                updatedAt: payload.timestamp,
                finishedAt: payload.status.isTerminal ? payload.timestamp : nil,
                sourcePID: payload.sourcePID,
                deepLinkURL: Self.cleanNonEmpty(payload.deepLinkURL),
                appBundleID: Self.cleanNonEmpty(payload.appBundleID),
                isBubbleDismissed: false
            )
            tasks.append(record)
        }

        tasks = Array(Self.sorted(tasks).prefix(Self.maxRetainedTasks))
        return true
    }

    public mutating func dismissBubble(for id: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].isBubbleDismissed = true
        tasks[index].bubbleExpiresAt = nil
    }

    /// Assigns (or clears) a transient auto-dismiss deadline for an active task bubble.
    @discardableResult
    public mutating func setBubbleExpiration(_ date: Date?, for id: String) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              !tasks[index].isBubbleDismissed,
              tasks[index].status != .running
        else { return false }
        tasks[index].bubbleExpiresAt = date
        return true
    }

    /// True if there is at least one persistent (non-expiring) actionable bubble for `source`.
    public func hasPersistentActionableBubble(for source: TaskSource, at now: Date = Date()) -> Bool {
        tasks.contains {
            $0.source == source
                && $0.bubbleExpiresAt == nil
                && $0.isActionableForBubble(at: now)
        }
    }

    /// Updates a task's title when an optional host-app integration resolves a cleaner session title
    /// (for example, Antigravity's sidebar conversation title).
    @discardableResult
    public mutating func updateResolvedTitle(for id: String, title: String) -> Bool {
        guard let cleaned = Self.cleanNonEmpty(title),
              let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].title != cleaned
        else { return false }
        tasks[index].title = cleaned
        return true
    }

    public mutating func dismissAllBubbles() {
        for index in tasks.indices {
            tasks[index].isBubbleDismissed = true
        }
    }

    public mutating func removeTask(id: String) {
        tasks.removeAll { $0.id == id }
    }

    public mutating func clearFinished() {
        tasks.removeAll { $0.status.isTerminal }
    }

    public mutating func removeTasks(for source: TaskSource) {
        tasks.removeAll { $0.source == source }
    }

    /// Reaps zombie `running` tasks whose reporting PID exited or that went silent beyond `maxIdle`.
    /// Silently marks them completed without popping a spurious completion bubble.
    @discardableResult
    public mutating func pruneStaleRunning(
        now: Date = Date(),
        maxIdle: TimeInterval = defaultStaleRunningTimeout,
        isPIDAlive: (Int32) -> Bool
    ) -> Bool {
        var changed = false
        for index in tasks.indices where tasks[index].status == .running {
            let task = tasks[index]
            let idleTooLong = now.timeIntervalSince(task.updatedAt) >= maxIdle
            let pidDead: Bool = if let pid = task.sourcePID, pid > 0, now.timeIntervalSince(task.updatedAt) >= 8 {
                !isPIDAlive(pid)
            } else {
                false
            }
            if idleTooLong || pidDead {
                tasks[index].status = .completed
                tasks[index].detail = pidDead ? "进程已结束" : "已超时归档"
                tasks[index].finishedAt = now
                tasks[index].updatedAt = now
                tasks[index].isBubbleDismissed = true
                changed = true
            }
        }
        if changed {
            tasks = Self.sorted(tasks)
        }
        return changed
    }

    /// Returns all actionable tasks eligible for notification bubbles, ranked by urgency then recency.
    public func actionableBubbleTasks(
        at now: Date = Date(),
        completedDwell: TimeInterval = .infinity
    ) -> [TaskRecord] {
        tasks
            .filter { $0.isActionableForBubble(at: now, completedDwell: completedDwell) }
            .sorted { lhs, rhs in
                if lhs.status.bubblePriority != rhs.status.bubblePriority {
                    return lhs.status.bubblePriority > rhs.status.bubblePriority
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id < rhs.id
            }
    }

    /// Computes the active key-node budding bubble summary (`needs_attention > failed > recently completed`).
    /// Strictly returns `nil` when only `.running` tasks exist (silent-running policy).
    public func activeBubbleSummary(
        at now: Date = Date(),
        completedDwell: TimeInterval = defaultCompletedBubbleDwell
    ) -> TaskBubbleSummary? {
        let ranked = actionableBubbleTasks(at: now, completedDwell: completedDwell)
        guard let lead = ranked.first else { return nil }
        return TaskBubbleSummary(
            leadTask: lead,
            attentionCount: ranked.count { $0.status == .needsAttention },
            failedCount: ranked.count { $0.status == .failed },
            completedCount: ranked.count { $0.status == .completed }
        )
    }

    /// Earliest upcoming auto-dismiss deadline across active transient task bubbles, if any.
    public func nextBubbleExpirationDate(
        after now: Date = Date(),
        completedDwell: TimeInterval = .infinity
    ) -> Date? {
        tasks
            .compactMap { task -> Date? in
                guard !task.isBubbleDismissed,
                      task.status != .running,
                      let exp = task.bubbleExpiresAt,
                      exp > now
                else { return nil }
                return exp
            }
            .min()
    }

    private static func sorted(_ items: [TaskRecord]) -> [TaskRecord] {
        items.sorted { lhs, rhs in
            if lhs.status.drawerSortRank != rhs.status.drawerSortRank {
                return lhs.status.drawerSortRank < rhs.status.drawerSortRank
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    private static func defaultTitle(for payload: TaskEventPayload) -> String {
        if let cwd = cleanNonEmpty(payload.cwd) {
            let folder = URL(fileURLWithPath: cwd).lastPathComponent
            if !folder.isEmpty && folder != "/" {
                return folder
            }
        }
        return "\(payload.source.displayName) 任务"
    }

    private static func cleanNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Pure parsers converting Antigravity and Codex native `hooks.json` stdin payloads into `TaskEventPayload`.
public enum TaskHookAdapterParser {
    public static func parseAntigravityHook(
        jsonData: Data,
        now: Date = Date(),
        sourcePID: Int32? = nil
    ) -> TaskEventPayload? {
        guard let root = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            return nil
        }
        let eventName = stringField(root, keys: ["hookEventName", "hook_event_name", "event"]) ?? ""
        let conversationID = stringField(root, keys: ["conversationId", "conversation_id"]) ?? ""
        guard !eventName.isEmpty, !conversationID.isEmpty else { return nil }

        let workspaces = root["workspacePaths"] as? [String] ?? []
        let cwd = stringField(root, keys: ["cwd"]) ?? workspaces.first
        let lastInput = stringField(root, keys: ["lastUserInput", "last_user_input"])
        let title = composeTitle(cwd: cwd, prompt: lastInput, fallback: "Antigravity 对话")

        let toolCall = root["toolCall"] as? [String: Any]
        let toolName = stringField(toolCall, keys: ["name"]) ?? ""
        let errorText = stringField(root, keys: ["error"])

        let status: TaskStatus
        let detail: String

        switch eventName {
        case "SessionStart":
            status = .running
            detail = "已启动会话"
        case "PreInvocation":
            status = .running
            detail = "思考中…"
        case "PreToolUse":
            if isAttentionTool(toolName) {
                status = .needsAttention
                detail = "等待你的选择"
            } else {
                status = .running
                detail = friendlyToolDetail(toolName)
            }
        case "PostToolUse":
            if let errorText, !errorText.isEmpty {
                status = .running
                detail = "工具返回错误，正在处理"
            } else if isAttentionTool(toolName) {
                status = .running
                detail = "已收到回复，继续执行"
            } else {
                status = .running
                detail = "处理工具结果"
            }
        case "PostInvocation":
            status = .running
            detail = "整理回复中"
        case "Stop":
            let reason = stringField(root, keys: ["terminationReason", "termination_reason"]) ?? "NO_TOOL_CALL"
            let fullyIdle = (root["fullyIdle"] as? Bool) ?? true
            if reason == "ERROR" || (errorText != nil && !errorText!.isEmpty) {
                status = .failed
                detail = truncated(errorText ?? "执行出错", maxChars: 42)
            } else if reason == "MAX_INVOCATIONS" || reason == "MAX_FORCED_INVOCATIONS" || reason == "MAX_TOKEN_BUDGET_EXCEEDED" {
                status = .needsAttention
                detail = "达到执行上限，等待继续"
            } else if !fullyIdle && reason != "USER_CANCELED" {
                status = .running
                detail = "等待后台任务完成"
            } else if reason == "USER_CANCELED" {
                status = .completed
                detail = "已取消"
            } else {
                status = .completed
                detail = "已完成"
            }
        default:
            status = .running
            detail = eventName
        }

        return TaskEventPayload(
            id: "agy:\(conversationID)",
            source: .antigravity,
            status: status,
            title: title,
            detail: detail,
            cwd: cwd,
            sourcePID: sourcePID,
            deepLinkURL: nil,
            appBundleID: TaskSource.antigravity.defaultAppBundleID,
            timestamp: now
        )
    }

    public static func parseCodexHook(
        jsonData: Data,
        now: Date = Date(),
        sourcePID: Int32? = nil
    ) -> TaskEventPayload? {
        guard let root = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            return nil
        }
        let eventName = stringField(root, keys: ["hook_event_name", "hookEventName", "event", "type"]) ?? ""
        let rawSessionID = stringField(root, keys: ["thread_id", "threadId", "session_id", "sessionId", "turn_id"]) ?? ""
        guard !eventName.isEmpty, !rawSessionID.isEmpty else { return nil }

        let cwd = stringField(root, keys: ["cwd", "working_directory"])
        let prompt = stringField(root, keys: ["prompt", "user_prompt", "last_user_message", "input"])
        let title = composeTitle(cwd: cwd, prompt: prompt, fallback: "Codex 会话")
        let toolName = stringField(root, keys: ["tool_name", "toolName"])
            ?? stringField(root["tool_call"] as? [String: Any], keys: ["name"])
            ?? ""
        let errorText = stringField(root, keys: ["error", "error_message"])
        let message = stringField(root, keys: ["message", "notification", "reason"])

        let status: TaskStatus
        let detail: String

        switch eventName {
        case "SessionStart":
            status = .running
            detail = "已启动会话"
        case "UserPromptSubmit":
            status = .running
            detail = "思考中…"
        case "PreToolUse":
            if isAttentionTool(toolName) {
                status = .needsAttention
                detail = "等待你的确认"
            } else {
                status = .running
                detail = friendlyToolDetail(toolName)
            }
        case "PostToolUse":
            status = .running
            detail = (errorText != nil && !errorText!.isEmpty) ? "命令返回错误，正在排查" : "处理结果中"
        case "Notification", "PermissionRequest":
            status = .needsAttention
            detail = truncated(message ?? "等待你的确认", maxChars: 42)
        case "Stop", "SubagentStop", "TurnEnd", "AfterAgent":
            let stopReason = (stringField(root, keys: ["stop_reason", "reason", "status"]) ?? "").lowercased()
            if (errorText != nil && !errorText!.isEmpty) || stopReason.contains("error") || stopReason.contains("fail") {
                status = .failed
                detail = truncated(errorText ?? message ?? "执行失败", maxChars: 42)
            } else if stopReason.contains("cancel") || stopReason.contains("abort") {
                status = .completed
                detail = "已取消"
            } else {
                status = .completed
                detail = "已完成"
            }
        default:
            status = .running
            detail = eventName
        }

        let deepLink = rawSessionID.count >= 8 ? "codex://threads/\(rawSessionID)" : nil

        return TaskEventPayload(
            id: "codex:\(rawSessionID)",
            source: .codex,
            status: status,
            title: title,
            detail: detail,
            cwd: cwd,
            sourcePID: sourcePID,
            deepLinkURL: deepLink,
            appBundleID: TaskSource.codex.defaultAppBundleID,
            timestamp: now
        )
    }

    private static func isAttentionTool(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "ask_question"
            || lower == "askuserquestion"
            || lower == "request_user_input"
            || lower.contains("approval")
    }

    private static func friendlyToolDetail(_ name: String) -> String {
        switch name.lowercased() {
        case "run_command", "bash", "shell", "exec_command":
            return "正在执行命令"
        case "edit_file", "write_file", "apply_patch", "edit", "write":
            return "正在修改代码"
        case "read_file", "view_file", "read":
            return "正在阅读代码"
        case "search_web", "web_search", "grep", "glob":
            return "正在检索资料"
        case "invoke_subagent", "run_workflow":
            return "正在协调子任务"
        case "":
            return "执行中…"
        default:
            return "执行 \(truncated(name, maxChars: 24))"
        }
    }

    private static func composeTitle(cwd: String?, prompt: String?, fallback: String) -> String {
        let folder: String? = cwd.flatMap { path in
            let last = URL(fileURLWithPath: path).lastPathComponent
            return (last.isEmpty || last == "/") ? nil : last
        }
        let cleanPrompt: String? = prompt.flatMap { raw in
            let collapsed = raw
                .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return collapsed.isEmpty ? nil : truncated(collapsed, maxChars: 24)
        }

        switch (folder, cleanPrompt) {
        case let (f?, p?): return "\(f) · \(p)"
        case let (f?, nil): return f
        case let (nil, p?): return p
        case (nil, nil): return fallback
        }
    }

    private static func truncated(_ text: String, maxChars: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxChars else { return trimmed }
        return String(trimmed.prefix(max(1, maxChars - 1))) + "…"
    }

    private static func stringField(_ dict: [String: Any]?, keys: [String]) -> String? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}
