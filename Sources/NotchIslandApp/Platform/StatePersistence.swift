import NotchIslandDomain
import Foundation
import OSLog

struct StatePersistence: StatePersisting {
    private let url: URL
    private let logger = Logger(subsystem: "com.jensen.notchisland", category: "StatePersistence")

    init(url: URL = URL.applicationSupportDirectory.appending(path: "NotchIsland/state.json")) {
        self.url = url
    }

    func load() -> NotchIslandState {
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(NotchIslandState.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return NotchIslandState()
        } catch {
            logger.error("Could not read NotchIsland state: \(error.localizedDescription)")
            return NotchIslandState()
        }
    }

    func save(_ state: NotchIslandState) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
        } catch {
            logger.error("Could not save NotchIsland state: \(error.localizedDescription)")
        }
    }
}
