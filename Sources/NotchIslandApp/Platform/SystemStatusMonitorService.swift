import Carbon
import CoreWLAN
import Foundation
import IOKit.ps
import NotchIslandDomain

final class SystemStatusMonitorService: NSObject, SystemStatusMonitoring {
    var onUpdate: (@MainActor (SystemStatusSnapshot) -> Void)?

    private let notifications = DistributedNotificationCenter.default()
    private let inputChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    private var clockTask: Task<Void, Never>?
    private var metricsTask: Task<Void, Never>?
    private var lastSnapshot: SystemStatusSnapshot?
    private let clockFormatter = DateFormatter()
    private var clockLocale: Locale?

    func currentSnapshot() -> SystemStatusSnapshot {
        let input = inputSource()
        let wifi = wifiStatus()
        let battery = batteryStatus()
        return SystemStatusSnapshot(
            inputSourceLabel: input.label,
            inputSourceID: input.id,
            isWiFiPoweredOn: wifi.poweredOn,
            isWiFiConnected: wifi.connected,
            wifiSignalBars: wifi.bars,
            batteryPercentage: battery.percentage,
            isBatteryCharging: battery.charging,
            isBatteryPluggedIn: battery.pluggedIn,
            clockText: clockText(at: .now)
        )
    }

    func start() {
        guard clockTask == nil else { return }
        notifications.addObserver(
            self, selector: #selector(inputSourceDidChange(_:)), name: inputChanged,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                let seconds = Date.now.timeIntervalSince1970
                let untilMinute = 60 - seconds.truncatingRemainder(dividingBy: 60)
                do {
                    try await Task.sleep(for: .seconds(untilMinute))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.publish()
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
                self.publish()
            }
        }
        publish()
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
            publish()
        }
    }

    private func publish() {
        let snapshot = currentSnapshot()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onUpdate?(snapshot)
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

    private func clockText(at date: Date) -> String {
        let locale = Locale.current
        if clockLocale != locale {
            clockLocale = locale
            clockFormatter.locale = locale
            clockFormatter.timeZone = .autoupdatingCurrent
            if locale.language.languageCode?.identifier == "zh" {
                clockFormatter.dateFormat = "M月d日 EEE HH:mm"
            } else {
                clockFormatter.setLocalizedDateFormatFromTemplate("MMMdEEEjm")
            }
        }
        return clockFormatter.string(from: date)
    }
}
