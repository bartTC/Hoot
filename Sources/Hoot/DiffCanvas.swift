import AppKit
import SwiftUI

struct CanvasLine {
    let text: CanvasText
    let kind: RowKind
    let target: LineTarget?
    let old: Int?
    let new: Int?
    let top: CGFloat
    let indent: CGFloat
    let height: CGFloat
    var header = false
    var markdown: MarkdownRow?
}

struct CanvasRow {
    enum Kind {
        case header
        case hunk(HunkInfo)
        case line(CanvasLine)
        indirect case split(CanvasLine?, CanvasLine?)
        case fold(MarkdownFold)
        case hosted
    }
    let path: String
    let id: PageRowID?
    let kind: Kind

    var isCode: Bool {
        switch kind {
        case .line(let line): line.markdown == nil
        case .split(let left, let right): (left ?? right)?.markdown == nil
        default: false
        }
    }
}

/// A flipped, viewport-sized surface. All input and painting use the same
/// document coordinates, including when long source lines scroll sideways.
final class DiffCanvas: NSView {
    override var isFlipped: Bool { true }
    var reduceMotion = false
    private weak var model: RepoModel?
    private var commit: String?
    private var style: CanvasStyle?
    private var theme: SyntaxTheme?
    private var measure: CGFloat = 0
    private var readingWidth: CGFloat = 0
    private var column: CGFloat = 0
    private var index = CanvasPageIndex()
    private var hover: Hit?
    private var tracking: NSTrackingArea?
    private var origin: LineTarget?
    private var visibleSlots = Set<LineSlot>()
    private(set) var lastDrawCount = 0

    func configure(model: RepoModel, commit: String?, style: CanvasStyle, theme: SyntaxTheme,
                   measure: CGFloat, readingWidth: CGFloat, column: CGFloat, index: CanvasPageIndex) {
        self.model = model
        self.commit = commit
        self.style = style
        self.theme = theme
        self.measure = measure
        self.readingWidth = readingWidth
        self.column = column
        self.index = index
        updateLineFrames()
        if let window { updateHover(window.mouseLocationOutsideOfEventStream) }
    }

    // SwiftUI blocks use these document coordinates when a drag crosses into
    // a drawn row. Only the rows currently on screen participate.
    private func updateLineFrames() {
        guard commit == nil, let model else { return }
        var current = Set<LineSlot>()
        func record(_ cell: CanvasLine?, _ rect: CGRect) {
            guard let target = cell?.target else { return }
            let slot = LineSlot(path: target.path, rowID: target.rowID, column: target.column)
            let value = LineFrame(frame: rect.offsetBy(dx: frame.minX, dy: frame.minY), target: target)
            if model.lineFrames[slot] != value { model.lineFrames[slot] = value }
            current.insert(slot)
        }
        for i in index.rows(in: frame) {
            let rect = rowRect(i)
            switch index[i].kind {
            case .line(let cell): record(cell, rect)
            case .split(let left, let right):
                record(left, cellRect(rect, side: 1))
                record(right, cellRect(rect, side: 2))
            default: break
            }
        }
        for slot in visibleSlots.subtracting(current) { model.lineFrames[slot] = nil }
        visibleSlots = current
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            for slot in visibleSlots { model?.lineFrames[slot] = nil }
            visibleSlots.removeAll()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let style, let theme, let model, let context = NSGraphicsContext.current?.cgContext else { return }
        (theme.background ?? NSColor.textBackgroundColor).setFill()
        dirtyRect.fill()
        let visible = index.rows(in: dirtyRect.offsetBy(dx: frame.minX, dy: frame.minY))
        lastDrawCount = visible.count
        let marked = commit == nil ? model.markedTarget : nil
        for i in visible {
            let item = index[i]
            let rect = rowRect(i)
            switch item.kind {
            case .hosted, .header: break
            case .hunk(let hunk):
                var band = rect
                if !hunk.isFirst {
                    band.origin.y += 14
                    band.size.height -= 14
                }
                NSColor(DiffStyle.hunkBG).setFill()
                band.fill()
                NSColor(DiffStyle.hunkEdge).setFill()
                CGRect(x: 0, y: band.minY, width: band.width, height: 1).fill()
                CGRect(x: 0, y: band.maxY - 1, width: band.width, height: 1).fill()
                let x = style.blameInset + style.numberWidth
                drawLabel("⋯", in: CGRect(x: max(0, x - 18), y: band.minY, width: 18, height: band.height),
                          font: style.font)
                let start = x + style.markerWidth + column
                drawLabel(hunk.context, in: CGRect(x: start, y: band.minY, width: max(1, band.width - start - 10),
                                                   height: band.height), font: style.font)
            case .fold(let fold):
                let label = "↕   \(fold.lines.count) unchanged lines" + (fold.heading.map { "  ·  \($0)" } ?? "")
                let x = rect.minX + style.markdownGutter + 30
                drawLabel(label, in: CGRect(x: x, y: rect.minY, width: max(1, rect.maxX - x), height: rect.height),
                          font: .systemFont(ofSize: style.markdown.textSize * 0.9))
            case .line(let line):
                paint(line, side: 0, index: i, rect: rect, style: style, theme: theme, context: context,
                      model: model, marked: marked)
            case .split(let left, let right):
                let a = cellRect(rect, side: 1)
                let b = cellRect(rect, side: 2)
                paint(left, side: 1, index: i, rect: a, style: style, theme: theme, context: context,
                      model: model, marked: marked)
                paint(right, side: 2, index: i, rect: b, style: style, theme: theme, context: context,
                      model: model, marked: marked)
                NSColor.separatorColor.setFill()
                CGRect(x: a.maxX, y: rect.minY, width: 1, height: rect.height).fill()
            }
            if let width = style.blameWidth, item.isCode {
                let area = CGRect(x: rect.minX - width, y: rect.minY, width: width, height: rect.height)
                drawBlame(blameCell(i), in: area, style: style)
            }
        }
    }

