import Foundation
import OSLog
import ServiceManagement

enum LoginItemToggleResult: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case failed(String)
}

/// Manages macOS Launch at Login via `SMAppService.mainApp`.
final class LoginItemService {
    private let logger = Logger(subsystem: "com.jensen.notchisland", category: "LoginItem")

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    func setEnabled(_ enable: Bool) -> LoginItemToggleResult {
        do {
            if enable {
                try SMAppService.mainApp.register()
                switch SMAppService.mainApp.status {
                case .enabled:
                    return .enabled
                case .requiresApproval:
                    SMAppService.openSystemSettingsLoginItems()
                    return .requiresApproval
                default:
                    return .failed("系统未启用登录项")
                }
            } else {
                try SMAppService.mainApp.unregister()
                return .disabled
            }
        } catch {
            logger.error("Failed to update login item (\(enable)): \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
