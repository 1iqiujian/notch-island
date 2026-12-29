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
        persistence: StatePersistence(),
        badgeService: NotificationBadgeService(),
        separatorService: MenuBarSeparatorService(),
        hudService: SystemHUDService(),
        fileShelfService: FileShelfService(),
        taskServer: TaskSocketServer(),
        taskHookService: TaskHookConfigService()
    )

    private var islandPanel: NotchIslandPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let island = NotchIslandPanel(controller: controller)
        self.islandPanel = island

        controller.connect(islandPanel: island)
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
