import AppKit

extension Engine {
    var needsInstall: Bool {
        guard let pack else { return false }
        return OCRStore.standard.installed(pack) == nil
    }
    var choiceTitle: String { needsInstall ? L10n.ocrOptional(name) : name }
}

@MainActor
final class OCRInstaller {
    private(set) var installing: Engine?
    var changed: () -> Void = {}
    private(set) var retry: Engine?
    private var report: (() -> String)?
    var detail: String {
        if let installing { return L10n.ocrInstalling(installing.name) }
        return report?() ?? L10n.ocrHint
    }
    func clearReport() { report = nil; retry = nil }

    func install(_ engine: Engine, updates: Updates) {
        guard installing == nil, let pack = engine.pack else { return }
        let current = LocalUpdate.folder.appendingPathComponent(pack.filename + ".snapocr")
        let legacy = LocalUpdate.folder.appendingPathComponent("Snapin-" + pack.rawValue + ".snapocr")
        let local = !FileManager.default.fileExists(atPath: current.path) && FileManager.default.fileExists(atPath: legacy.path)
            ? legacy : current
        let remote = OCRDownload.configured
        let available = FileManager.default.fileExists(atPath:local.path)
        if !available && remote == nil {
            retry = engine
            report = { L10n.ocrMissing(local.lastPathComponent) }
            changed()
            return
        }
        let alert = NSAlert()
        NSApp.activate()
        alert.messageText = L10n.ocrInstallTitle(engine.name)
        alert.informativeText = remote.map { L10n.ocrRemoteDetail($0.base.host!) } ?? L10n.ocrLocalDetail(local.lastPathComponent)
        alert.addButton(withTitle:L10n.ocrInstall)
        alert.addButton(withTitle:L10n.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearReport()
        installing = engine
        changed()
        Task {
            do {
                if available {
                    do { try await Reader.shared.install(local,for:engine) }
                    catch OCRStore.Failure.notNewer {
                        guard let remote else { throw OCRStore.Failure.notNewer }
                        try await remote.install(engine)
                    }
                } else if let remote { try await remote.install(engine) }
                Engine.preferred = engine
                report = { L10n.ocrReady(engine.name) }
            } catch {
                switch error {
                case OCRStore.Failure.notNewer: report = { L10n.currentVersion }
                case OCRStore.Failure.incompatible: report = { L10n.ocrNeedsApp }
                default:
                    retry = engine
                    report = { L10n.ocrFailed }
                }
            }
            installing = nil
            changed()
        }
    }
}
