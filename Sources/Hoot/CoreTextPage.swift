import AppKit
import SwiftUI

/// The two renderers share the file, change, annotation and Find navigation code.
@MainActor
final class CanvasReader: ObservableObject {
    weak var scroll: CanvasScrollView?
}

@MainActor
struct PageReader {
    let swiftUI: ScrollViewProxy
    let canvas: CanvasReader?

    func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint) {
        if let canvas {
            canvas.scroll?.reveal(id, anchor: anchor)
        } else {
            swiftUI.scrollTo(id, anchor: anchor)
        }
    }
}

struct CoreTextPage: NSViewRepresentable {
    static let key = "experimentalCoreTextPages"
    @ObservedObject var model: RepoModel
    @ObservedObject var find: FindState
    let files: [CommitFile]
    let commit: RenderedCommit?
    let collapsed: Set<String>
    let contextLines: Int
    let reader: CanvasReader
    let font: NSFont
    let lineHeight: CGFloat
    let gutter: CGFloat
    let markdownGutter: CGFloat
    let theme: SyntaxTheme
    let wrap: Bool
    let limit: CGFloat
    var layout: DiffMode = .unified
    var blameWidth: CGFloat?
    var blame: [String: BlameRows] = [:]
    var opensCommit = true
    // Single-file windows supply a fixed header and file note outside the scroll view.
    var header: ((CommitFile) -> AnyView)?
    @Environment(\.markdownFonts) private var fonts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @AppStorage(FontPrefs.columnGuide) private var guide = FontPrefs.defaultColumnGuide

    func makeNSView(context: Context) -> CanvasScrollView { CanvasScrollView() }

    func updateNSView(_ scroll: CanvasScrollView, context: Context) {
        reader.scroll = scroll
        scroll.surface.reduceMotion = reduceMotion
        let style = CanvasStyle(font: font, lineHeight: lineHeight, gutter: gutter,
                                markdownGutter: markdownGutter, theme: theme.name,
                                dark: scheme == .dark, markdown: fonts, wrap: wrap, limit: limit, guide: guide,
                                layout: layout, singleNumber: header == nil && files.first?.change.isUnchanged == true,
                                blameWidth: blameWidth)
        scroll.update(page: self, style: style)
    }
}

struct CanvasStyle: Equatable {
    let font: NSFont
    let lineHeight: CGFloat
    var gutter: CGFloat
    var markdownGutter: CGFloat
    let theme: String
    let dark: Bool
    let markdown: MarkdownFonts
    let wrap: Bool
    let limit: CGFloat
    let guide: Int
    let layout: DiffMode
    let singleNumber: Bool
    let blameWidth: CGFloat?
    var blameInset: CGFloat { blameWidth ?? 0 }
    var numberWidth: CGFloat { gutter * (layout == .split || singleNumber ? 1 : 2) }
    var markerWidth: CGFloat { layout == .split ? 14 : 16 }
    func cellWidth(in width: CGFloat) -> CGFloat {
        let area = width - blameInset
        return layout == .split ? max(0, (area - 1) / 2) : max(0, area)
    }
    var spacing: CGFloat { (lineHeight - 1) * font.pointSize }
}

/// Changing a selection, hover or Find result only affects painting.
private struct CanvasSnapshot: Equatable {
    let files: [CanvasFileState]
    let style: CanvasStyle
    let context: Int
    let commit: String?
    let hasHeader: Bool
    let model: ObjectIdentifier
}

private final class CanvasDocument: NSView {
    override var isFlipped: Bool { true }
}

