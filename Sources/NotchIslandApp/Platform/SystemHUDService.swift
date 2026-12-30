import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Darwin
import NotchIslandDomain
import ObjectiveC

final class SystemHUDService: SystemHUDIntercepting {
    var onHUDEvent: (@MainActor (HUDEvent) -> Void)?
    var isRunning: Bool { eventTap != nil }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var generation = 0
    private var consumedKeyCodes: Set<Int> = []

    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var observedAudioDevice: AudioDeviceID = kAudioObjectUnknown
    private var observedDeviceProperties: [AudioObjectPropertyAddress] = []
    private var devicePropertyListener: AudioObjectPropertyListenerBlock?
    private var lastObservedVolume: Float?
    private var lastObservedMute: Bool?
    private var suppressAudioObserverUntil: ContinuousClock.Instant?

    func startIfPossible() -> Bool {
        if isRunning { return true }
        guard AXIsProcessTrusted(),
              let tap = CGEvent.tapCreate(
                  tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                  eventsOfInterest: CGEventMask(1) << 14,
                  callback: { proxy, type, event, userInfo in SystemHUDService.handleEvent(proxy, type, event, userInfo) },
                  userInfo: Unmanaged.passUnretained(self).toOpaque()
              )
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        startAudioPropertyObservers()
        return true
    }

