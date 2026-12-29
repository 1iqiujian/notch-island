import CoreFoundation
import Foundation

/// Merges only the entries installed by Notch Island.
public enum HookConfigEditor {
    private typealias JSONObject = [String: Any]

    private static let antigravityKey = "notch-island"
    private static let codexEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]

    public enum ConfigError: Error {
        case expectedObject(String)
        case expectedArray(String)
    }

    public static func isAntigravityHookInstalled(in jsonData: Data?) -> Bool {
        guard let root = try? readObject(jsonData),
              let config = root[antigravityKey] as? JSONObject
        else { return false }

        if let enabled = config["enabled"] as? NSNumber,
           CFGetTypeID(enabled) == CFBooleanGetTypeID(), !enabled.boolValue {
            return false
        }

        return config.values.contains { value in
            guard let entries = value as? [Any] else { return false }
            return entries.contains { entry in
                if command(in: entry)?.contains("notch-ctl") == true { return true }
                guard let handlers = (entry as? JSONObject)?["hooks"] as? [Any] else { return false }
                return handlers.contains { command(in: $0)?.contains("notch-ctl") == true }
            }
        }
    }

    public static func setAntigravityHookInstalled(
        _ installed: Bool, in jsonData: Data?, cliPath: String
    ) throws -> Data {
        var root = try readObject(jsonData)
        if installed {
            let handler = commandHandler(cliPath: cliPath, source: .antigravity)
            let toolGroup: JSONObject = ["matcher": "*", "hooks": [handler]]
            root[antigravityKey] = [
                "SessionStart": [handler],
                "PreInvocation": [handler],
                "PreToolUse": [toolGroup],
                "PostToolUse": [toolGroup],
                "Stop": [handler]
            ]
        } else {
            root.removeValue(forKey: antigravityKey)
        }
        return try encode(root)
    }

    public static func isCodexHookInstalled(in jsonData: Data?) -> Bool {
        guard let root = try? readObject(jsonData), let hooks = root["hooks"] as? JSONObject else { return false }
        return hooks.values.contains { value in
            guard let groups = value as? [Any] else { return false }
            return groups.contains { group in
                guard let handlers = (group as? JSONObject)?["hooks"] as? [Any] else { return false }
                return handlers.contains(where: isOurCodexHandler)
            }
        }
    }

    public static func setCodexHookInstalled(
        _ installed: Bool, in jsonData: Data?, cliPath: String
    ) throws -> Data? {
        var root = try readObject(jsonData)
        guard var hooks = (root["hooks"] ?? JSONObject()) as? JSONObject else {
            throw ConfigError.expectedObject("hooks")
        }

        // Also remove our older entries from events outside the current install list.
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var updatedGroups: [Any] = []
            var removedHandler = false
            for entry in groups {
                guard var group = entry as? JSONObject, let handlers = group["hooks"] as? [Any] else {
                    updatedGroups.append(entry)
                    continue
                }
                let remaining = handlers.filter { !isOurCodexHandler($0) }
                if remaining.count == handlers.count {
                    updatedGroups.append(entry)
                } else {
                    removedHandler = true
                    if !remaining.isEmpty {
                        group["hooks"] = remaining
                        updatedGroups.append(group)
                    }
                }
            }
            if removedHandler { hooks[event] = updatedGroups.isEmpty ? nil : updatedGroups }
        }

        if installed {
            let group: JSONObject = ["matcher": "*", "hooks": [commandHandler(cliPath: cliPath, source: .codex)]]
            for event in codexEvents {
                guard var groups = (hooks[event] ?? [Any]()) as? [Any] else {
                    throw ConfigError.expectedArray("hooks.\(event)")
                }
                groups.append(group)
                hooks[event] = groups
            }
        } else if hooks.isEmpty && root.keys.allSatisfy({ $0 == "hooks" }) {
            return nil
        }

        if !hooks.isEmpty || root["hooks"] != nil { root["hooks"] = hooks }
        return try encode(root)
    }

    /// Quotes a single shell argument, including paths containing apostrophes.
    public static func shellQuote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func readObject(_ data: Data?) throws -> JSONObject {
        guard let data, !data.isEmpty else { return [:] }
        guard let root = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw ConfigError.expectedObject("root")
        }
        return root
    }

    private static func encode(_ root: JSONObject) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func commandHandler(cliPath: String, source: TaskSource) -> JSONObject {
        ["type": "command", "command": "\(shellQuote(cliPath)) hook \(source.rawValue)", "timeout": 3]
    }

    private static func command(in handler: Any) -> String? {
        (handler as? JSONObject)?["command"] as? String
    }

    private static func isOurCodexHandler(_ handler: Any) -> Bool {
        guard let command = command(in: handler) else { return false }
        return command.contains("notch-ctl") && command.contains("hook codex")
    }
}
