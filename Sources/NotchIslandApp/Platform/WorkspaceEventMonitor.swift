import AppKit

final class WorkspaceEventMonitor {
    private let workspaceCenter = NSWorkspace.shared.notificationCenter
    private let onChange: () -> Void
    private let onActivate: () -> Void
    private let onSpaceChange: () -> Void
    private let onSleepStateChange: (Bool) -> Void
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var launchFollowUp: Task<Void, Never>?
    private var screensAsleep = false
    private var systemAsleep = false

    init(
        onChange: @escaping () -> Void,
        onActivate: @escaping () -> Void,
        onSpaceChange: @escaping () -> Void,
        onSleepStateChange: @escaping (Bool) -> Void
    ) {
        self.onChange = onChange
        self.onActivate = onActivate
        self.onSpaceChange = onSpaceChange
        self.onSleepStateChange = onSleepStateChange
    }

    func start() {
        guard workspaceObservers.isEmpty else { return }
        workspaceObservers = [
            workspaceCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.applicationLaunched() }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onChange() }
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
                    self.onSleepStateChange(isAsleep)
                }
            }
        }
    }

    func stop() {
        launchFollowUp?.cancel()
        launchFollowUp = nil
        workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        screensAsleep = false
        systemAsleep = false
    }

    private func applicationLaunched() {
        launchFollowUp?.cancel()
        let clock = ContinuousClock()
        let launch = clock.now
        launchFollowUp = Task { [weak self] in
            do {
                try await clock.sleep(until: launch + .milliseconds(1_200))
                try Task.checkCancellation()
                self?.onChange()
                try await clock.sleep(until: launch + .milliseconds(3_500))
                try Task.checkCancellation()
                self?.onChange()
                self?.launchFollowUp = nil
            } catch {
                // Superseded by a newer launch or termination.
            }
        }
        onChange()
    }
}
