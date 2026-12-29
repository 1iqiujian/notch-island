import Darwin
import Dispatch
import Foundation
import NotchIslandDomain

private let usage = """
用法 / Usage
  notch-ctl hook antigravity|codex [--socket <path>]
  notch-ctl start|update|attention|done|fail --id <id> [--source antigravity|codex|terminal]
      [--title <text>] [--detail <text>] [--cwd <path>] [--url <deepLink>]
      [--bundle <bundleID>] [--pid <pid>] [--socket <path>]
  notch-ctl --help
"""

private let ioBudget: UInt64 = 150_000_000
private let hookInputLimit = 512 * 1024
private let eventLineLimit = 64 * 1024

private func parseOptions(_ arguments: ArraySlice<String>, allowing keys: Set<String>) -> [String: String]? {
    var options: [String: String] = [:]
    var index = arguments.startIndex
    while index < arguments.endIndex {
        let key = arguments[index]
        guard keys.contains(key), options[key] == nil, index + 1 < arguments.endIndex else { return nil }
        options[key] = arguments[index + 1]
        index += 2
    }
    return options
}

private func waitFor(_ fd: Int32, events: Int16, until deadline: UInt64) -> Bool {
    var descriptor = pollfd(fd: fd, events: events, revents: 0)
    while true {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { return false }
        let milliseconds = Int32((deadline - now) / 1_000_000)
        guard milliseconds > 0 else { return false }
        let count = poll(&descriptor, 1, milliseconds)
        if count > 0 { return (descriptor.revents & (events | Int16(POLLHUP))) != 0 }
        if count == 0 || errno != EINTR { return false }
    }
}

private func readHookInput() -> Data? {
    let deadline = DispatchTime.now().uptimeNanoseconds + ioBudget
    var input = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while waitFor(STDIN_FILENO, events: Int16(POLLIN), until: deadline) {
        // One extra byte distinguishes an oversized input from EOF at exactly the limit.
        let remaining = hookInputLimit + 1 - input.count
        let count = buffer.withUnsafeMutableBytes {
            Darwin.read(STDIN_FILENO, $0.baseAddress, min($0.count, remaining))
        }
        if count == 0 { return input }
        if count < 0 {
            if errno == EINTR || errno == EAGAIN { continue }
            return nil
        }
        input.append(contentsOf: buffer.prefix(count))
        if input.count > hookInputLimit { return nil }
    }
    return nil
}

private func sendEvent(_ payload: TaskEventPayload, socketPath: String) {
    var address = sockaddr_un()
    let pathBytes = socketPath.utf8
    let size = MemoryLayout<sockaddr_un>.size
    guard !pathBytes.isEmpty, !pathBytes.contains(0), pathBytes.count < MemoryLayout.size(ofValue: address.sun_path)
    else { return }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(size)
    withUnsafeMutableBytes(of: &address.sun_path) { path in
        path.copyBytes(from: pathBytes)
    }

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard var line = try? encoder.encode(payload), line.count <= eventLineLimit else { return }
    line.append(0x0A)

    let deadline = DispatchTime.now().uptimeNanoseconds + ioBudget
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    defer { close(fd) }
    var enabled: Int32 = 1
    let intSize = socklen_t(MemoryLayout<Int32>.size)
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
          setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, intSize) == 0
    else { return }

    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(size))
        }
    }
    if connected != 0 {
        guard errno == EINPROGRESS, waitFor(fd, events: Int16(POLLOUT), until: deadline) else { return }
        var socketError: Int32 = 0
        var length = intSize
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 else { return }
    }

    line.withUnsafeBytes { bytes in
        guard let start = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count && DispatchTime.now().uptimeNanoseconds < deadline {
            let count = Darwin.send(fd, start.advanced(by: offset), bytes.count - offset, 0)
            if count > 0 {
                offset += count
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && errno == EAGAIN && waitFor(fd, events: Int16(POLLOUT), until: deadline) {
                continue
            } else {
                return
            }
        }
    }
}

private func runHook(_ arguments: ArraySlice<String>) {
    defer { print("{}") }
    guard let source = arguments.first,
          source == "antigravity" || source == "codex",
          let options = parseOptions(arguments.dropFirst(), allowing: ["--socket"]),
          let input = readHookInput()
    else { return }

    // Hooks execute inside a short-lived `sh -c` wrapper whose parent PID exits immediately;
    // omit `sourcePID` so Notch Island relies on Stop hooks and idle timeout instead of reaping on shell exit.
    let payload = source == "antigravity"
        ? TaskHookAdapterParser.parseAntigravityHook(jsonData: input, sourcePID: nil)
        : TaskHookAdapterParser.parseCodexHook(jsonData: input, sourcePID: nil)
    if let payload {
        sendEvent(payload, socketPath: options["--socket"] ?? TaskSocketAddress.defaultSocketPath())
    }
}

private func runTaskCommand(_ command: String, arguments: ArraySlice<String>) -> Bool {
    let statuses: [String: TaskStatus] = [
        "start": .running, "update": .running, "attention": .needsAttention, "done": .completed, "fail": .failed
    ]
    guard let status = statuses[command],
          let options = parseOptions(arguments, allowing: [
              "--id", "--source", "--title", "--detail", "--cwd", "--url", "--bundle", "--pid", "--socket"
          ]),
          let id = options["--id"], !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let source = TaskSource(rawValue: options["--source"] ?? "terminal")
    else { return false }

    let pid: Int32
    if let rawPID = options["--pid"] {
        guard let explicitPID = Int32(rawPID), explicitPID > 0 else { return false }
        pid = explicitPID
    } else {
        pid = getppid()
    }

    let payload = TaskEventPayload(
        id: id,
        source: source,
        status: status,
        title: options["--title"],
        detail: options["--detail"],
        cwd: options["--cwd"] ?? FileManager.default.currentDirectoryPath,
        sourcePID: pid,
        deepLinkURL: options["--url"],
        appBundleID: options["--bundle"]
    )
    sendEvent(payload, socketPath: options["--socket"] ?? TaskSocketAddress.defaultSocketPath())
    return true
}

_ = signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case nil, "--help", "-h":
    print(usage)
case "hook":
    runHook(arguments.dropFirst())
case let command?:
    if !runTaskCommand(command, arguments: arguments.dropFirst()) {
        FileHandle.standardError.write(Data("\(usage)\n".utf8))
        exit(2)
    }
}
