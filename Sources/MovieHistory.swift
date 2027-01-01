import AppKit
@preconcurrency import AVFoundation

// Index only successful writes. Never scan the user's recordings folder or
// persist a thumbnail, a working copy, or the path of an unsaved import.
@MainActor
final class MovieHistory {
    struct Entry: Codable, Equatable {
        enum Kind: String, Codable {
            case recording, edit, copy
            var title: String {
                switch self {
                case .recording: L10n.movieOriginal
                case .edit: L10n.movieEdited
                case .copy: L10n.movieCopy
                }
            }
        }
        let url: URL
        let date: Date
        let duration: Double
        let kind: Kind
    }

    private let defaults: UserDefaults
    private let key = "movieHistory"
    private(set) var entries: [Entry]
    var changed: () -> Void = {}

    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func record(_ url: URL, duration: Double, kind: Entry.Kind) {
        insert(Entry(url: url.standardizedFileURL, date: Date(), duration: duration, kind: kind))
    }

    func insert(_ entry: Entry) {
        entries.removeAll { $0.url == entry.url }
        let index = entries.firstIndex { $0.date <= entry.date } ?? entries.count
        entries.insert(entry, at: index)
        entries = Array(entries.prefix(100))
        persist()
    }

    func remove(_ url: URL) {
        entries.removeAll { $0.url == url }
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
        changed()
    }
}

private final class MovieHistoryCell: NSTableCellView {
    private let picture = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let kind = NSTextField(labelWithString: "")
    private let length = NSTextField(labelWithString: "")
    private var thumbnail: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        picture.setAccessibilityElement(false)
        addSubview(picture)
        for label in [name, detail, kind, length] {
            label.lineBreakMode = .byTruncatingMiddle
            label.font = DesignTokens.Font.caption
            addSubview(label)
        }
        name.font = DesignTokens.Font.setting
        length.font = DesignTokens.Font.digits
        kind.alignment = .right
        length.alignment = .right
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, mid = bounds.midY
        picture.frame = CGRect(x: 16, y: mid - 22, width: 78, height: 44)
        let top = isFlipped ? mid - 19 : mid + 1
        let bottom = isFlipped ? mid + 1 : mid - 19
        name.frame = CGRect(x: 106, y: top, width: max(0, w - 216), height: 18)
        detail.frame = CGRect(x: 106, y: bottom, width: max(0, w - 216), height: 18)
        kind.frame = CGRect(x: w - 110, y: top, width: 94, height: 18)
        length.frame = CGRect(x: w - 110, y: bottom, width: 94, height: 18)
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            for label in [name, detail, kind, length] {
                label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor
                    : (label === name ? .labelColor : .secondaryLabelColor)
            }
        }
    }

    func stop() { thumbnail?.cancel(); thumbnail = nil }

    func show(_ entry: MovieHistory.Entry) {
        stop()
        name.stringValue = entry.url.lastPathComponent
        toolTip = entry.url.path
        let language = AppLanguage.current
        let locale = language == .system ? Locale.current : Locale(identifier: language.rawValue)
        let date = entry.date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
        detail.stringValue = L10n.movieHistoryDetail(date, entry.url.deletingLastPathComponent().lastPathComponent)
        kind.stringValue = entry.kind.title
        length.stringValue = movieTime(entry.duration)
        picture.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
        thumbnail = Task { [weak self] in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: entry.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 156, height: 88)
            let time = CMTime(seconds: min(1, entry.duration / 2), preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image, !Task.isCancelled else { return }
            self?.picture.image = NSImage(cgImage: frame, size: .zero)
        }
    }
}