    func stop() {
        generation += 1
        consumedKeyCodes.removeAll()
        stopAudioPropertyObservers()
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    func toggleVolumeMute() -> HUDEvent? {
        guard let event = Self.changeVolume(by: nil) else { return nil }
        recordLocalVolumeWrite(volume: Float(event.value), isMuted: event.isMuted)
        return event
    }

    isolated deinit {
        stop()
    }

    private nonisolated static func handleEvent(
        _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ userInfo: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        let unchanged = Unmanaged.passUnretained(event)
        guard let userInfo else { return unchanged }
        let service = Unmanaged<SystemHUDService>.fromOpaque(userInfo).takeUnretainedValue()
        // The tap is attached to the main run loop. Its filtering decision must be synchronous.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated {
                if let tap = service.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            }
            return unchanged
        }
        guard type.rawValue == 14, let key = NSEvent(cgEvent: event), key.subtype.rawValue == 8 else {
            return unchanged
        }
        let keyState = (key.data1 & 0xFF00) >> 8
        let code = (key.data1 >> 16) & 0xFFFF
        if keyState == 0x0A {
            let fine = key.modifierFlags.contains([.option, .shift])
            let consumed = MainActor.assumeIsolated { service.handleKeyDown(code, fineStep: fine) }
            return consumed ? nil : unchanged
        }
        if keyState == 0x0B {
            let consumedUp = MainActor.assumeIsolated { service.consumeMatchingKeyUp(code) }
            return consumedUp ? nil : unchanged
        }
        return unchanged
    }

    private func consumeMatchingKeyUp(_ code: Int) -> Bool {
        consumedKeyCodes.remove(code) != nil
    }

    private func handleKeyDown(_ code: Int, fineStep: Bool) -> Bool {
        let step: Float = fineStep ? 1.0 / 64 : 1.0 / 16
        let hud: HUDEvent?
        switch code {
        case 0: hud = Self.changeVolume(by: step)
        case 1: hud = Self.changeVolume(by: -step)
        case 7: hud = Self.changeVolume(by: nil)
        case 2: hud = Self.changeDisplayBrightness(by: step)
        case 3: hud = Self.changeDisplayBrightness(by: -step)
        case 21: hud = Self.changeKeyboardBrightness(by: 1.0 / 16)
        case 22: hud = Self.changeKeyboardBrightness(by: -1.0 / 16)
        default: hud = nil
        }
        guard let hud else { return false }
        consumedKeyCodes.insert(code)
        if hud.kind == .volume {
            recordLocalVolumeWrite(volume: Float(hud.value), isMuted: hud.isMuted)
        }
        let currentGeneration = generation
        Task { @MainActor [weak self] in
            guard let self, generation == currentGeneration, isRunning else { return }
            onHUDEvent?(hud)
        }
        return true
    }

    // MARK: - CoreAudio External Volume/Mute Observation

    private func recordLocalVolumeWrite(volume: Float, isMuted: Bool) {
        lastObservedVolume = volume
        lastObservedMute = isMuted
        suppressAudioObserverUntil = ContinuousClock.now + .milliseconds(280)
    }

    private func startAudioPropertyObservers() {
        guard defaultDeviceListener == nil else { return }
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.reattachActiveOutputDeviceListeners()
            }
        }
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            DispatchQueue.main,
            block
        ) == noErr {
            defaultDeviceListener = block
        }
        reattachActiveOutputDeviceListeners()
    }

    private func stopAudioPropertyObservers() {
        detachActiveOutputDeviceListeners()
        if let defaultDeviceListener {
            var defaultAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddr,
                DispatchQueue.main,
                defaultDeviceListener
            )
            self.defaultDeviceListener = nil
        }
        lastObservedVolume = nil
        lastObservedMute = nil
        suppressAudioObserverUntil = nil
    }

    private func detachActiveOutputDeviceListeners() {
        if observedAudioDevice != kAudioObjectUnknown, let listener = devicePropertyListener {
            for var addr in observedDeviceProperties {
                _ = AudioObjectRemovePropertyListenerBlock(observedAudioDevice, &addr, DispatchQueue.main, listener)
            }
        }
        observedAudioDevice = kAudioObjectUnknown
        observedDeviceProperties.removeAll()
        devicePropertyListener = nil
    }

    private func reattachActiveOutputDeviceListeners() {
        detachActiveOutputDeviceListeners()
        guard let device = Self.defaultOutputDeviceID() else {
            lastObservedVolume = nil
            lastObservedMute = nil
            return
        }

        // Snapshot baseline for the newly active output device without emitting a spurious HUD.
        lastObservedVolume = Self.readOutputVolume(device: device)
        lastObservedMute = Self.readOutputMute(device: device)

        let candidates: [AudioObjectPropertyAddress] = [
            AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 1
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 2
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 1
            )
        ]

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.handleExternalAudioPropertyChanged()
            }
        }
        var registered: [AudioObjectPropertyAddress] = []
        for var addr in candidates {
            guard AudioObjectHasProperty(device, &addr) else { continue }
            if AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, listener) == noErr {
                registered.append(addr)
            }
        }
        if !registered.isEmpty {
            observedAudioDevice = device
            observedDeviceProperties = registered
            devicePropertyListener = listener
        }
    }

    private func handleExternalAudioPropertyChanged() {
        guard isRunning else { return }
        guard let device = Self.defaultOutputDeviceID(),
              let volume = Self.readOutputVolume(device: device),
              volume.isFinite
        else { return }
        let isMuted = Self.readOutputMute(device: device) ?? false

        if let suppressUntil = suppressAudioObserverUntil, ContinuousClock.now < suppressUntil {
            lastObservedVolume = volume
            lastObservedMute = isMuted
            return
        }

        let volumeChanged = lastObservedVolume.map { abs($0 - volume) >= 0.004 } ?? false
        let muteChanged = lastObservedMute.map { $0 != isMuted } ?? false
        lastObservedVolume = volume
        lastObservedMute = isMuted

        guard volumeChanged || muteChanged else { return }
        let event = HUDEvent(kind: .volume, value: Double(volume), isMuted: isMuted)
        let currentGeneration = generation
        Task { @MainActor [weak self] in
            guard let self, generation == currentGeneration, isRunning else { return }
            onHUDEvent?(event)
        }
    }

    // MARK: - CoreAudio Read/Write Helpers

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        let output = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard let device = readProperty(AudioObjectID(kAudioObjectSystemObject), output, initial: AudioDeviceID(0)),
              device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    private static func readOutputVolume(device: AudioDeviceID) -> Float? {
        let virtualMain = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if let v = readProperty(device, virtualMain, initial: Float32(0)), v.isFinite {
            return v
        }
        let mainScalar = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if let v = readProperty(device, mainScalar, initial: Float32(0)), v.isFinite {
            return v
        }
        let channels: [Float] = ([1, 2] as [AudioObjectPropertyElement]).compactMap { elem in
            let addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            guard let v = readProperty(device, addr, initial: Float32(0)), v.isFinite else { return nil }
            return v
        }
        guard !channels.isEmpty else { return nil }
        return channels.reduce(0, +) / Float(channels.count)
    }

    private static func writeOutputVolume(device: AudioDeviceID, value: Float) -> Bool {
        let virtualMain = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if writeProperty(device, virtualMain, value: Float32(value)) {
            return true
        }
        let mainScalar = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if writeProperty(device, mainScalar, value: Float32(value)) {
            return true
        }
        var wroteAny = false
        for elem: UInt32 in [1, 2] {
            let addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            if writeProperty(device, addr, value: Float32(value)) {
                wroteAny = true
            }
        }
        return wroteAny
    }

    private static func readOutputMute(device: AudioDeviceID) -> Bool? {
        for elem: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            let addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            if let value = readProperty(device, addr, initial: UInt32(0)) {
                return value != 0
            }
        }
        return nil
    }

    private static func writeOutputMute(device: AudioDeviceID, muted: Bool) -> Bool {
        let raw: UInt32 = muted ? 1 : 0
        let mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if writeProperty(device, mainAddr, value: raw) {
            return true
        }
        var wroteAny = false
        for elem: UInt32 in [1, 2] {
            let addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            if writeProperty(device, addr, value: raw) {
                wroteAny = true
            }
        }
        return wroteAny
    }

    private static func changeVolume(by step: Float?) -> HUDEvent? {
        guard let device = defaultOutputDeviceID(),
              let volume = readOutputVolume(device: device),
              volume.isFinite
        else { return nil }
        let isMuted = readOutputMute(device: device) ?? false

        if let step {
            let next = min(max(volume + step, 0), 1)
            guard writeOutputVolume(device: device, value: next) else { return nil }
            if isMuted {
                _ = writeOutputMute(device: device, muted: false)
            }
            return HUDEvent(kind: .volume, value: Double(next), isMuted: false)
        }

        let targetMuted = !isMuted
        guard writeOutputMute(device: device, muted: targetMuted) else { return nil }
        return HUDEvent(kind: .volume, value: Double(volume), isMuted: targetMuted)
    }

    private static func readProperty<Value>(
        _ device: AudioObjectID, _ property: AudioObjectPropertyAddress, initial: Value
    ) -> Value? {
        var property = property
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &property, 0, nil, &size, $0)
        }
        return status == noErr && size == UInt32(MemoryLayout<Value>.size) ? value : nil
    }

    private static func writeProperty<Value>(
        _ device: AudioObjectID, _ property: AudioObjectPropertyAddress, value: Value
    ) -> Bool {
        var property = property
        var writable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &property, &writable) == noErr, writable.boolValue
        else { return false }
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<Value>.size), $0) == noErr
        }
    }

    private static func activeBuiltInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
        let active = displays.prefix(Int(count))
        let pointer = CGEvent(source: nil)?.location
        let display = pointer.flatMap { point in active.first { CGDisplayBounds($0).contains(point) } }
            ?? CGMainDisplayID()
        return active.contains(display) && CGDisplayIsBuiltin(display) != 0 ? display : nil
    }

    private static func changeDisplayBrightness(by step: Float) -> HUDEvent? {
        guard let display = activeBuiltInDisplay(), let functions = DisplayBrightness.shared else { return nil }
        var brightness: Float = 0
        guard functions.read(display, &brightness) == 0, brightness.isFinite else { return nil }
        let next = min(max(brightness + step, 0), 1)
        guard functions.write(display, next) == 0 else { return nil }
        return HUDEvent(kind: .brightness, value: Double(next))
    }

    private static func changeKeyboardBrightness(by step: Float) -> HUDEvent? {
        guard let keyboard = KeyboardBacklight.shared else { return nil }
        let brightness = keyboard.read(keyboard.client, keyboard.readSelector, 1)
        guard brightness.isFinite, brightness >= 0 else { return nil }
        let next = min(max(brightness + step, 0), 1)
        guard keyboard.write(keyboard.client, keyboard.writeSelector, next, 1) else { return nil }
        return HUDEvent(kind: .keyboardBacklight, value: Double(next))
    }
}

