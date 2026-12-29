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
        captureService: LiveStripCaptureService(),
        badgeService: NotificationBadgeService(),
        systemStatusService: SystemStatusMonitorService(),
        hudService: SystemHUDService(),
        fileShelfService: FileShelfService(),
        shortcutService: GlobalShortcutService(),
        backdropService: MenuBarBackdropService()
    )

    private var islandPanel: NotchIslandPanel?
    private var rightBarPanel: RightStatusBarPanel?
    private var leftBackdropPanel: LeftBackdropPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let leftBackdrop = LeftBackdropPanel()
        let rightBar = RightStatusBarPanel(controller: controller)
        let island = NotchIslandPanel(controller: controller)
        self.leftBackdropPanel = leftBackdrop
        self.rightBarPanel = rightBar
        self.islandPanel = island

        controller.connect(
            islandPanel: island,
            rightBarPanel: rightBar,
            leftBackdropPanel: leftBackdrop
        )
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