final class MovieHistoryWindow: NSWindow, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let history: MovieHistory
    private var rows = [MovieHistory.Entry]()
    private var removed: MovieHistory.Entry?
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "")
    private let choose = NSButton()
    private let edit = NSButton()
    private let reveal = NSButton()
    private let forget = NSButton()
    private let restore = NSButton()
    var openVideo: (URL) -> Void = { _ in }
    var chooseVideo: () -> Void = {}

    init(history: MovieHistory) {
        self.history = history
        let width: CGFloat = 620, height: CGFloat = 444
        super.init(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        contentMinSize = CGSize(width: 560, height: 280)
        center()
        let root = contentView!
        search.frame = CGRect(x: 16, y: height - 42, width: width - 196, height: 26)
        search.autoresizingMask = [.width, .minYMargin]
        search.delegate = self
        root.addSubview(search)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 56, width: width, height: height - 112))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.frame = CGRect(origin: .zero, size: scroll.contentSize)
        table.autoresizingMask = [.width]
        table.style = .fullWidth
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("video"))
        column.resizingMask = .autoresizingMask
        column.width = 100
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 62
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(editSelected)
        scroll.documentView = table
        root.addSubview(scroll)
        table.sizeLastColumnToFit()
        empty.frame = CGRect(x: 12, y: height / 2 - 10, width: width - 24, height: 20)
        empty.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        root.addSubview(empty)
        func button(_ button: NSButton, _ x: CGFloat, _ w: CGFloat, _ action: Selector, top: Bool = false) {
            button.bezelStyle = .rounded
            button.frame = CGRect(x: x, y: top ? height - 45 : 12, width: w, height: 32)
            button.autoresizingMask = [x > width / 2 ? .minXMargin : .maxXMargin, top ? .minYMargin : .maxYMargin]
            button.target = self
            button.action = action
            root.addSubview(button)
        }
        button(choose, width - 166, 156, #selector(pick), top: true)
        button(forget, 10, 166, #selector(removeSelected))
        button(restore, 176, 82, #selector(undoRemoval))
        button(reveal, width - 270, 146, #selector(revealSelected))
        button(edit, width - 114, 104, #selector(editSelected))
        edit.keyEquivalent = "\r"
        choose.keyEquivalent = "o"
        restore.keyEquivalent = "z"
        initialFirstResponder = table
        refreshLanguage()
    }

    func refreshLanguage() {
        title = L10n.movieHistory
        choose.title = L10n.movieOpen
        edit.title = L10n.movieEdit
        forget.title = L10n.movieForget
        forget.toolTip = L10n.movieForgetHelp
        restore.title = L10n.undo
        reveal.title = L10n.movieReveal
        search.placeholderString = L10n.movieSearch
        search.setAccessibilityLabel(L10n.movieSearch)
        table.setAccessibilityLabel(L10n.movieHistory)
        if isVisible { reload() }
    }

    func present() {
        if isMiniaturized { deminiaturize(nil) }
        reload()
        makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    override func close() {
        removed = nil
        search.stringValue = ""
        rows.removeAll()
        table.reloadData()
        super.close()
    }

    private var selected: MovieHistory.Entry? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }

    func reload() {
        let current = selected?.url
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = history.entries.filter { query.isEmpty || $0.url.lastPathComponent.localizedStandardContains(query) }
        table.reloadData()
        if !rows.isEmpty {
            let index = rows.firstIndex { $0.url == current } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        empty.isHidden = !rows.isEmpty
        empty.stringValue = query.isEmpty ? L10n.movieEmpty : L10n.movieNoResults
        updateActions()
    }

    private func updateActions() {
        for button in [forget, reveal, edit] { button.isEnabled = selected != nil }
        restore.isHidden = removed == nil
    }

    func controlTextDidChange(_ obj: Notification) { reload() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateActions() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("movie")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? MovieHistoryCell ?? MovieHistoryCell()
        cell.identifier = id
        cell.show(rows[row])
        return cell
    }
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        (rowView.view(atColumn: 0) as? MovieHistoryCell)?.stop()
    }

    @objc private func pick() { chooseVideo() }
    @objc private func editSelected() {
        if let selected { openVideo(selected.url) }
    }
    @objc private func revealSelected() {
        guard let selected else { return }
        guard FileManager.default.fileExists(atPath: selected.url.path) else {
            PinFeedback.notify(L10n.movieMissing, kind: .error)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([selected.url])
    }
    @objc private func removeSelected() {
        guard let selected else { return }
        removed = selected
        history.remove(selected.url)
    }
    @objc private func undoRemoval() {
        guard let removed else { return }
        self.removed = nil
        if !history.entries.contains(where: { $0.url == removed.url }) { history.insert(removed) }
        updateActions()
    }
}
