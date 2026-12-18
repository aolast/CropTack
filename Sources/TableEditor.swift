import AppKit

/// A viewport-sized overlay. Geometry, hit testing and the table model all
/// use image coordinates, including during autoscroll and fractional zoom.
final class TableEditor: NSView {
    private weak var pin: Pin?
    let strip = TableStrip()
    private(set) var index: Int?
    private(set) var selection: CellRange?
    private var anchor: TableCell?
    private var origin: CGPoint?
    private var marquee: CGRect?
    private var dragging: (TextTable.Axis, Int, CGFloat)?
    private var previous = [TextTable]()
    private var future = [TextTable]()
    var adjusting = false
    var table: TextTable? {
        guard let pin, let index, pin.tables.indices.contains(index) else { return nil }
        return pin.tables[index]
    }
    var canUndo: Bool { !previous.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var tableCount: Int { pin?.tables.count ?? 0 }
    private var unit: CGFloat { abs(convert(CGSize(width:1,height:1),from:nil).width) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(pin: Pin, index: Int?) {
        self.pin = pin
        super.init(frame: .zero)
        strip.editor = self
        pin.picture.addSubview(self)
        pin.makeKeyAndOrderFront(nil)
        pin.makeFirstResponder(self)
        activate(index)
        AppColor.accent.observe(self,#selector(refresh))
    }
    required init?(coder: NSCoder) { fatalError() }

    func activate(_ index: Int?) {
        self.index = index
        previous.removeAll()
        future.removeAll()
        adjusting = false
        selection = table?.all
        if let box = table?.bounds, let picture = pin?.picture, !picture.visibleRect.intersects(box) {
            picture.scrollToVisible(box)
        }
        refresh()
    }

    func viewport() {
        guard let pin else { return }
        let visible = pin.picture.visibleRect
        frame = visible
        bounds = visible
        needsDisplay = true
        strip.targetRect = selection.flatMap { table?.rect($0) } ?? visible
        strip.show(on: pin)
        pin.invalidateCursorRects(for: self)
    }

    @objc func refresh() {
        strip.rebuildControls()
        viewport()
    }

    func detach() {
        strip.detach()
        removeFromSuperview()
        if let pin { pin.makeFirstResponder(pin.picture) }
    }

    func finish() { pin?.endReview(); pin?.makeKey() }

    func select(_ range: CellRange, reveal: Bool = false) {
        guard let table else { return }
        selection = table.expanded(range)
        if reveal { pin?.picture.scrollToVisible(table.rect(range)) }
        refresh()
    }

    func record(_ next: TextTable) {
        guard let index, let table, let pin else { return }
        previous.append(table)
        if previous.count > 32 { previous.removeFirst() }
        future.removeAll()
        pin.tables[index] = next
        if next.rows != table.rows || next.columns != table.columns { selection = next.all }
        refresh()
    }

    func history(redo: Bool) {
        guard let table, let index, let pin else { return }
        if redo {
            guard let next = future.popLast() else { return }
            previous.append(table)
            pin.tables[index] = next
        } else {
            guard let last = previous.popLast() else { return }
            future.append(table)
            pin.tables[index] = last
        }
        selection = pin.tables[index].all
        refresh()
    }

    func copyCells(_ format: TableOutput = .tsv) {
        guard let selection, let table, let pin else { return }
        let values = table.values(selection)
        pin.copyGrid(values, format: format)
        pin.showHUD(L10n.gridCopied(String(selection.rows.count),String(selection.columns.count)), symbol: "checkmark")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: table == nil || adjusting ? .crosshair : .arrow)
        guard adjusting, let table else { return }
        for x in table.x.dropFirst().dropLast() {
            addCursorRect(CGRect(x:x-3*unit,y:table.bounds.minY,width:6*unit,height:table.bounds.height),cursor:.resizeLeftRight)
        }
        for y in table.y.dropFirst().dropLast() {
            addCursorRect(CGRect(x:table.bounds.minX,y:y-3*unit,width:table.bounds.width,height:6*unit),cursor:.resizeUpDown)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = AppColor.accent.color
        if let marquee {
            color.withAlphaComponent(DesignTokens.Color.linkPreview).setFill()
            marquee.fill()
            color.setStroke()
            marquee.frame(withWidth: 2*unit)
            return
        }
        guard let table, let selection else { return }
        let box = table.bounds, rect = table.rect(selection)
        color.withAlphaComponent(DesignTokens.Color.linkPreview).setFill()
        rect.fill()
        let grid = NSBezierPath()
        for (i,x) in table.x.enumerated() {
            let edge = dragging?.0 == .column && dragging?.1 == i ? dragging!.2 : x
            grid.move(to: CGPoint(x:edge,y:box.minY))
            grid.line(to: CGPoint(x:edge,y:box.maxY))
        }
        for (i,y) in table.y.enumerated() {
            let edge = dragging?.0 == .row && dragging?.1 == i ? dragging!.2 : y
            grid.move(to: CGPoint(x:box.minX,y:edge))
            grid.line(to: CGPoint(x:box.maxX,y:edge))
        }
        NSGraphicsContext.saveGraphicsState()
        if !table.merged.isEmpty {
            let mask = NSBezierPath(rect:bounds)
            mask.windingRule = .evenOdd
            for span in table.merged { mask.append(NSBezierPath(rect:table.rect(span).insetBy(dx:unit,dy:unit))) }
            mask.addClip()
        }
        NSColor.white.withAlphaComponent(0.65).setStroke()
        grid.lineWidth = unit * 2.5
        grid.stroke()
        color.withAlphaComponent(adjusting ? 1 : 0.7).setStroke()
        grid.lineWidth = unit
        grid.stroke()
        NSGraphicsContext.restoreGraphicsState()
        color.setStroke()
        rect.frame(withWidth: 2*unit)
        drawHeaders(table)
    }

    private func drawHeaders(_ table: TextTable) {
        let box = table.bounds, size = 16*unit
        func header(_ text: String, _ band: CGRect) {
            guard band.intersects(bounds) else { return }
            NSColor.controlBackgroundColor.withAlphaComponent(0.94).setFill()
            band.fill()
            let attributes: [NSAttributedString.Key:Any] = [.font: DesignTokens.Font.digits.withSize(11*unit),
                                                            .foregroundColor: NSColor.labelColor]
            let s = (text as NSString).size(withAttributes: attributes)
            guard s.width <= band.width, s.height <= band.height else { return }
            (text as NSString).draw(at: CGPoint(x:band.midX-s.width/2,y:band.midY-s.height/2),withAttributes:attributes)
        }
        if box.maxY+size <= bounds.maxY {
            for j in 0..<table.columns {
                let title = String(TableCell(row:0,column:j).address.dropLast())
                header(title, CGRect(x:table.x[j],y:box.maxY,width:table.x[j+1]-table.x[j],height:size))
            }
        }
        if box.minX-size >= bounds.minX {
            for i in 0..<table.rows {
                header(String(i+1),CGRect(x:box.minX-size,y:table.y[i+1],width:size,height:table.y[i]-table.y[i+1]))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        strip.commit()
        pin?.makeKey()
        pin?.makeFirstResponder(self)
        let point = convert(event.locationInWindow,from:nil)
        origin = point
        guard let table else { return }
        let cell = table.cell(at:point)
        let box = table.bounds
        if !box.contains(point) {
            origin = nil
            if point.y >= box.maxY, point.y <= box.maxY+16*unit, point.x >= box.minX, point.x <= box.maxX,
               box.maxY+16*unit <= bounds.maxY {
                select(CellRange(.init(row:0,column:cell.column), .init(row:table.rows-1,column:cell.column)))
            } else if point.x <= box.minX, point.x >= box.minX-16*unit, point.y >= box.minY, point.y <= box.maxY,
                      box.minX-16*unit >= bounds.minX {
                select(CellRange(.init(row:cell.row,column:0), .init(row:cell.row,column:table.columns-1)))
            }
            return
        }
        if adjusting && table.merged.isEmpty {
            if let j = table.x.indices.dropFirst().dropLast().first(where: { abs(table.x[$0]-point.x) < 4*unit }) {
                dragging = (.column,j,table.x[j])
                return
            }
            if let i = table.y.indices.dropFirst().dropLast().first(where: { abs(table.y[$0]-point.y) < 4*unit }) {
                dragging = (.row,i,table.y[i])
                return
            }
        }
        anchor = event.modifierFlags.contains(.shift) ? selection?.first ?? cell : cell
        select(CellRange(anchor!,cell))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        _ = pin?.picture.autoscroll(with:event)
        let p = convert(event.locationInWindow,from:nil)
        guard let table else {
            marquee = CGRect(x:min(origin.x,p.x),y:min(origin.y,p.y),width:abs(origin.x-p.x),height:abs(origin.y-p.y))
                .intersection(pin?.picture.bounds ?? bounds)
            needsDisplay = true
            return
        }
        if let (axis,i,_) = dragging {
            let edges = axis == .column ? table.x : table.y
            let value = axis == .column ? p.x : p.y
            dragging = (axis,i,min(max(edges[i-1],edges[i+1])-0.51,max(min(edges[i-1],edges[i+1])+0.51,value)))
            needsDisplay = true
        } else if let anchor {
            let range = CellRange(anchor,table.cell(at:p))
            if range != selection { select(range) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard origin != nil else { return }
        defer { resetDrag() }
        if let area = marquee, let pin, let layout = pin.picture.layoutText {
            guard let extracted = TextTable(layout:layout,area:area) else {
                PinFeedback.notify(L10n.gridEmpty,kind:.info,near:pin)
                return
            }
            pin.tables.insert(extracted,at:0)
            activate(0)
        } else if let (axis,i,p) = dragging, var next = table {
            if p != (axis == .column ? next.x[i] : next.y[i]), next.divide(axis,at:i,position:p) { record(next) }
        } else if let selection, let table, !adjusting, selection.count == 1 || table.merged.contains(selection) {
            strip.editCell()
        }
    }

    private func resetDrag() {
        dragging = nil
        origin = nil
        anchor = nil
        marquee = nil
        needsDisplay = true
    }

    func move(row: Int, column: Int, wrap: Bool = false, edit: Bool = false) {
        guard let table, let start = selection?.first else { return }
        let span = table.expanded(CellRange(start,start))
        var i = (row > 0 ? span.last.row : start.row) + row
        var j = (column > 0 ? span.last.column : start.column) + column
        if wrap {
            if j >= table.columns { i += 1; j = 0 }
            if j < 0 { i -= 1; j = table.columns-1 }
        }
        guard (0..<table.rows).contains(i), (0..<table.columns).contains(j) else { return }
        let cell = TableCell(row:i,column:j)
        select(CellRange(cell,cell),reveal:true)
        if edit { strip.editCell() }
    }

    func handle(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            if origin != nil { resetDrag() }
            else if strip.editing { strip.cancelOperation(nil) }
            else if adjusting { adjusting = false; refresh() }
            else { finish() }
            return true
        }
        guard let table else { return false }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": select(table.all)
            case "c": copy()
            case "z": history(redo:event.modifierFlags.contains(.shift))
            default: return false
            }
        } else {
            switch event.keyCode {
            case 123: move(row:0,column:-1)
            case 124: move(row:0,column:1)
            case 125: move(row:1,column:0)
            case 126: move(row:-1,column:0)
            case 48: move(row:0,column:event.modifierFlags.contains(.shift) ? -1 : 1,wrap:true)
            case 36,76: strip.editCell()
            default: return false
            }
        }
        return true
    }
}
