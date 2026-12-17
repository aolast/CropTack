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
    var progressChanged: (String) -> Void = { _ in }
    private var download: Progress?
    private(set) var retry: Engine?
    private var report: (() -> String)?
    var detail: String {
        if let download {
            if download.totalUnitCount <= 0 { return L10n.ocrChecking }
            if !download.isFinished {
                let size = ByteCountFormatter.string(fromByteCount:download.totalUnitCount,countStyle:.file)
                return L10n.ocrDownloading(download.fractionCompleted.formatted(.percent.precision(.fractionLength(0))),size)
            }
        }
        if let installing { return L10n.ocrInstalling(installing.name) }
        return report?() ?? L10n.ocrHint
    }
    func clearReport() { report = nil; retry = nil }

    private func fetch(_ engine: Engine, from source: OCRDownload) async throws {
        let progress = Progress(totalUnitCount:-1)
        download = progress
        let refresh = Task {
            var previous = ""
            while !Task.isCancelled {
                let status = detail
                if status != previous { progressChanged(status); previous = status }
                try await Task.sleep(for:.milliseconds(250))
            }
        }
        defer { refresh.cancel(); download = nil }
        try await source.install(engine,progress:progress)
    }

    func install(_ engine: Engine) {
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
        alert.addButton(withTitle:remote != nil && !available ? L10n.ocrDownloadInstall : L10n.ocrInstall)
        alert.addButton(withTitle:L10n.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { changed(); return }
        clearReport()
        installing = engine
        changed()
        Task {
            do {
                if available {
                    do { try await Reader.shared.install(local,for:engine) }
                    catch {
                        // An old or damaged offline copy must not block a fresh download.
                        guard let remote, !Task.isCancelled else { throw error }
                        try await fetch(engine,from:remote)
                    }
                } else if let remote { try await fetch(engine,from:remote) }
                Engine.preferred = engine
                report = { L10n.ocrReady(engine.name) }
            } catch {
                switch error {
                case OCRStore.Failure.notNewer: report = { L10n.currentVersion }
                case OCRStore.Failure.incompatible: report = { L10n.ocrNeedsApp }
                default:
                    retry = engine
                    report = { remote == nil ? L10n.ocrFailed : L10n.ocrDownloadFailed }
                }
            }
            installing = nil
            changed()
        }
    }
}