/// The document supplies scroll geometry. Only a viewport-sized child needs
/// backing pixels, even if the document is hundreds of thousands of points tall.
final class CanvasScrollView: NSScrollView {
    private let document = CanvasDocument()
    let surface = DiffCanvas()
    private var snapshot: CanvasSnapshot?
    private var page: CoreTextPage?
    private var measuredWidth: CGFloat = 0
    private var building = false
    private var headers: [Int: NSHostingView<AnyView>] = [:]
    private weak var openingPreview: NSView?
    private var overlayX: CGFloat?
    private var reusable: [Int: NSHostingView<AnyView>] = [:]
    private var pending: (AnyHashable, UnitPoint)?
    private var current = CanvasFileLayout()
    private var built: CanvasSnapshot?
    private var dirty = true
    private var column: CGFloat = 0
    private var measure: CGFloat = 0
    private var readingWidth: CGFloat = 0
    private var documentWidth: CGFloat = 0
    private var headerHeight: CGFloat { page?.header == nil ? 0 : 34 }
    private(set) var index = CanvasPageIndex()

    init() {
        super.init(frame: .zero)
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        documentView = document
        document.addSubview(surface)
        contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized),
            name: NSView.frameDidChangeNotification, object: contentView)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(page: CoreTextPage, style: CanvasStyle) {
        self.page = page
        surface.setBlame(page.blame, opensCommit: page.opensCommit)
        let model = page.model
        let notes = Dictionary(grouping: page.commit == nil ? model.annotations : [], by: \.path)
        let editing = page.commit == nil ? model.editing : nil
        let files = page.files.map { file in
            CanvasFileState(path: file.id, render: file.diff.renderID, collapsed: page.collapsed.contains(file.id),
                            unfolded: model.unfoldedMarkdown[RepoModel.foldsKey(file.id, page.commit?.hash)] ?? [],
                            notes: notes[file.id] ?? [], editing: editing?.note.path == file.id ? editing : nil)
        }
        let next = CanvasSnapshot(files: files, style: style, context: page.contextLines,
                                  commit: page.commit?.hash, hasHeader: page.header != nil, model: ObjectIdentifier(model))
        if next != snapshot {
            snapshot = next
            dirty = true
            column = FontPrefs.digitWidth(style.font)
            backgroundColor = page.theme.background ?? .textBackgroundColor
            hasHorizontalScroller = !style.wrap && style.layout == .unified
            needsLayout = true
        }
        surface.needsDisplay = true
    }

    // Legacy scrollbars can claim space after the document is first sized.
    @objc private func clipResized() {
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let page, let style = snapshot?.style, !building else { return }
        let width = floor(contentView.bounds.width)
        guard width > 0 else { return }
        // The growing preview can bring up a legacy scrollbar. Rewrap at the new
        // width when the fold opens so a width change can't discard its animation.
        if dirty || (width != measuredWidth && openingPreview?.superview == nil) {
            rebuild(page, width: width, style: style)
        }
        viewportChanged()
    }

    /// Keep a source row at the same distance from the pinned header on resize.
    private func anchored(_ change: () -> Void) {
        let origin = contentView.bounds.origin
        let top = index.first(at: origin.y + headerHeight)
        let section = top < index.count ? index.section(containing: top) : nil
        let id = top < index.count ? index[top].id : nil
        let inset = origin.y - index.edge(top)
        building = true
        change()
        let clearance = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        document.setFrameSize(CGSize(width: documentWidth, height: index.height + clearance))
        overlayX = nil
        building = false
        if let (id, anchor) = pending {
            pending = nil
            reveal(id, anchor: anchor)
        } else if origin.y > 0, let section, let path = section.file.state?.path,
                  let updated = index.section(for: path) {
            if let id, let row = index.position(of: id) {
                move(to: CGPoint(x: origin.x, y: index.edge(row) + inset))
            } else if updated.file === section.file {
                move(to: CGPoint(x: origin.x, y: origin.y + updated.top - section.top))
            }
        }
        viewportChanged()
    }

    private func rebuild(_ page: CoreTextPage, width: CGFloat, style: CanvasStyle) {
        anchored {
            // Center the Markdown column and its editors between the left edge
            // and the scrollbar, whether the scrollbar overlays the clip or not.
            let overlay = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
            let usableWidth = max(0, width - (scrollerStyle == .overlay ? overlay : 0))
            guard let next = snapshot else { return }
            let previous = index
            // A new longest line number may widen every gutter. Recheck the
            // available space but retain text whose wrap width still fits.
            var previousStyle = built?.style
            previousStyle?.gutter = style.gutter
            previousStyle?.markdownGutter = style.markdownGutter
            let samePage = previousStyle == style && built?.model == next.model &&
                built?.commit == next.commit && built?.hasHeader == next.hasHeader
            let sameWidth = measuredWidth == width && readingWidth == usableWidth
            measuredWidth = width
            readingWidth = usableWidth
            measure = MarkdownRenderer.contentWidth(in: readingWidth, gutter: style.markdownGutter, layout: style.layout,
                                                     blame: style.blameWidth, limit: style.limit)
            documentWidth = width
            for host in headers.values { host.removeFromSuperview() }
            headers.removeAll()
            index = CanvasPageIndex()
            current = CanvasFileLayout()
            if let commit = page.commit {
                host(CommitMessageView(commit: commit))
                index.append(current)
            }
            for (position, file) in page.files.enumerated() {
                let state = next.files[position]
                let old = samePage ? previous.section(for: file.id)?.file : nil
                let sameGutter = file.diff.markdown == nil
                    ? built?.style.gutter == style.gutter
                    : built?.style.markdownGutter == style.markdownGutter
                if let old, state == old.state, sameWidth, sameGutter, built?.context == next.context {
                    current = old
                } else {
                    // Keep the text when only notes or folds changed. Reuse an editor
                    // across a resize only if the local row order is unchanged.
                    current = CanvasFileLayout(state: state, measure: file.diff.markdown == nil ? nil : measure,
                                               previous: old)
                    if let old, state == old.state, built?.context == next.context {
                        reusable = old.overlays
                    }
                    layoutFile(file, page: page, style: style)
                    reusable.removeAll()
                }
                index.append(current, position: position)
                documentWidth = max(documentWidth, current.minimumWidth)
            }
            for section in previous.sections {
                let old = section.file
                let replacement = old.state.flatMap { index.section(for: $0.path)?.file }
                if replacement === old { continue }
                for (row, host) in old.overlays where replacement?.overlays[row] !== host {
                    host.removeFromSuperview()
                }
            }
            built = next
            dirty = false
        }
    }

    private func layoutFile(_ file: CommitFile, page: CoreTextPage, style: CanvasStyle) {
        if page.header != nil {
            append(.header, path: file.id, height: headerHeight)
        }
        if page.header != nil, page.commit == nil {
            let anchor = NoteAnchor(path: file.id)
            if page.model.editing?.note.anchor == anchor {
                note(.editor, model: page.model)
            } else if let annotation = page.model.annotation(at: anchor) {
                note(.note(annotation), model: page.model)
            }
        }
        guard !page.collapsed.contains(file.id) else { return }
        if file.diff.isBinary {
            host(BinaryPreview(root: page.model.root, change: file.change,
                               commit: page.commit.map { ($0.hash, $0.parents.first) }, inline: true))
        } else if file.diff.unified.isEmpty {
            host(Text(DiffDetailView.summary(file.diff.notes, change: file.change))
                .foregroundStyle(.secondary).padding(10).frame(maxWidth: .infinity, alignment: .leading))
        } else if let markdown = file.diff.markdown {
            addMarkdown(markdown, path: file.id, page: page, style: style)
        } else {
            if page.header == nil, !file.diff.notes.isEmpty {
                host(Text(file.diff.notes.joined(separator: "\n")).foregroundStyle(.secondary)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading))
            }
            addCode(file, page: page, style: style)
        }
    }

    private func append(_ kind: CanvasRow.Kind, path: String, id: PageRowID? = nil, height: CGFloat) {
        current.append(kind, path: path, id: id, height: height)
    }

    private func addHunk(_ hunk: HunkInfo, id: PageRowID, style: CanvasStyle) {
        append(.hunk(hunk), path: id.path, id: id,
               height: ceil(style.font.ascender - style.font.descender + style.spacing) + 7 + (hunk.isFirst ? 0 : 14))
    }

    private func addCode(_ file: CommitFile, page: CoreTextPage, style: CanvasStyle) {
        let margin = style.numberWidth + style.markerWidth + column
        let available = max(1, style.cellWidth(in: measuredWidth) - margin)
        let checkNotes = current.state?.hasNotes == true
        let fixed = style.font.isFixedPitch
        if !style.wrap && style.layout == .unified {
            current.minimumWidth = ceil(style.blameInset + margin + column * CGFloat(file.diff.maxColumns) + 16)
        }

        func line(_ value: AttributedString, kind: RowKind, key: LineKey?, id: Int, side: Int,
                  old: Int?, new: Int?, header: Bool = false, fileHeader: Bool = false) -> CanvasLine {
            let slot = FindSlot.side(side, of: id, in: file.id, unchanged: kind == .context)
            let text: CanvasText
            if let cached = current.text[slot], cached.wrap == available || !style.wrap {
                text = cached
            } else {
                // Short, single-width ASCII needs no shaping until the row is visible.
                let bytes = value.utf8
                let fits = fixed && CGFloat(bytes.count) * column <= available && bytes.allSatisfy { $0 < 128 }
                let wrap = style.wrap && !fits ? available : nil
                if let cached = current.text[slot], cached.wrap == wrap {
                    text = cached
                } else {
                    let font = fileHeader ? NSFontManager.shared.convert(style.font, toHaveTrait: .boldFontMask) : style.font
                    text = CanvasText(value, font: font, color: page.theme.text ?? .labelColor,
                                      wrap: wrap, spacing: style.spacing)
                    current.text[slot] = text
                }
            }
            let target = key.map { LineTarget(path: file.id, key: $0, rowID: id, column: side) }
            let top = style.spacing / 2 + (header ? (fileHeader ? 4 : 2) : 0)
            return CanvasLine(text: text, kind: kind, target: target, old: old, new: new, top: top, indent: margin,
                              height: text.height + 2 * top, header: header)
        }

        if style.layout == .split {
            for row in file.diff.split {
                let id = PageRowID(path: file.id, row: row.id)
                if let hunk = row.hunk {
                    addHunk(hunk, id: id, style: style)
                    continue
                }
                guard row.header == nil else { continue }
                func cell(_ value: SideCell, side: Int) -> CanvasLine {
                    line(value.text, kind: value.kind, key: value.key, id: row.id, side: side, old: nil, new: value.number)
                }
                let left = row.left.map { cell($0, side: 1) }
                let right = row.right.map { cell($0, side: 2) }
                appendPair(left, right, id: id)
                if checkNotes {
                    let a = row.left.map { page.model.noteItems(path: file.id, key: $0.key) } ?? []
                    let b = row.right.map { page.model.noteItems(path: file.id, key: $0.key) } ?? []
                    if !a.isEmpty || !b.isEmpty {
                        host(SplitNotes(model: page.model, indent: margin, left: a, right: b)
                            .besideBlameColumn(style.blameWidth))
                    }
                }
            }
            return
        }

        for row in file.diff.unified {
            let id = PageRowID(path: file.id, row: row.id)
            if let hunk = row.hunk {
                addHunk(hunk, id: id, style: style)
                continue
            }
            let cell = line(row.text, kind: row.kind, key: row.key, id: row.id, side: 0,
                            old: style.singleNumber ? nil : row.oldNo, new: style.singleNumber ? row.key?.line : row.newNo,
                            header: row.header != nil, fileHeader: row.isFileHeader)
            append(.line(cell), path: file.id, id: id, height: cell.height)
            if checkNotes, let key = row.key {
                for item in page.model.noteItems(path: file.id, key: key) {
                    note(item, model: page.model, indent: margin, blame: style.blameWidth)
                }
            }
        }
    }

    private func appendPair(_ left: CanvasLine?, _ right: CanvasLine?, id: PageRowID) {
        append(.split(left, right), path: id.path, id: id, height: max(left?.height ?? 0, right?.height ?? 0))
    }

    private func styledMarkdown<V: View>(_ view: V, page: CoreTextPage, style: CanvasStyle) -> some View {
        view.environment(\.diffAnnotatable, page.commit == nil)
            .environment(\.diffBlameWidth, style.blameWidth)
            .diffRowsStyle(font: Font(style.font as CTFont), size: style.font.pointSize, lineHeight: style.lineHeight,
                           column: column, theme: page.theme, lineMode: .wrap)
            .markdownLayout(in: readingWidth, gutter: style.markdownGutter, layout: style.layout,
                            blame: style.blameWidth, limit: style.limit)
    }

    /// Replace just the clicked label with the same temporary paper view as the SwiftUI page.
    /// The normal file layout takes over once the preview has opened.
    func openFold(at row: Int) {
        guard !dirty, let page, let style = built?.style, index.indices.contains(row),
              case .fold(let fold) = index[row].kind else { return }
        let section = index.section(containing: row)
        let file = section.file
        guard let position = section.position, let markdown = page.files[position].diff.markdown else { return }
        let path = index[row].path
        let local = row - section.start
        let model = page.model
        let commit = page.commit?.hash
        let preview = MarkdownFoldPreview(model: model, path: path, fold: fold, gutter: style.markdownGutter,
            document: markdown, layout: style.layout, height: index.edge(row + 1) - index.edge(row),
            viewport: contentView.bounds.size) { [weak self, weak file] in
                guard let self, let file, self.index.section(for: path)?.file === file else { return }
                model.unfold(fold, path: path, commit: commit)
            }
        file.rows[local] = CanvasRow(path: path, id: index[row].id, kind: .hosted)
        let host = installOverlay(styledMarkdown(preview, page: page, style: style), file: file,
                                  row: local, markdown: true)
        openingPreview = host
        host.sizingOptions = []
        overlayX = nil
        viewportChanged()
    }

    private func addMarkdown(_ document: MarkdownDocument, path: String, page: CoreTextPage, style: CanvasStyle) {
        let model = page.model
        let commit = page.commit?.hash
        let checkNotes = current.state?.hasNotes == true
        func fold(_ value: MarkdownFold, id: PageRowID) {
            append(.fold(value), path: path, id: id, height: 52 + style.markdown.textSize * 1.2)
        }
        func rich<V: View>(_ view: V, id: PageRowID) {
            host(styledMarkdown(view, page: page, style: style), id: id, markdown: true)
        }
        func notes(_ row: MarkdownRow) -> [NoteItem] {
            model.noteItems(path: path, lines: row.noteLines, oldSide: row.isOld)
        }

        if style.layout == .split {
            let items = model.markdownSplitItems(document, path: path, context: page.contextLines, commit: commit)
            for item in items {
                let id = PageRowID(path: path, row: item.id)
                switch item {
                case .fold(let value): fold(value, id: id)
                case .row(let pair):
                    let left = pair.left.flatMap { markdownCell($0, id: id, side: 1, page: page, style: style) }
                    let right = pair.right.flatMap { markdownCell($0, id: id, side: 2, page: page, style: style) }
                    // If one half contains a table or picture, measure both halves together in SwiftUI.
                    if (pair.left != nil && left == nil) || (pair.right != nil && right == nil) {
                        rich(MarkdownSplitRowView(model: model, path: path, row: pair, gutter: style.markdownGutter), id: id)
                        continue
                    }
                    appendPair(left, right, id: id)
                    if checkNotes {
                        let a = pair.left.map(notes) ?? []
                        let b = pair.right.map(notes) ?? []
                        guard !a.isEmpty || !b.isEmpty else { continue }
                        host(SplitNotes(model: model, indent: style.markdownGutter + 24, left: a, right: b)
                            .modifier(MarkdownReadingColumn())
                            .environment(\.diffBlameWidth, style.blameWidth)
                            .markdownLayout(in: readingWidth, gutter: style.markdownGutter, layout: .split,
                                            blame: style.blameWidth, limit: style.limit), markdown: true)
                    }
                }
            }
        } else {
            for item in model.markdownItems(document, path: path, context: page.contextLines, commit: commit) {
                let id = PageRowID(path: path, row: item.id)
                switch item {
                case .fold(let value): fold(value, id: id)
                case .row(let row):
                    guard let cell = markdownCell(row, id: id, side: 0, page: page, style: style) else {
                        rich(MarkdownRowView(model: model, path: path, row: row, gutter: style.markdownGutter), id: id)
                        continue
                    }
                    append(.line(cell), path: path, id: id, height: cell.height)
                    if checkNotes {
                        for item in notes(row) {
                            host(MarkdownNoteItem(model: model, item: item, gutter: style.markdownGutter)
                                .modifier(MarkdownReadingColumn())
                                .environment(\.diffBlameWidth, style.blameWidth)
                                .markdownLayout(in: readingWidth, gutter: style.markdownGutter, layout: .unified,
                                                blame: style.blameWidth, limit: style.limit), markdown: true)
                        }
                    }
                }
            }
        }
    }

    private func markdownCell(_ row: MarkdownRow, id: PageRowID, side: Int,
                              page: CoreTextPage, style: CanvasStyle) -> CanvasLine? {
        let slot = FindSlot.side(side, of: id.row, in: id.path, unchanged: row.change == .context)
        let cached = current.text[slot]
        let fonts = style.markdown
        let indent = CGFloat(row.quoteDepth * 16 + row.listDepth * 24)
        let width = max(1, measure - indent)
        let top: CGFloat, bottom: CGFloat, inset: CGFloat
        let text: CanvasText
        switch row.content {
        case .text(let str, let kind):
            let spacing = (fonts.lineHeight - 1) * fonts.textSize
            top = fonts.spaceAbove(kind, listDepth: row.listDepth) + spacing / 2
            bottom = (row.listDepth > 0 ? 2 : 5) + spacing / 2
            inset = 0
            text = cached ?? CanvasText(str, font: fonts.face(kind), color: page.theme.text ?? .labelColor,
                wrap: width, spacing: spacing,
                inlineCode: FontPrefs.markdownCodeFont(family: fonts.codeFamily, textSize: fonts.size(kind)))
        case .code(let str, let edge):
            top = (edge.first ? 11 : 0) + style.spacing / 2
            bottom = (edge.last ? 11 : 0) + style.spacing / 2
            inset = 10
            text = cached ?? CanvasText(str,
                font: FontPrefs.markdownCodeFont(family: fonts.codeFamily, textSize: fonts.textSize),
                color: page.theme.text ?? .labelColor, wrap: max(1, width - 20))
        case .rule:
            top = 10
            bottom = 10
            inset = 0
            text = cached ?? CanvasText("", font: style.font, color: .labelColor)
        case .properties, .tableRow, .image:
            return nil
        }
        if cached == nil { current.text[slot] = text }
        let target = row.key.map { LineTarget(path: id.path, key: $0, rowID: id.row, column: side, endLine: row.endLine) }
        let number = side == 1 && !row.isOld ? row.oldNumber : row.lines.lowerBound
        return CanvasLine(text: text, kind: row.change, target: target, old: nil, new: number, top: top,
                          indent: style.markdownGutter + 30 + indent + inset, height: top + text.height + bottom, markdown: row)
    }

    private func note(_ item: NoteItem, model: RepoModel, indent: CGFloat = 12, blame: CGFloat? = nil) {
        switch item {
        case .editor:
            host(InlineAnnotationEditor(model: model, indent: lineNumberInset).besideBlameColumn(blame))
        case .note(let note):
            host(AnnotationNoteView(annotation: note, indent: indent, onEdit: { model.beginEditing(note.anchor) },
                                    onDelete: { model.removeAnnotation(note) }).besideBlameColumn(blame))
        }
    }

    /// Only exceptional content owns a view. Re-read its intrinsic height when an
    /// image loads or the user types another line into the inline editor.
    private func host<V: View>(_ view: V, id: PageRowID? = nil, markdown: Bool = false) {
        let host = installOverlay(view, file: current, row: current.rows.count, markdown: markdown)
        // Read the intrinsic height before disabling automatic constraints.
        // Otherwise every table row starts at one point until the next run loop.
        let height = host.fittingSize.height
        host.sizingOptions = []
        append(.hosted, path: id?.path ?? "", id: id, height: height)
    }

    private func installOverlay<V: View>(_ view: V, file: CanvasFileLayout, row i: Int,
                                         markdown: Bool) -> NSHostingView<AnyView> {
        let content = view.environment(\.diffEditorWidth, readingWidth)
            .frame(width: markdown ? readingWidth : measuredWidth)
            .frame(width: measuredWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self, weak file] height in
                DispatchQueue.main.async {
                    guard let self, let file else { return }
                    self.resizeOverlay(file, row: i, height: height)
                }
            }
        let host: NSHostingView<AnyView>
        if let existing = reusable.removeValue(forKey: i) {
            host = existing
            host.sizingOptions = [.minSize, .intrinsicContentSize]
            host.rootView = AnyView(content)
        } else {
            host = NSHostingView(rootView: AnyView(content))
            // A preview added after layout must still sit below the pinned headers.
            if headers.isEmpty { document.addSubview(host) }
            else { document.addSubview(host, positioned: .above, relativeTo: surface) }
        }
        file.overlays[i] = host
        return host
    }

    private func resizeOverlay(_ file: CanvasFileLayout, row: Int, height: CGFloat) {
        let active = if let path = file.state?.path { index.section(for: path)?.file } else { index.sections.first?.file }
        guard active === file, height > 0,
              ceil(height) != file.index.edges[row + 1] - file.index.edges[row] else { return }
        anchored { index.resize(file, row: row, to: height) }
    }

    @objc private func viewportChanged() {
        guard !building, !dirty, let page, let style = snapshot?.style, measuredWidth > 0 else { return }
        let visible = contentView.bounds
        surface.frame = visible
        surface.needsDisplay = true
        if overlayX != visible.minX {
            overlayX = visible.minX
            for section in index.sections {
                let edges = section.file.index.edges
                for (i, host) in section.file.overlays {
                    host.frame = CGRect(x: visible.minX, y: section.top + edges[i], width: measuredWidth,
                                        height: edges[i + 1] - edges[i])
                }
            }
        }
        if let header = page.header {
            let sections = index.visibleSections(in: visible)
            let needed = Set(sections.compactMap(\.position))
            for i in headers.keys where !needed.contains(i) { headers.removeValue(forKey: i)?.removeFromSuperview() }
            for section in sections {
                guard let position = section.position else { continue }
                let host: NSHostingView<AnyView>
                if let existing = headers[position] {
                    host = existing
                } else {
                    host = NSHostingView(rootView: AnyView(header(page.files[position])
                        .frame(height: headerHeight)
                        .background(Color(nsColor: .windowBackgroundColor))))
                    host.sizingOptions = []
                    document.addSubview(host)
                    headers[position] = host
                }
                let y = min(max(section.top, visible.minY), section.bottom - headerHeight)
                host.frame = CGRect(x: visible.minX, y: y, width: measuredWidth, height: headerHeight)
            }
        }
        surface.configure(model: page.model, commit: page.commit?.hash, style: style, theme: page.theme,
                          measure: measure, readingWidth: readingWidth, column: column, index: index)
    }

    private func move(to point: CGPoint) {
        let proposed = CGRect(origin: point, size: contentView.bounds.size)
        contentView.scroll(to: contentView.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(contentView)
    }

    func reveal(_ id: AnyHashable, anchor: UnitPoint) {
        if dirty || measuredWidth == 0 { pending = (id, anchor); return }
        let i: Int?
        if let path = id.base as? String { i = index.section(for: path)?.start }
        else if let row = id.base as? PageRowID { i = index.position(of: row) }
        else if let row = id.base as? Int, let path = page?.files.first?.id {
            i = index.position(of: PageRowID(path: path, row: row))
        }
        else { return }
        guard let i, i < index.count else { return }
        let room = contentSize.height - (index.edge(i + 1) - index.edge(i))
        let offset = id.base is String ? 0 : max(headerHeight, anchor.y * room)
        move(to: CGPoint(x: max(0, documentWidth - contentSize.width) * anchor.x, y: index.edge(i) - offset))
    }
}
