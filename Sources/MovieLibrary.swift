import AppKit
import AVFoundation

// Keep the lifetime of an export independent of the window that submitted it.
@MainActor
final class MovieLibrary: NSObject {
    private(set) var editors = [MovieEditor]()
    private(set) var jobs = [MovieExport]()
    private var task: Task<Void, Never>?
    private var progress = 0.0
    private var latest: URL?
    private var quitWhenDone = false
    private var active: () -> Bool
    var changed: () -> Void = {}
    var busy: Bool { !jobs.isEmpty || !editors.isEmpty }
    var hasMenu: Bool { busy || latest != nil }
    var retake: ((CGRect) -> Void)?

    init(active: @escaping () -> Bool) { self.active = active }

    func preview(_ file: MovieFile, duration: CMTime, area: CGRect) {
        let original = MovieEdits(duration: duration)
        let editor = open(file, original: original, edits: original)
        editor.retake = { [weak self] in self?.retake?(area) }
        editor.present()
    }

    private func open(_ file: MovieFile, original: MovieEdits, edits: MovieEdits) -> MovieEditor {
        let editor = MovieEditor(file: file, original: original, edits: edits)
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
            if let owner, owner.edits == job.edits {
                editor = owner
            } else {
                editor = open(job.file, original: job.original, edits: job.edits)
            }
            let cancelled = error is CancellationError || (index == 0 && task?.isCancelled == true)
            let message = cancelled ? L10n.movieCancelled : L10n.movieError(error.localizedDescription)
            notice(message, kind: cancelled ? .info : .error, action: L10n.movieReview) { [weak editor] in
                editor?.present()
            }
        } else {
            latest = job.destination
            notice(L10n.movieSaved, kind: .success, action: L10n.movieReveal) {
                NSWorkspace.shared.activateFileViewerSelecting([job.destination])
            }
        }
        if index == 0 { task = nil; runNext() }
        changed()
        if quitWhenDone && jobs.isEmpty {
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
        for (index, job) in jobs.enumerated() {
            let state = index == 0 ? progress.formatted(.percent.precision(.fractionLength(0))) : L10n.movieQueued
            let item = menu.addItem(
                withTitle: L10n.movieCancelJob(job.destination.lastPathComponent, state),
                action: #selector(cancelJob(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = job.id
        }
        for (index, editor) in editors.enumerated() {
            let item = menu.addItem(
                withTitle: L10n.movieShow(String(index + 1), movieTime(editor.edits.duration.seconds)),
                action: #selector(show(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = editor
        }
        if latest != nil {
            menu.addItem(withTitle: L10n.movieLatest, action: #selector(reveal), keyEquivalent: "").target = self
        }
    }

    @objc private func show(_ item: NSMenuItem) { (item.representedObject as? MovieEditor)?.present() }
    @objc private func reveal() {
        if let latest { NSWorkspace.shared.activateFileViewerSelecting([latest]) }
    }
    @objc private func cancelJob(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let job = jobs.first(where: { $0.id == id }) else { return }
        if job.id == jobs.first?.id { task?.cancel() } else { complete(job, error: CancellationError()) }
    }

    func canQuit() -> Bool {
        if !jobs.isEmpty {
            let alert = NSAlert()
            alert.messageText = L10n.movieQuitting
            alert.addButton(withTitle: L10n.cancel)
            alert.addButton(withTitle: L10n.movieQuitAfter)
            if alert.runModal() == .alertSecondButtonReturn {
                if jobs.isEmpty { return canQuit() }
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
