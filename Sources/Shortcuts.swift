import AppKit
import Carbon.HIToolbox
import os

enum CaptureShortcut: UInt32, CaseIterable {
    case pin = 1, copy

    var title: String { self == .pin ? L10n.capturePin : L10n.captureCopy }
    var code: UInt32 { UInt32(self == .pin ? kVK_ANSI_A : kVK_ANSI_S) }
}

enum ShortcutPair: String, CaseIterable {
    case standard, controlOption, controlShift, controlOptionShift

    func binding(for command: CaptureShortcut) -> Binding {
        let modifiers: UInt32 = switch self {
        case .standard: command == .pin ? UInt32(optionKey) : UInt32(controlKey | optionKey)
        case .controlOption: UInt32(controlKey | optionKey)
        case .controlShift: UInt32(controlKey | shiftKey)
        case .controlOptionShift: UInt32(controlKey | optionKey | shiftKey)
        }
        return Binding(code: command.code, modifiers: modifiers)
    }
    var bindings: [Binding] { CaptureShortcut.allCases.map(binding(for:)) }

    // Both standard and controlOption use the release app's copy shortcut.
    static func candidates(preferred: Self?, development: Bool) -> [Self] {
        let defaults: [Self] = development ? [.controlShift, .controlOptionShift] : allCases
        guard let preferred else { return defaults }
        return [preferred] + defaults.filter { $0 != preferred }
    }

    var label: String {
        switch self {
        case .standard: L10n.defaultShortcutPair(binding(for: .pin).display, binding(for: .copy).display)
        case .controlOption: L10n.shortcutPair("Control + Option")
        case .controlShift: L10n.shortcutPair("Control + Shift")
        case .controlOptionShift: L10n.shortcutPair("Control + Option + Shift")
        }
    }
}

@MainActor
final class Shortcuts {
    nonisolated static let signature: OSType = 0x534E4150
    private var handler: EventHandlerRef?
    private var keys = [Binding: (EventHotKeyRef, UInt32)]()
    private var serial: UInt32 = 0
    private var stopKey: EventHotKeyRef?
    private var stopRecording: (() -> Void)?
    func installStop(_ stop: (() -> Void)?) -> Bool {
        if let stopKey { UnregisterEventHotKey(stopKey) }
        stopKey = nil
        stopRecording = nil
        guard let stop, handler != nil else { return false }
        guard RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: Self.signature, id: 0), GetApplicationEventTarget(),
            UInt32(kEventHotKeyExclusive), &stopKey) == noErr else { return false }
        stopRecording = stop
        return true
    }
    private(set) var conflictIndex: Int?
    private(set) var bindings = [Binding]()
    func id(for command: CaptureShortcut) -> UInt32 {
        let i = Int(command.rawValue) - 1
        return bindings.indices.contains(i) ? (keys[bindings[i]]?.1 ?? 0) : 0
    }
    private let action: (CaptureShortcut) -> Void
    private(set) var eventTime: CFTimeInterval = 0
    private(set) var active: ShortcutPair?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CropTack", category: "Shortcuts")

    init(action: @escaping (CaptureShortcut) -> Void) {
        self.action = action
    }

    // AppKit's main event loop delivers these events. Keep an explicit receiver
    // instead of consulting the application delegate from an asynchronous task.
    func install(preferred: ShortcutPair?, custom: [Binding]? = nil) {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var key = EventHotKeyID()
            guard let context, let event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == Shortcuts.signature
            else { return OSStatus(eventNotHandledErr) }
            let receiver = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
            let eventTime = GetEventTime(event)
            return MainActor.assumeIsolated {
                if key.id == 0, let stop = receiver.stopRecording { stop(); return noErr }
                guard let command = CaptureShortcut.allCases.first(where: { receiver.id(for: $0) == key.id }) else { return OSStatus(eventNotHandledErr) }
                receiver.log.notice("Received capture shortcut \(command.rawValue)")
                let elapsed = GetCurrentEventTime() - eventTime
                receiver.eventTime = CACurrentMediaTime() - ((0..<5).contains(elapsed) ? elapsed : 0)
                receiver.action(command)
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr, handler != nil else {
            log.error("Cannot install keyboard handler: \(status)")
            return
        }
        if let custom, activate(custom) { return }
        let development = Bundle.main.object(forInfoDictionaryKey: "CropTackDevelopmentVersion") != nil
        for pair in ShortcutPair.candidates(preferred: preferred, development: development) {
            if activate(pair) { return }
        }
    }

    // Switch both shortcuts together. A failure leaves the previous pair intact.
    func activate(_ pair: ShortcutPair) -> Bool {
        guard activate(pair.bindings) else { return false }
        active = pair
        log.notice("Registered global shortcuts: \(pair.rawValue, privacy: .public) A/S")
        return true
    }

    func activate(_ desired: [Binding]) -> Bool {
        guard handler != nil, desired.count == 2, desired[0] != desired[1], desired.allSatisfy(\.valid) else { return false }
        var pending = [Binding: (EventHotKeyRef, UInt32)]()
        for (i, binding) in desired.enumerated() where keys[binding] == nil {
            var ref: EventHotKeyRef?
            serial &+= 1
            let status = RegisterEventHotKey(binding.code, binding.modifiers,
                                             EventHotKeyID(signature: Self.signature, id: serial),
                                             GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
            guard status == noErr, let ref else {
                conflictIndex = i
                pending.values.forEach { UnregisterEventHotKey($0.0) }
                log.error("Shortcut registration failed: \(status)")
                return false
            }
            pending[binding] = (ref, serial)
        }
        for (binding, value) in keys where !desired.contains(binding) {
            UnregisterEventHotKey(value.0)
            keys.removeValue(forKey: binding)
        }
        keys.merge(pending) { _, new in new }
        conflictIndex = nil
        bindings = desired
        active = nil
        return true
    }

    func uninstall() {
        _ = installStop(nil)
        keys.values.forEach { UnregisterEventHotKey($0.0) }
        bindings.removeAll()
        keys.removeAll()
        active = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
