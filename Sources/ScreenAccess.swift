import AppKit
import ScreenCaptureKit

@MainActor
final class ScreenAccess {
    enum Result: Equatable {
        case available, unconfirmed, denied, failure(String), busy
    }

    var confirmed: () -> Void = {}
    var recovery: () -> Void = {}
    var openSettings: () -> Void = {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate()
        return alert.runModal()
    }
    private let preflight: () -> Bool
    private let verify: () async throws -> Void
    private var checking = false
    private var lastVerification: Result = .unconfirmed
    private var showingAlert = false

    init(preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         verify: @escaping () async throws -> Void = {
             // User-initiated only. Ask the actual framework, without taking a screenshot.
             _ = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
         }) {
        self.preflight = preflight
        self.verify = verify
    }

    static func classify(_ error: Error) -> Result {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue {
            return .denied
        }
        return .failure("\(ns.localizedDescription)\n\(ns.domain) (\(ns.code))")
    }

    // A failed preflight alone doesn't tell us whether this is a first run, an
    // explicitly denied request, or a stale TCC signature after an update.
    func status(confirm: Bool = false) async -> Result {
        guard !checking else { return .busy }
        if !confirm { return preflight() ? .available : lastVerification }
        checking = true
        defer { checking = false }
        do {
            try await verify()
            lastVerification = .available
            return .available
        } catch {
            let result = Self.classify(error)
            lastVerification = result == .denied ? .denied : .unconfirmed
            return result
        }
    }

    @discardableResult
    func check(reportSuccess: Bool = false) async -> Bool {
        guard !showingAlert else { return false }
        switch await status() {
        case .available:
            if !reportSuccess { return true }
        case .unconfirmed:
            let answer = show(L10n.accessUnknown, L10n.accessUnknownDetail, [L10n.requestAccess, L10n.troubleshoot, L10n.later])
            if answer == .alertSecondButtonReturn { recovery() }
            guard answer == .alertFirstButtonReturn else { return false }
        case .denied:
            let answer = show(L10n.accessDenied, L10n.accessDeniedDetail,
                              [L10n.openSettings, L10n.requestAccess, L10n.troubleshoot, L10n.cancel])
            if answer == .alertFirstButtonReturn { openSettings() }
            if answer == .alertThirdButtonReturn { recovery() }
            guard answer == .alertSecondButtonReturn else { return false }
        case .busy, .failure: return false
        }

        // ScreenCaptureKit can report userDeclined while macOS still owns the prompt.
        // Leave focus there and offer settings only on a subsequent user action.
        switch await status(confirm: true) {
        case .available:
            confirmed()
            // A capture interrupted by a permission request must be started again.
            return reportSuccess
        case .failure(let detail): show(L10n.serviceError, detail)
        default: break
        }
        return false
    }

    func captureFailed(_ error: Error) {
        lastVerification = .unconfirmed
        switch Self.classify(error) {
        case .denied:
            lastVerification = .denied
            PinFeedback.notify(L10n.accessDenied)
        case .failure(let detail):
            show(L10n.serviceError, detail)
        default: break
        }
    }

    @discardableResult
    private func show(_ title: String, _ text: String, _ buttons: [String] = [L10n.ok]) -> NSApplication.ModalResponse {
        showingAlert = true
        defer { showingAlert = false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        if buttons.count > 1 { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        return runAlert(alert)
    }
}
