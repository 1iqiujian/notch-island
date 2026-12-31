import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = NotchIslandController(
        statusService: AccessibilityStatusService(),
        imageCapturer: StatusItemImageCapturer(),
        persistence: StatePersistence(),
        badgeService: NotificationBadgeService(),
        separatorService: MenuBarSeparatorService(),
        hudService: SystemHUDService(),
        fileShelfService: FileShelfService(),
        taskServer: TaskSocketServer(),
        taskHookService: TaskHookConfigService(),
        taskSessionIntegrations: [AntigravitySessionIntegration()],
        systemMonitorService: SystemMonitorService()
    )

    private var islandPanel: NotchIslandPanel?
    private var systemMonitorPanel: SystemMonitorPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let island = NotchIslandPanel(controller: controller)
        let monitor = SystemMonitorPanel(controller: controller)
        self.islandPanel = island
        self.systemMonitorPanel = monitor

        controller.connect(islandPanel: island, systemMonitorPanel: monitor)
        controller.start()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller.handleScreenParametersChanged()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await controller.prepareToTerminate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
