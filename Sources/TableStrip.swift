import AppKit

final class TableStrip: ReadingStrip, NSTextFieldDelegate {
    weak var editor: TableEditor?
    private var field: NSTextField?
    private var actions = [() -> Void]()
    var editing: Bool { field != nil }
    override var canBecomeKey: Bool { editing }

    func rebuildControls() {
        guard let editor, !editing else { return }
        clear()
        actions.removeAll()
        guard let table = editor.table, let range = editor.selection else {
            addRow([label(L10n.gridAreaHint), button(L10n.cancel,#selector(exitEditor))])
            return
        }
        var items = [String]()
        func item(_ title: String, _ action: @escaping () -> Void) {
            items.append(title)
            actions.append(action)
        }
        let cell = range.first
        let row = cell.row, column = cell.column
        item(L10n.aiReview) { [weak self] in self?.proofread() }
        item(L10n.gridAll) { [weak editor] in editor?.select(table.all) }
        item(L10n.gridRow) { [weak editor] in
            editor?.select(CellRange(.init(row:row,column:0),.init(row:row,column:table.columns-1)))
        }
        item(L10n.gridColumn) { [weak editor] in
            editor?.select(CellRange(.init(row:0,column:column),.init(row:table.rows-1,column:column)))
        }
        func divider(_ title: String, _ axis: TextTable.Axis, _ i: Int, _ split: CGFloat?) {
            item(title) { [weak editor] in
                var next = table
                if next.divide(axis,at:i,position:split,insert:split != nil) { editor?.record(next) }
                else { NSSound.beep() }
            }
        }
        if table.merged.isEmpty {
            divider(L10n.splitColumn,.column,column+1,(table.x[column]+table.x[column+1])/2)
            divider(L10n.splitRow,.row,row+1,(table.y[row]+table.y[row+1])/2)
            if column+1 < table.columns { divider(L10n.joinColumn,.column,column+1,nil) }
            if row+1 < table.rows { divider(L10n.joinRow,.row,row+1,nil) }
        }
        if range.count > 1 && !table.merged.contains(range) {
            item(L10n.gridMerge) { [weak editor] in
                var next = table
                next.merge(range)
                editor?.adjusting = false
                editor?.record(next)
            }
        }
        if table.merged.contains(where: { $0.intersects(range) }) {
            item(L10n.gridUnmerge) { [weak editor] in
                var next = table
                next.unmerge(range)
                editor?.record(next)
            }
        }
        if editor.canUndo { item(L10n.undo) { [weak editor] in editor?.history(redo:false) } }
        if editor.canRedo { item(L10n.redo) { [weak editor] in editor?.history(redo:true) } }
        if let i = editor.index, editor.tableCount > 1 {
            let n = editor.tableCount
            item(L10n.gridNext) { [weak editor] in editor?.activate((i+1)%n) }
            item(L10n.gridPrevious) { [weak editor] in editor?.activate((i+n-1)%n) }
        }
        item(L10n.pickGrid) { [weak editor] in editor?.activate(nil) }
        let address = range.count == 1 || table.merged.contains(range) ? cell.address : L10n.gridInfo(String(range.rows.count),String(range.columns.count))
        let adjust = button(editor.adjusting ? L10n.gridSelect : L10n.gridAdjust,#selector(adjust))
        adjust.isEnabled = table.merged.isEmpty
        adjust.toolTip = table.merged.isEmpty ? (editor.adjusting ? L10n.gridHelp : L10n.gridHint) : L10n.unmergeFirst
        let options = menu(items,label:L10n.gridOptions,action:#selector(choose(_:)),pull:true)
        let formats = menu(TableOutput.allCases.map(\.title),label:L10n.gridFormat,action:#selector(export(_:)),pull:true)
        formats.lastItem?.isEnabled = range.rows.count > 1
        formats.menu?.autoenablesItems = false
        addRow([label(address),adjust,options,button(L10n.gridCopy,#selector(copyCells),primary:true),
                formats,button(L10n.done,#selector(exitEditor))])
    }

    func proofread() {
        guard let editor, let selection = editor.selection, let table = editor.table, !editing else { return }
        let draft = ProofDraft(table:table,range:selection)
        let index = editor.index
        requestReview(draft) { [weak editor] changes in
            guard let editor, editor.index == index, editor.selection == selection, var next = editor.table,
                  next.values(selection) == draft.rows else { return }
            for change in changes { next.correct(draft.location(change),to:change.to) }
            editor.record(next)
        }
    }

    @objc private func exitEditor() { editor?.finish() }
    @objc private func adjust() {
        editor?.adjusting.toggle()
        editor?.refresh()
    }
    @objc private func copyCells() { editor?.copyCells() }
    @objc private func export(_ item: NSMenuItem) {
        let i = item.tag
        if TableOutput.allCases.indices.contains(i) { editor?.copyCells(TableOutput.allCases[i]) }
    }
    @objc private func choose(_ item: NSMenuItem) {
        let i = item.tag
        if actions.indices.contains(i) { actions[i]() }
    }

    func editCell() {
        guard let editor, let cell = editor.selection?.first, let table = editor.table, !editing else { return }
        editor.select(CellRange(cell,cell),reveal:true)
        clear()
        let input = NSTextField(frame:CGRect(x:0,y:0,width:230,height:20))
        input.font = DesignTokens.Font.address
        input.isBordered = false
        input.drawsBackground = false
        input.usesSingleLineMode = true
        input.cell?.isScrollable = true
        input.focusRingType = .none
        input.setFrameSize(CGSize(width:230,height:ceil(input.fittingSize.height/2)*2))
        input.stringValue = table.cells[cell.row][cell.column]
        input.setAccessibilityLabel(L10n.gridCell(cell.address))
        input.delegate = self
        field = input
        addRow([label(cell.address),input,button(L10n.cancel,#selector(cancelOperation(_:))),
                button(L10n.reviewApply,#selector(commit),primary:true)])
        editor.viewport()
        makeKey()
        input.selectText(nil)
        if let text = input.currentEditor() as? NSTextView { configure(text) }
    }

    override func cancelOperation(_ sender: Any?) { endInput(apply:false) }
    @objc func commit() { endInput(apply:true) }

    private func endInput(apply: Bool) {
        guard let input = field, let editor, let cell = editor.selection?.first, var table = editor.table else { return }
        let value = input.currentEditor()?.string ?? input.stringValue
        input.abortEditing()
        field = nil
        parent?.makeKey()
        if apply && value != table.cells[cell.row][cell.column] {
            table.correct(cell,to:value)
            editor.record(table)
        } else { editor.refresh() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(cancelOperation(_:)): cancelOperation(nil)
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            commit()
            editor?.move(row:0,column:command == #selector(insertTab(_:)) ? 1 : -1,wrap:true,edit:true)
        case #selector(insertNewline(_:)):
            commit()
            editor?.move(row:1,column:0,edit:true)
        default: return false
        }
        return true
    }
}

final class TableHint: ReadingStrip {
    private var index = 0
    private var expiry: Task<Void,Never>?

    func preview(_ i: Int, on pin: Pin) {
        expiry?.cancel()
        if parent != nil && index == i { return }
        index = i
        let table = pin.tables[i]
        targetRect = table.bounds
        clear()
        let entry = button(L10n.gridFound(String(table.rows),String(table.columns)),#selector(openTable))
        entry.toolTip = L10n.gridHelp
        addRow([entry])
        show(on: pin)
    }

    func leave() {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(300))
            guard !Task.isCancelled, let self, !frame.contains(NSEvent.mouseLocation) else { return }
            detach()
        }
    }

    override init() {
        super.init()
        surface.addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self))
    }

    override func mouseExited(with event: NSEvent) { leave() }
    @objc private func openTable() { (parent as? Pin)?.startGrid(index) }
}
