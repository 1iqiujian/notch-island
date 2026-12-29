import Carbon
import CoreWLAN
import Foundation
import IOKit.ps
import NotchIslandDomain

final class SystemStatusMonitorService: NSObject, SystemStatusMonitoring {
    var onUpdate: (@MainActor (SystemStatusSnapshot) -> Void)?

    private struct ClockPrefs: Equatable {
        let showSeconds: Bool
        let showDayOfWeek: Bool
        let showDate: Bool
        let use24Hour: Bool
    }

    private let notifications = DistributedNotificationCenter.default()
    private let inputChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    private var clockTask: Task<Void, Never>?
    private var metricsTask: Task<Void, Never>?
    private var lastSnapshot: SystemStatusSnapshot?
    private let clockFormatter = DateFormatter()
    private var clockLocale: Locale?
    private var lastClockPrefs: ClockPrefs?
    private var cachedInput: (label: String, id: String) = ("En", "")
    private var cachedWiFi: (poweredOn: Bool, connected: Bool, bars: Int) = (true, false, 0)
    private var cachedBattery: (percentage: Int?, charging: Bool, pluggedIn: Bool) = (nil, false, false)

    func currentSnapshot() -> SystemStatusSnapshot {
        refreshHardwareMetrics()
        return makeSnapshot(at: .now)
    }

    func start() {
        guard clockTask == nil else { return }
        notifications.addObserver(
            self, selector: #selector(inputSourceDidChange(_:)), name: inputChanged,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        refreshHardwareMetrics()
        publishClockTick()

        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                let showSeconds = self?.readClockPrefs().showSeconds ?? false
                let now = Date.now.timeIntervalSince1970
                let sleepSeconds: Double
                if showSeconds {
                    let frac = now.truncatingRemainder(dividingBy: 1.0)
                    sleepSeconds = max(0.05, 1.0 - frac + 0.01)
                } else {
                    let sec = now.truncatingRemainder(dividingBy: 60.0)
                    sleepSeconds = max(0.2, 60.0 - sec + 0.02)
                }
                do {
                    try await Task.sleep(for: .seconds(sleepSeconds))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.publishClockTick()
            }
        }
        metricsTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.refreshHardwareMetrics()
                self.publishClockTick()
            }
        }
    }

    func stop() {
        guard clockTask != nil else { return }
        clockTask?.cancel()
        clockTask = nil
        metricsTask?.cancel()
        metricsTask = nil
        notifications.removeObserver(self, name: inputChanged, object: nil)
        lastSnapshot = nil
    }

    isolated deinit {
        stop()
    }

    @objc private nonisolated func inputSourceDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, clockTask != nil else { return }
            self.cachedInput = self.inputSource()
            self.publishClockTick()
        }
    }

    private func refreshHardwareMetrics() {
        cachedInput = inputSource()
        cachedWiFi = wifiStatus()
        cachedBattery = batteryStatus()
    }

    private func publishClockTick() {
        let snapshot = makeSnapshot(at: .now)
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onUpdate?(snapshot)
    }

    private func makeSnapshot(at date: Date) -> SystemStatusSnapshot {
        SystemStatusSnapshot(
            inputSourceLabel: cachedInput.label,
            inputSourceID: cachedInput.id,
            isWiFiPoweredOn: cachedWiFi.poweredOn,
            isWiFiConnected: cachedWiFi.connected,
            wifiSignalBars: cachedWiFi.bars,
            batteryPercentage: cachedBattery.percentage,
            isBatteryCharging: cachedBattery.charging,
            isBatteryPluggedIn: cachedBattery.pluggedIn,
            clockText: clockText(at: date)
        )
    }

    private func readClockPrefs() -> ClockPrefs {
        let defaults = UserDefaults(suiteName: "com.apple.menuextra.clock")
        let showSeconds = defaults?.bool(forKey: "ShowSeconds") ?? false
        let showDayOfWeek: Bool = defaults?.object(forKey: "ShowDayOfWeek") == nil
            ? true
            : (defaults?.bool(forKey: "ShowDayOfWeek") ?? true)
        // macOS ShowDate: 0 = when space allows (show), 1 = always, 2 = never.
        let showDateRaw = defaults?.object(forKey: "ShowDate") as? Int ?? 0
        let showDate = showDateRaw != 2
        let use24Hour: Bool
        if let explicit24 = defaults?.object(forKey: "Show24Hour") as? Bool {
            use24Hour = explicit24
        } else {
            use24Hour = !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: Locale.current)?.contains("a") ?? false)
        }
        return ClockPrefs(
            showSeconds: showSeconds,
            showDayOfWeek: showDayOfWeek,
            showDate: showDate,
            use24Hour: use24Hour
        )
    }

    private func clockText(at date: Date) -> String {
        let locale = Locale.current
        let prefs = readClockPrefs()
        if clockLocale != locale || lastClockPrefs != prefs {
            clockLocale = locale
            lastClockPrefs = prefs
            clockFormatter.locale = locale
            clockFormatter.timeZone = .autoupdatingCurrent
            if locale.language.languageCode?.identifier == "zh" {
                var parts: [String] = []
                if prefs.showDate { parts.append("M月d日") }
                if prefs.showDayOfWeek { parts.append("EEE") }
                parts.append(prefs.showSeconds ? "HH:mm:ss" : "HH:mm")
                clockFormatter.dateFormat = parts.joined(separator: " ")
            } else {
                var template = ""
                if prefs.showDate { template += "MMMd" }
                if prefs.showDayOfWeek { template += "EEE" }
                template += prefs.showSeconds ? "jms" : "jm"
                clockFormatter.setLocalizedDateFormatFromTemplate(template)
            }
        }
        return clockFormatter.string(from: date)
    }

    private func inputSource() -> (label: String, id: String) {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return ("En", "") }
        func property(_ key: CFString) -> String {
            guard let value = TISGetInputSourceProperty(source, key) else { return "" }
            return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
        }
        let name = property(kTISPropertyLocalizedName)
        let id = property(kTISPropertyInputSourceID)
        let text = "\(name) \(id)".lowercased()
        if ["微信", "wechat"].contains(where: { text.contains($0) }) { return ("微", id) }
        if ["拼音", "中文", "五笔", "搜狗", "鼠须管", "pinyin", "wubi", "sogou", "squirrel", ".scim"]
            .contains(where: { text.contains($0) }) {
            return ("中", id)
        }
        if ["abc", "u.s.", "英文", "english"].contains(where: { text.contains($0) }) || id.hasSuffix(".US") {
            return ("En", id)
        }
        let compactName = name.filter { !$0.isWhitespace }
        return (compactName.isEmpty ? "En" : String(compactName.prefix(2)), id)
    }

    private func wifiStatus() -> (poweredOn: Bool, connected: Bool, bars: Int) {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else {
            return (false, false, 0)
        }
        let rssi = interface.rssiValue()
        let rate = interface.transmitRate()
        guard rssi < 0 || rate > 0 else { return (true, false, 0) }
        if rssi >= -60 && rssi < 0 { return (true, true, 3) }
        if rssi >= -75 && rssi < 0 { return (true, true, 2) }
        return (true, true, 1)
    }

    private func batteryStatus() -> (percentage: Int?, charging: Bool, pluggedIn: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return (nil, false, false) }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let capacity = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            let percentage = Int((100 * Double(capacity) / Double(maximum)).rounded())
            return (
                min(max(percentage, 0), 100),
                description[kIOPSIsChargingKey] as? Bool ?? false,
                description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            )
        }
        return (nil, false, false)
    }
}
