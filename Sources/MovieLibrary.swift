import AppKit
import AVFoundation
import UniformTypeIdentifiers

// Keep the lifetime of an export independent of the window that submitted it.
@MainActor
final class MovieLibrary: NSObject {
    private(set) var editors = [MovieEditor]()
    private(set) var jobs = [MovieExport]()
    private var task: Task<Void, Never>?
    private var progress = 0.0
    private let history: MovieHistory
    private var historyWindow: MovieHistoryWindow?
    private var picker: NSOpenPanel?
    private var opening = Set<URL>()
    private var saving = 0
    private var quitWhenDone = false
    private var active: () -> Bool
    var changed: () -> Void = {}
    private var writing: Bool { saving > 0 || !jobs.isEmpty }
    var busy: Bool { writing || !editors.isEmpty || !opening.isEmpty || picker != nil }
    var retake: ((CGRect) -> Void)?

    init(history: MovieHistory = MovieHistory(), active: @escaping () -> Bool) {
        self.history = history
        self.active = active
        super.init()
        history.changed = { [weak self] in
            guard let self else { return }
            if historyWindow?.isVisible == true { historyWindow?.reload() }
        }
    }

    func refreshLanguage() {
        historyWindow?.refreshLanguage()
        editors.forEach { $0.refresh() }
    }

    @objc func showHistory() {
        if historyWindow == nil {
            let window = MovieHistoryWindow(history: history)
            window.openVideo = { [weak self] in self?.requestOpen($0) }
            window.chooseVideo = { [weak self] in self?.chooseVideo() }
            historyWindow = window
        }
        historyWindow?.present()
    }

    @objc private func chooseVideo() {
        if let picker { picker.makeKeyAndOrderFront(nil); return }
        let panel = NSOpenPanel()
        picker = panel
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate()
        panel.begin { [weak self] response in
            self?.picker = nil
            if response == .OK, let url = panel.url { self?.requestOpen(url) }
        }
    }

    func requestOpen(_ url: URL) {
        Task {
            do { try await openVideo(url) }
            catch { PinFeedback.notify(error.localizedDescription, kind: .error) }
        }
    }

    enum OpenError: LocalizedError {
        case missing, unsupported
        var errorDescription: String? { self == .missing ? L10n.movieMissing : L10n.movieUnsupported }
    }