    private func paint(_ line: CanvasLine?, side: Int, index i: Int, rect: CGRect, style: CanvasStyle,
                       theme: SyntaxTheme, context: CGContext, model: RepoModel, marked: LineTarget?) {
        guard rect.width > 0, let id = index[i].id else { return }
        guard let line else {
            NSColor(DiffStyle.fillerBG).setFill()
            rect.fill()
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        if line.header {
            NSColor(DiffStyle.fillerBG).setFill()
            rect.fill()
        }
        drawLine(line, id: id, side: side, rect: rect, style: style, theme: theme, context: context, model: model)
        if let target = line.target, commit == nil {
            if let marked, marked.column == side, marked.path == target.path, marked.anchor.covers(target.key) {
                NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
                rect.fill()
                NSColor.controlAccentColor.setFill()
                CGRect(x: rect.minX, y: rect.minY, width: 5, height: rect.height).fill()
            }
            let inRange = line.markdown.map {
                model.isInRange(path: id.path, lines: $0.lines, oldSide: $0.isOld)
            } ?? model.isInRange(path: id.path, key: target.key)
            if inRange {
                NSColor.systemOrange.setFill()
                CGRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height).fill()
            }
            if hover == Hit(row: i, side: side) {
                NSColor.labelColor.withAlphaComponent(0.06).setFill()
                rect.fill()
            }
        }
    }

    private func rowRect(_ i: Int) -> CGRect {
        let y = index.edge(i) - frame.minY
        let height = index.edge(i + 1) - index.edge(i)
        let inset = style?.blameInset ?? 0
        if index[i].isCode {
            let width = superview?.frame.width ?? bounds.width
            return CGRect(x: inset - frame.minX, y: y, width: max(0, width - inset), height: height)
        }
        switch index[i].kind {
        case .line, .split, .fold:
            let side = measure + (style?.markdownGutter ?? 0) + 46
            let available = max(0, readingWidth - inset)
            let width = min(available, style?.layout == .split ? 2 * side + 1 : side)
            return CGRect(x: inset + (available - width) / 2, y: y, width: width, height: height)
        default:
            return CGRect(x: 0, y: y, width: bounds.width, height: height)
        }
    }

    /// The same divider and half-open bounds are used for drawing and hit testing.
    private func cellRect(_ rect: CGRect, side: Int) -> CGRect {
        let width = max(0, (rect.width - 1) / 2)
        return CGRect(x: side == 1 ? rect.minX : rect.maxX - width, y: rect.minY, width: width, height: rect.height)
    }

    // Blame arrives asynchronously. Changing it only repaints the visible rows.
    private var blame: [String: BlameRows] = [:]
    private var opensCommit = true
    private var hoveredRun: BlameRun?

    func setBlame(_ blame: [String: BlameRows], opensCommit: Bool) {
        self.blame = blame
        self.opensCommit = opensCommit
    }

    private func blameCell(_ i: Int) -> BlameCell? {
        guard index.indices.contains(i), let id = index[i].id, let file = blame[id.path] else { return nil }
        return style?.layout == .split ? file.split[id.row] : file.unified[id.row]
    }

