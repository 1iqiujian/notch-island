import Foundation
import NotchIslandDomain
import OSLog

@MainActor
final class TaskHookConfigService: TaskHookManaging {
    let cliExecutablePath: String

    private let antigravityHooksURL: URL
    private let codexHooksURL: URL
    private let fileManager = FileManager.default
    private let logger = Logger(subsystem: "NotchIsland", category: "TaskHookConfig")

    init(
        cliPath: String? = nil,
        antigravityHooksURL: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini/config/hooks.json"),
        codexHooksURL: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/hooks.json")
    ) {
        let bundledCLI = Bundle.main.bundleURL.appending(path: "Contents/MacOS/notch-ctl").path
        self.cliExecutablePath = cliPath ?? (
            FileManager.default.fileExists(atPath: bundledCLI)
                ? bundledCLI
                : FileManager.default.homeDirectoryForCurrentUser
                    .appending(path: "Applications/NotchIsland.app/Contents/MacOS/notch-ctl").path
        )
        self.antigravityHooksURL = antigravityHooksURL
        self.codexHooksURL = codexHooksURL
    }

    func isHookInstalled(for source: TaskSource) -> Bool {
        switch source {
        case .antigravity:
            HookConfigEditor.isAntigravityHookInstalled(in: try? readConfig(at: antigravityHooksURL))
        case .codex:
            HookConfigEditor.isCodexHookInstalled(in: try? readConfig(at: codexHooksURL))
        case .terminal:
            fileManager.isExecutableFile(atPath: cliExecutablePath)
        }
    }

    @discardableResult
    func setHookInstalled(_ installed: Bool, for source: TaskSource) -> Bool {
        let url: URL
        let edit: (Bool, Data?, String) throws -> Data?
        switch source {
        case .antigravity:
            url = antigravityHooksURL
            edit = HookConfigEditor.setAntigravityHookInstalled
        case .codex:
            url = codexHooksURL
            edit = HookConfigEditor.setCodexHookInstalled
        case .terminal: return isHookInstalled(for: .terminal)
        }

        do {
            let original = try readConfig(at: url)
            let updated = try edit(installed, original, cliExecutablePath)

            if let updated, updated != original {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try updated.write(to: url, options: .atomic)
            } else if updated == nil && original != nil {
                do {
                    try fileManager.removeItem(at: url)
                } catch let error as CocoaError where error.code == .fileNoSuchFile {
                    // Another process already removed the file.
                }
            }
            return true
        } catch {
            logger.error("Could not update \(source.rawValue, privacy: .public) hooks: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    func terminalUsageSnippet() -> String {
        "\(HookConfigEditor.shellQuote(cliExecutablePath)) start --id build --title '项目构建'"
    }

    private func readConfig(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }
}