private struct DisplayBrightness {
    typealias Read = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Write = @convention(c) (CGDirectDisplayID, Float) -> Int32

    let read: Read
    let write: Write

    static let shared: Self? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let framework = dlopen(path, RTLD_LAZY) else { return nil }
        guard let read = dlsym(framework, "DisplayServicesGetBrightness"),
              let write = dlsym(framework, "DisplayServicesSetBrightness") else {
            dlclose(framework)
            return nil
        }
        return Self(read: unsafeBitCast(read, to: Read.self), write: unsafeBitCast(write, to: Write.self))
    }()
}

private struct KeyboardBacklight {
    typealias Make = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>?
    typealias Read = @convention(c) (AnyObject, Selector, UInt64) -> Float
    typealias Write = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    let client: NSObject
    let readSelector: Selector
    let writeSelector: Selector
    let read: Read
    let write: Write

    static let shared: Self? = {
        let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
        guard dlopen(path, RTLD_LAZY) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient")
        else { return nil }
        let makeSelector = NSSelectorFromString("new")
        let readSelector = NSSelectorFromString("brightnessForKeyboard:")
        let writeSelector = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let makeMethod = class_getClassMethod(type, makeSelector),
              let readMethod = class_getInstanceMethod(type, readSelector),
              let writeMethod = class_getInstanceMethod(type, writeSelector),
              let readEncoding = method_getTypeEncoding(readMethod),
              let writeEncoding = method_getTypeEncoding(writeMethod),
              String(cString: readEncoding) == "f24@0:8Q16",
              String(cString: writeEncoding) == "B28@0:8f16Q20"
        else { return nil }
        // The private selectors take a UInt64 keyboard ID and exchange scalar values.
        let make = unsafeBitCast(method_getImplementation(makeMethod), to: Make.self)
        guard let client = make(type as AnyObject, makeSelector)?.takeRetainedValue() else { return nil }
        return Self(
            client: client, readSelector: readSelector, writeSelector: writeSelector,
            read: unsafeBitCast(method_getImplementation(readMethod), to: Read.self),
            write: unsafeBitCast(method_getImplementation(writeMethod), to: Write.self)
        )
    }()
}