    private func drawBlame(_ cell: BlameCell?, in rect: CGRect, style: CanvasStyle) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.05).setFill()
        rect.fill()
        NSColor.separatorColor.setFill()
        CGRect(x: rect.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()
        guard let cell else { return }
        if cell.run == hoveredRun {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            CGRect(x: rect.minX, y: rect.minY, width: bounds.width - rect.minX, height: rect.height).fill()
        }
        if cell.followsRun {
            NSColor.separatorColor.setFill()
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1).fill()
        }
        guard cell.startsRun else { return }
        let font = NSFont.systemFont(ofSize: style.font.pointSize * 0.9)
        let age = cell.line.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        let ageWidth = min(rect.width / 2, ceil((age as NSString).size(withAttributes: [.font: font]).width) + 2)
        let height = ceil(style.font.ascender - style.font.descender + style.spacing)
        let x = rect.maxX - 8 - ageWidth
        drawLabel(age, in: CGRect(x: x, y: rect.minY, width: ageWidth, height: height), font: font)
        drawLabel(cell.line.author, in: CGRect(x: rect.minX + 8, y: rect.minY,
                                              width: max(1, x - rect.minX - 14), height: height), font: font)
    }

    private func drawLine(_ line: CanvasLine, id: PageRowID, side: Int, rect: CGRect, style: CanvasStyle,
                          theme: SyntaxTheme, context: CGContext, model: RepoModel) {
        let gutter = line.markdown == nil ? style.gutter : style.markdownGutter
        let margin = line.markdown == nil ? style.numberWidth : gutter
        let tint = DiffStyle.tint(line.kind, dark: style.dark)
        if let tint {
            tint.row.setFill()
            rect.fill()
            tint.gutter.setFill()
            CGRect(x: rect.minX, y: rect.minY, width: margin + (line.markdown == nil ? style.markerWidth : 16), height: rect.height).fill()
        }
        let ink = tint?.gutterText ?? theme.lineNumber ?? .tertiaryLabelColor
        let pos = CGPoint(x: rect.minX + line.indent, y: rect.minY + line.top)
        let baseline = pos.y + (line.text.lines.first?.baseline ?? ceil(style.font.ascender))
        func number(_ number: Int?, at x: CGFloat) {
            guard gutter > 0, let number else { return }
            let str = "\(number)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: style.font, .foregroundColor: ink]
            str.draw(at: CGPoint(x: x + gutter - 4 - str.size(withAttributes: attrs).width,
                                 y: baseline - ceil(style.font.ascender)), withAttributes: attrs)
        }
        number(line.old, at: rect.minX)
        number(line.new, at: rect.minX + margin - gutter)
        if tint != nil {
            (DiffStyle.marker(line.kind) as NSString).draw(
                at: CGPoint(x: rect.minX + margin + 4, y: baseline - ceil(style.font.ascender)),
                withAttributes: [.font: style.font, .foregroundColor: ink])
        }
        if let row = line.markdown {
            let start = rect.minX + gutter + 30
            for level in 0..<row.quoteDepth {
                NSColor.secondaryLabelColor.withAlphaComponent(0.4).setFill()
                CGRect(x: start + CGFloat(level * 16), y: rect.minY, width: 3, height: rect.height).fill()
            }
            if let marker = row.marker {
                let str: String = switch marker {
                case .bullet: "•"
                case .number(let n): "\(n)."
                case .task(let done): done ? "☑" : "☐"
                case .definition: ""
                }
                (str as NSString).draw(at: CGPoint(x: pos.x - 21, y: baseline - ceil(line.text.font.ascender)),
                                       withAttributes: [.font: line.text.font, .foregroundColor: theme.text ?? .labelColor])
            }
            switch row.content {
            case .code(_, let edge):
                let x = pos.x - 10
                NSColor.labelColor.withAlphaComponent(0.06).setFill()
                CGRect(x: x, y: rect.minY + (edge.first ? 5 : 0), width: max(1, rect.maxX - x - 16),
                       height: rect.height - (edge.first ? 5 : 0) - (edge.last ? 5 : 0)).fill()
            case .rule:
                NSColor.separatorColor.setFill()
                CGRect(x: pos.x, y: rect.midY, width: max(1, rect.maxX - pos.x - 16), height: 1).fill()
            default: break
            }
        } else if style.guide > 0 {
            NSColor.quaternaryLabelColor.setFill()
            CGRect(x: pos.x + column * CGFloat(style.guide), y: rect.minY, width: 0.5, height: rect.height).fill()
        }
        let slot = FindSlot.side(side, of: id.row, in: id.path, unchanged: line.kind == .context)
        let match = model.find.currentMatch
        line.text.draw(at: pos, in: context, matches: model.find.highlights(in: slot),
                       current: match?.slot == slot ? match?.range : nil,
                       truncate: side != 0 && !style.wrap && line.markdown == nil ? max(1, rect.maxX - pos.x) : nil)
    }

    private func drawLabel(_ text: String, in rect: CGRect, font: NSFont) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let height = ceil(font.ascender - font.descender + font.leading)
        (text as NSString).draw(in: CGRect(x: rect.minX, y: rect.midY - height / 2,
                                           width: rect.width, height: height + 1),
                                withAttributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor,
                                                 .paragraphStyle: paragraph])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited,
                                                         .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private struct Hit: Equatable {
        let row: Int
        let side: Int  // -1 for blame, 0 for unified, 1 and 2 for split
    }

    private func hit(_ location: CGPoint) -> Hit? {
        let point = convert(location, from: nil)
        guard bounds.contains(point) else { return nil }
        let i = index.first(at: point.y + frame.minY)
        guard index.indices.contains(i) else { return nil }
        let rect = rowRect(i)
        if index[i].isCode, point.x < rect.minX, style?.blameWidth != nil {
            return Hit(row: i, side: -1)
        }
        guard rect.contains(point) else { return nil }
        if case .split = index[i].kind {
            if cellRect(rect, side: 1).contains(point) { return Hit(row: i, side: 1) }
            if cellRect(rect, side: 2).contains(point) { return Hit(row: i, side: 2) }
            return nil
        }
        return Hit(row: i, side: 0)
    }

    private func line(at hit: Hit) -> CanvasLine? {
        guard hit.side >= 0 else { return nil }
        switch index[hit.row].kind {
        case .line(let cell): return cell
        case .split(let left, let right): return hit.side == 1 ? left : right
        default: return nil
        }
    }

    private func updateHover(_ location: CGPoint?) {
        let next = location.flatMap(hit)
        let cell = next.flatMap { $0.side == -1 ? blameCell($0.row) : nil }
        guard next != hover || cell?.run != hoveredRun else { return }
        if cell?.run != hoveredRun {
            needsDisplay = true
            hoveredRun = cell?.run
            toolTip = cell.map {
                "\($0.line.summary)\n\($0.line.author), \($0.line.date.formatted(date: .long, time: .shortened))"
                    + " · \($0.line.commit.prefix(10))" + (opensCommit ? "\nClick to show the commit" : "")
            }
        }
        if let hover, index.indices.contains(hover.row) { setNeedsDisplay(rowRect(hover.row)) }
        hover = next
        if let next { setNeedsDisplay(rowRect(next.row)) }
    }

    override func mouseMoved(with event: NSEvent) { updateHover(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { updateHover(nil) }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard commit == nil, let model, let point = hit(event.locationInWindow),
              let line = line(at: point), let target = line.target else { return nil }
        let marked = model.isMarked(target) ? model.markedTarget : nil
        let editing = model.annotation(at: (marked ?? target).anchor) != nil
        let menu = NSMenu()
        let annotate = menu.addItem(withTitle: editing ? "Edit Annotation…" : "Add Annotation…",
                                    action: #selector(annotateLine), keyEquivalent: "")
        annotate.target = self
        annotate.representedObject = target
        let copy = menu.addItem(withTitle: marked?.endLine == nil ? "Copy Line" : "Copy Lines",
                                action: #selector(copyLine), keyEquivalent: "")
        copy.target = self
        if marked?.endLine == nil { copy.representedObject = String(line.text.source.characters) }
        return menu
    }

    @objc private func annotateLine(_ item: NSMenuItem) {
        if let target = item.representedObject as? LineTarget { model?.annotate(at: target) }
    }

    @objc private func copyLine(_ item: NSMenuItem) {
        if let text = item.representedObject as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } else {
            model?.copyMarkedCode()
        }
    }

    override func mouseDown(with event: NSEvent) {
        origin = nil
        guard let point = hit(event.locationInWindow), let model else { return }
        let i = point.row
        if point.side == -1 {
            if opensCommit, let cell = blameCell(i) { model.showCommit(cell.line.commit) }
            return
        }
        let row = index[i]
        switch row.kind {
        case .fold(let fold):
            if event.modifierFlags.contains(.shift) {
                model.unfoldAll(from: fold, at: rowRect(i).midY / max(1, bounds.height), path: row.path, commit: commit)
            } else if !reduceMotion, let scroll = enclosingScrollView as? CanvasScrollView {
                scroll.openFold(at: i)
            } else {
                model.unfold(fold, path: row.path, commit: commit)
            }
        case .line, .split:
            guard commit == nil, let target = line(at: point)?.target else { return }
            model.lineMouseDown(target)
            origin = target
        default: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin, let model else { return }
        model.lineDown?.time = .distantPast
        guard let point = hit(event.locationInWindow), let target = line(at: point)?.target,
              target.path == origin.path, target.column == origin.column else { return }
        model.extendMark(from: origin, to: target)
    }

    override func mouseUp(with event: NSEvent) { origin = nil }
}