    func openVideo(_ url: URL) async throws {
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()) else {
            throw OpenError.unsupported
        }
        let url = url.standardizedFileURL
        if let editor = editors.first(where: { $0.file.savedOriginal?.standardizedFileURL == url }) {
            editor.present()
            return
        }
        guard opening.insert(url).inserted else { return }
        defer { opening.remove(url) }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw OpenError.missing }
        let file = MovieFile(opening: url)
        guard let duration = try? await file.duration() else { throw OpenError.unsupported }
        let original = MovieEdits(duration: duration)
        open(file, original: original, draft: MovieDraft(original)).present()
    }

    func preview(_ file: MovieFile, duration: CMTime, area: CGRect,
                 folder: URL = MovieSaveFolder().preferred, fallback: URL = MovieSaveFolder.downloads) {
        let original = MovieEdits(duration: duration)
        saving += 1
        file.savingOriginal = true
        let editor = open(file, original: original, draft: MovieDraft(original))
        editor.retake = { [weak self] in self?.retake?(area) }
        editor.present()
        Task(priority: .userInitiated) {
            do {
                let url = try await file.saveOriginal(in: folder, fallback: fallback)
                file.savedOriginal = url
                history.record(url, duration: duration.seconds, kind: .recording)
                let message = url.deletingLastPathComponent().path == folder.path
                    ? L10n.movieAutoSaved : L10n.movieSavedInDownloads
                notice(message, kind: .success, action: L10n.movieReveal) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                quitWhenDone = false
                // Closing a preview while an automatic save runs is safe.
                // On failure keep the original available for a manual save.
                let owner = editors.first { $0.file === file && $0.edits == original }
                    ?? open(file, original: original, draft: MovieDraft(original))
                notice(L10n.movieAutoSaveFailed, kind: .error, action: L10n.moviePreview) { [weak owner] in
                    owner?.present()
                }
            }
            file.savingOriginal = false
            saving -= 1
            for editor in editors where editor.file === file { editor.refresh() }
            writingChanged()
        }
    }

    private func open(_ file: MovieFile, original: MovieEdits, draft: MovieDraft) -> MovieEditor {
        let editor = MovieEditor(file: file, original: original, draft: draft)
        editor.closed = { [weak self, weak editor] in
            self?.editors.removeAll { $0 === editor }
            self?.changed()
        }
        editor.submit = { [weak self] job in self?.enqueue(job) }
        editors.append(editor)
        changed()
        return editor
    }

    func enqueue(_ job: MovieExport) {
        jobs.append(job)
        changed()
        runNext()
    }

    private func runNext() {
        guard task == nil, let job = jobs.first else { return }
        progress = 0
        task = Task(priority: .utility) { [weak self] in
            do {
                try await job.write { [weak self] fraction in
                    Task { @MainActor in
                        if self?.jobs.first?.id == job.id { self?.progress = fraction }
                    }
                }
                self?.complete(job, error: nil)
            } catch { self?.complete(job, error: error) }
        }
    }

    private func complete(_ job: MovieExport, error: Error?) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs.remove(at: index)
        let owner = editors.first { $0.file === job.file && $0.contains(job.id) }
        owner?.completed(job, success: error == nil)
        if let error {
            quitWhenDone = false
            let editor: MovieEditor
            if let owner, owner.edits == (job.draft?.edits ?? job.edits) {
                editor = owner
            } else {
                editor = open(job.file, original: job.original, draft: job.draft ?? MovieDraft(job.edits))
            }
            let cancelled = error is CancellationError || (index == 0 && task?.isCancelled == true)
            let message = cancelled ? L10n.movieCancelled : L10n.movieError(error.localizedDescription)
            notice(message, kind: cancelled ? .info : .error, action: L10n.movieReview) { [weak editor] in
                editor?.present()
            }
        } else {
            history.record(job.destination, duration: job.edits.duration.seconds,
                           kind: job.edits == job.original ? .copy : .edit)
            notice(L10n.movieSaved, kind: .success, action: L10n.movieReveal) {
                NSWorkspace.shared.activateFileViewerSelecting([job.destination])
            }
        }
        if index == 0 { task = nil; runNext() }
        writingChanged()
    }

    private func writingChanged() {
        changed()
        if quitWhenDone && !writing {
            quitWhenDone = false
            if !active() { NSApp.terminate(nil) }
        }
    }

    private func notice(_ message: String, kind: PinFeedback.Notice, action: String, perform: @escaping () -> Void) {
        Task { [weak self] in
            while self?.active() == true { try? await Task.sleep(for: .milliseconds(500)) }
            PinFeedback.notify(message, kind: kind, actionTitle: action, retry: perform)
        }
    }

    func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: L10n.movieHistory, action: #selector(showHistory), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.movieOpen, action: #selector(chooseVideo), keyEquivalent: "").target = self
        if writing || !editors.isEmpty || !history.entries.isEmpty { menu.addItem(.separator()) }
        if saving > 0 {
            menu.addItem(withTitle: L10n.movieSavingOriginal, action: nil, keyEquivalent: "").isEnabled = false
        }
        for (index, job) in jobs.enumerated() {
            let state = index == 0 ? progress.formatted(.percent.precision(.fractionLength(0))) : L10n.movieQueued
            let item = menu.addItem(
                withTitle: L10n.movieCancelJob(job.destination.lastPathComponent, state),
                action: #selector(cancelJob(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = job.id
        }
        for editor in editors {
            let url = editor.file.savedOriginal ?? editor.file.url
            let item = menu.addItem(
                withTitle: L10n.movieShow(url.lastPathComponent, movieTime(editor.edits.duration.seconds)),
                action: #selector(show(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = editor
        }
        if !history.entries.isEmpty {
            menu.addItem(withTitle: L10n.movieLatest, action: #selector(reveal), keyEquivalent: "").target = self
        }
    }

    @objc private func show(_ item: NSMenuItem) { (item.representedObject as? MovieEditor)?.present() }
    @objc private func reveal() {
        guard let latest = history.entries.first?.url, FileManager.default.fileExists(atPath: latest.path) else {
            PinFeedback.notify(L10n.movieMissing, kind: .error)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([latest])
    }
    @objc private func cancelJob(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let job = jobs.first(where: { $0.id == id }) else { return }
        if job.id == jobs.first?.id { task?.cancel() } else { complete(job, error: CancellationError()) }
    }

    func canQuit() -> Bool {
        if writing {
            let alert = NSAlert()
            alert.messageText = L10n.movieQuitting
            alert.addButton(withTitle: L10n.cancel)
            alert.addButton(withTitle: L10n.movieQuitAfter)
            if alert.runModal() == .alertSecondButtonReturn {
                if !writing { return canQuit() }
                quitWhenDone = true
            }
            return false
        }
        if let editor = editors.first(where: { !$0.saved }) {
            editor.present()
            editor.window?.performClose(nil)
            return false
        }
        for editor in editors { editor.close() }
        return true
    }
}
