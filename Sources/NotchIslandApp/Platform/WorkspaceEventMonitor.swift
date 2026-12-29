import AppKit

final class WorkspaceEventMonitor {
    private let workspaceCenter = NSWorkspace.shared.notificationCenter
    private let distributedCenter = DistributedNotificationCenter.default()
    private let onChange: () -> Void
    private let onActivate: () -> Void
    private let onSpaceOrAppearanceChange: () -> Void
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var distributedObservers: [any NSObjectProtocol] = []
    private var launchFollowUp: Task<Void, Never>?

    init(
        onChange: @escaping () -> Void,
        onActivate: @escaping () -> Void = {},
        onSpaceOrAppearanceChange: @escaping () -> Void = {}
    ) {
        self.onChange = onChange
        self.onActivate = onActivate
        self.onSpaceOrAppearanceChange = onSpaceOrAppearanceChange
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
                MainActor.assumeIsolated { self?.onSpaceOrAppearanceChange() }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onSpaceOrAppearanceChange() }
            },
        ]

        let appearanceNames: [Notification.Name] = [
            Notification.Name("AppleInterfaceThemeChangedNotification"),
            Notification.Name("com.apple.desktop.changed"),
        ]
        distributedObservers = appearanceNames.map { name in
            distributedCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSpaceOrAppearanceChange() }
            }
        }
    }

    func stop() {
        launchFollowUp?.cancel()
        launchFollowUp = nil
        workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        distributedObservers.forEach { distributedCenter.removeObserver($0) }
        distributedObservers.removeAll()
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
