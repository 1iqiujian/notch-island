import AppKit

final class WorkspaceEventMonitor {
    private let center = NSWorkspace.shared.notificationCenter
    private let onChange: () -> Void
    private let onActivate: () -> Void
    private var observers: [any NSObjectProtocol] = []
    private var launchFollowUp: Task<Void, Never>?

    init(onChange: @escaping () -> Void, onActivate: @escaping () -> Void = {}) {
        self.onChange = onChange
        self.onActivate = onActivate
    }

    func start() {
        guard observers.isEmpty else { return }
        observers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.applicationLaunched() }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onChange() }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.onActivate() }
            },
        ]
    }

    func stop() {
        launchFollowUp?.cancel()
        launchFollowUp = nil
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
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
                // A later launch superseded this pair, or the app is quitting.
            }
        }
        onChange()
    }
}
