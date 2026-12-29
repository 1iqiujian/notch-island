import Carbon
import OSLog

final class GlobalShortcutService: GlobalShortcutMonitoring {
    var onToggleOverlayBypass: (@MainActor () -> Void)?

    private let logger = Logger(subsystem: "com.jensen.notchisland", category: "GlobalShortcut")
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var generation = 0

    private nonisolated static let signature: OSType = 0x4E49534C // "NISL"
    private nonisolated static let hotKeyID: UInt32 = 1

    func start() {
        guard handler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // InstallApplicationEventHandler is a Carbon macro for this call.
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { next, event, userInfo in GlobalShortcutService.handleEvent(next, event, userInfo) },
            1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard handlerStatus == noErr else {
            logger.error("Could not install hotkey handler: \(handlerStatus)")
            stop()
            return
        }
        let identifier = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_B), UInt32(optionKey | cmdKey), identifier, GetApplicationEventTarget(), 0, &hotKey
        )
        if registerStatus != noErr {
            logger.error("Could not register Overlay Bypass shortcut: \(registerStatus)")
            stop()
        }
    }

    func stop() {
        generation += 1
        if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    isolated deinit {
        stop()
    }

    private nonisolated static func handleEvent(
        _ nextHandler: EventHandlerCallRef?, _ event: EventRef?, _ userInfo: UnsafeMutableRawPointer?
    ) -> OSStatus {
        guard let event, let userInfo else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
        )
        guard status == noErr, identifier.signature == signature, identifier.id == hotKeyID else {
            return OSStatus(eventNotHandledErr)
        }
        // The application event target dispatches on the main event loop.
        let service = Unmanaged<GlobalShortcutService>.fromOpaque(userInfo).takeUnretainedValue()
        MainActor.assumeIsolated { service.enqueueToggle() }
        return noErr
    }

    private func enqueueToggle() {
        let currentGeneration = generation
        Task { @MainActor [weak self] in
            guard let self, generation == currentGeneration, hotKey != nil else { return }
            onToggleOverlayBypass?()
        }
    }
}
