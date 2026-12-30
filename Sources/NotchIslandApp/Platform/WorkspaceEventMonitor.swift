import AppKit

struct ProcessLifecycleDelta: Equatable, Sendable {
    let launchedPIDs: [pid_t]
    let readyPIDs: [pid_t]
    let terminatedPIDs: Set<pid_t>
}

/// Observes process launches/exits across ALL activation policies (`.regular`, `.accessory` / `LSUIElement`,
/// and background helpers) via KVO on `NSWorkspace.runningApplications`, paired with workspace activation,
/// Space, and sleep/wake notifications.
final class WorkspaceEventMonitor {
    private let workspaceCenter = NSWorkspace.shared.notificationCenter
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let onProcessDelta: (ProcessLifecycleDelta) -> Void
    private let onActivate: () -> Void
    private let onSpaceChange: () -> Void
    private let onSleepStateChange: (Bool) -> Void

    private var workspaceObservers: [any NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var knownPIDs: Set<pid_t> = []
    private var screensAsleep = false
    private var systemAsleep = false

    init(
        onProcessDelta: @escaping (ProcessLifecycleDelta) -> Void,
        onActivate: @escaping () -> Void,
        onSpaceChange: @escaping () -> Void,
        onSleepStateChange: @escaping (Bool) -> Void
    ) {
        self.onProcessDelta = onProcessDelta
        self.onActivate = onActivate
        self.onSpaceChange = onSpaceChange
        self.onSleepStateChange = onSleepStateChange
    }

    func start() {
        guard workspaceObservers.isEmpty && runningAppsObservation == nil else { return }
        knownPIDs = currentRunningPIDs()

        // KVO on `runningApplications` fires immediately for `.accessory` (`LSUIElement`) apps and
        // background helpers, which `didLaunchApplicationNotification` / `didTerminateApplicationNotification` ignore.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) {
            [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reconcileRunningApplications() }
            } else {
                Task { @MainActor [weak self] in
                    self?.reconcileRunningApplications()
                }
            }
        }

        workspaceObservers = [
            workspaceCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
                [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated { self?.reconcileRunningApplications(readyPID: pid) }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated { self?.reconcileRunningApplications(terminatedPID: pid) }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onActivate() }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onSpaceChange() }
            },
            observeSleep(NSWorkspace.screensDidSleepNotification, screens: true, asleep: true),
            observeSleep(NSWorkspace.screensDidWakeNotification, screens: true, asleep: false),
            observeSleep(NSWorkspace.willSleepNotification, screens: false, asleep: true),
            observeSleep(NSWorkspace.didWakeNotification, screens: false, asleep: false),
        ]
    }

    private func observeSleep(_ name: Notification.Name, screens: Bool, asleep: Bool) -> any NSObjectProtocol {
        workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let wasAsleep = self.screensAsleep || self.systemAsleep
                if screens {
                    self.screensAsleep = asleep
                } else {
                    self.systemAsleep = asleep
                }
                // A system wake can arrive while the displays are still asleep.
                let isAsleep = self.screensAsleep || self.systemAsleep
                if wasAsleep != isAsleep {
                    if !isAsleep {
                        self.knownPIDs = self.currentRunningPIDs()
                    }
                    self.onSleepStateChange(isAsleep)
                }
            }
        }
    }

    func stop() {
        runningAppsObservation?.invalidate()
        runningAppsObservation = nil
        workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        knownPIDs.removeAll()
        screensAsleep = false
        systemAsleep = false
    }

    private func currentRunningPIDs() -> Set<pid_t> {
        var pids: Set<pid_t> = []
        let apps = NSWorkspace.shared.runningApplications
        pids.reserveCapacity(apps.count)
        for app in apps where !app.isTerminated && app.processIdentifier != ownPID {
            pids.insert(app.processIdentifier)
        }
        return pids
    }

    private func reconcileRunningApplications(readyPID: pid_t? = nil, terminatedPID: pid_t? = nil) {
        let current = currentRunningPIDs()
        let added = current.subtracting(knownPIDs)
        var removed = knownPIDs.subtracting(current)
        if let terminatedPID, terminatedPID != ownPID, !current.contains(terminatedPID) {
            removed.insert(terminatedPID)
        }
        knownPIDs = current

        var ready: [pid_t] = []
        if let readyPID, readyPID != ownPID, current.contains(readyPID), !added.contains(readyPID) {
            ready.append(readyPID)
        }

        guard !added.isEmpty || !ready.isEmpty || !removed.isEmpty else { return }
        onProcessDelta(ProcessLifecycleDelta(
            launchedPIDs: Array(added),
            readyPIDs: ready,
            terminatedPIDs: removed
        ))
    }
}
