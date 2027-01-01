import SwiftUI

/// Identifies a row of one of the files shown on one page (all changes, or a commit): rows are
/// numbered per file, so the file is part of it (for scrolling to the row).
struct PageRowID: Hashable {
    let path: String
    let row: Int
}

struct PageRow<Row: Identifiable>: Identifiable where Row.ID == Int {
    let path: String
    let row: Row
    var id: PageRowID { PageRowID(path: path, row: row.id) }
}

/// A sidebar animation proposes a different width every frame. Keep the last
/// layout while the divider is moving, then wrap all files at the final width.
struct PageViewport<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var width: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let proposed = proxy.size.width
            let current = width ?? proposed
            content(current)
                .frame(width: current)
                .task(id: proposed) {
                    guard proposed > 0, proposed != width else { return }
                    if width != nil {
                        do { try await Task.sleep(for: .milliseconds(70)) }
                        catch { return }
                    }
                    width = proposed
                }
        }
        .clipped()
    }
}

/// Keep the measurements of Markdown paragraphs separate from those of code lines.
/// Otherwise a single lazy stack extrapolates one paragraph's height to the rest of the page.
struct DiffPage<Content: View, Header: View>: View {
    let files: [CommitFile]
    @ViewBuilder let content: (CommitFile) -> Content
    @ViewBuilder let header: (CommitFile) -> Header

    var body: some View {
        if files.contains(where: { $0.diff.markdown != nil }) {
            // Bound the initial layout work on large commits. Short sections are measured
            // by SwiftUI at the actual column width, including any notes and wrapped lines.
            let limit = min(256, 1024 / files.count)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(files) { file in
                    VStack(alignment: .leading, spacing: 0) {
                        PinnedFileHeader(path: file.id, header: header(file))
                            .zIndex(1)
                        if file.diff.markdown != nil || file.diff.unified.count <= limit {
                            content(file)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) { content(file) }
                        }
                    }
                    .coordinateSpace(name: file.id)
                }
            }
            .environment(\.pageRowLimit, limit)
            // The lighter text layout can cover more rows before falling back to lazy layout.
            .environment(\.markdownMeasureLimit, 2048 / files.count)
        } else {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(files) { file in
                    Section { content(file) } header: { header(file) }
                }
            }
        }
    }
}

/// Keep scroll updates local to the header. The next file pushes it out of the way.
private struct PinnedFileHeader<Header: View>: View {
    let path: String
    let header: Header
    @State private var offset: CGFloat = 0

    var body: some View {
        header
            .offset(y: offset)
            .onGeometryChange(for: CGFloat.self) { proxy in
                let height = proxy.bounds(of: .named(path))?.height ?? 0
                return max(0, min(-proxy.frame(in: .scrollView).minY, height - proxy.size.height))
            } action: { offset = $0 }
    }
}

extension EnvironmentValues {
    @Entry fileprivate var pageRowLimit = 128
    @Entry fileprivate var markdownMeasureLimit = 128
}

/// Count the rows that actually participate in layout. A folded chapter counts once.
struct MarkdownPageRows: View {
    @ObservedObject var model: RepoModel
    let document: MarkdownDocument
    let path: String
    let layout: DiffMode
    let gutter: CGFloat
    let context: Int
    var commit: String? = nil
    @Environment(\.pageRowLimit) private var limit
    @Environment(\.markdownMeasureLimit) private var measureLimit
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private let batchSize = 8

    var body: some View {
        switch layout {
        case .unified:
            let items = model.markdownItems(document, path: path, context: context, commit: commit)
            if items.count > batchSize, items.count <= measureLimit, !voiceOver {
                measuredRows(items)
            } else {
                rows(items) { MarkdownRowView(model: model, path: path, row: $0, gutter: gutter) }
            }
        case .split:
            rows(model.markdownSplitItems(document, path: path, context: context, commit: commit)) {
                MarkdownSplitRowView(model: model, path: path, row: $0, gutter: gutter)
            }
        }
    }

    /// Measure the text at its actual width. Keep the scroll targets in that
    /// layout even when the interactive rows are far outside the viewport.
    private func measuredRows(_ items: [MarkdownItem<MarkdownRow>]) -> some View {
        let rows = items.map { PageRow(path: path, row: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: rows.count, by: batchSize)), id: \.self) { start in
                let part = rows[start..<min(start + batchSize, rows.count)]
                let blocks = part.compactMap { item -> PageRow<MarkdownRow>? in
                    guard case .row(let row) = item.row, canMeasure(row) else { return nil }
                    return PageRow(path: path, row: row)
                }
                if blocks.count == part.count {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(blocks) { MarkdownMeasure(row: $0.row, gutter: gutter) }
                    }
                    .hidden()
                    .overlay {
                        PageBatch {
                            ForEach(blocks, id: \.row.id) {
                                MarkdownRowView(model: model, path: path, row: $0.row, gutter: gutter)
                            }
                        }
                    }
                } else {
                    ForEach(part) { item in
                        switch item.row {
                        case .row(let row):
                            MarkdownRowView(model: model, path: path, row: row, gutter: gutter)
                        case .fold(let fold):
                            MarkdownFoldView(model: model, path: path, commit: commit, fold: fold, gutter: gutter,
                                             document: document, layout: layout)
                        }
                    }
                }
            }
        }
    }

    /// Keep notes, open editors, and asynchronous image loads in the normal layout.
    private func canMeasure(_ row: MarkdownRow) -> Bool {
        if case .image = row.content { return false }
        return commit != nil || (model.editing == nil && model.annotations.isEmpty)
            || model.noteItems(path: path, lines: row.noteLines, oldSide: row.isOld).isEmpty
    }

    private func rows<Row, Block: View>(_ items: [MarkdownItem<Row>],
                                        @ViewBuilder block: @escaping (Row) -> Block) -> some View {
        DocumentRows(count: items.count, limit: limit) {
            ForEach(items.map { PageRow(path: path, row: $0) }) { item in
                switch item.row {
                case .row(let row): block(row)
                case .fold(let fold):
                    MarkdownFoldView(model: model, path: path, commit: commit, fold: fold, gutter: gutter,
                                     document: document, layout: layout)
                }
            }
        }
    }
}

/// Only the overlay tracks scrolling. Preparing the next few rows ahead of the
/// viewport keeps pointer handling local without resizing the scroll document.
private struct PageBatch<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var near = false

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                if near { VStack(alignment: .leading, spacing: 0, content: content) }
            }
            .onGeometryChange(for: Bool.self) { proxy in
                guard let height = proxy.bounds(of: .scrollView)?.height else { return true }
                let rect = proxy.frame(in: .scrollView)
                return rect.maxY >= -height / 2 && rect.minY <= height * 1.5
            } action: { near = $0 }
    }
}

/// Every changed file's diff on one page (View → Show All Changes), for an overview of a
/// change that touches several files. Like a commit on the History tab, but lines and files
/// can be annotated; picking a file in the list scrolls to it.
struct AllChangesView: View {
    @ObservedObject var model: RepoModel
    let mode: DiffMode
    @AppStorage(CoreTextPage.key) private var coreText = true
    @StateObject private var canvas = CanvasReader()
    @AppStorage(FontPrefs.diffFamily) private var family = ""
    @AppStorage(FontPrefs.diffSize) private var size = FontPrefs.defaultDiffSize
    @AppStorage(FontPrefs.tabWidth) private var tabWidth = FontPrefs.defaultTabWidth
    @AppStorage(FontPrefs.lineHeight) private var lineHeight = FontPrefs.defaultLineHeight
    @AppStorage("syntaxHighlighting") private var syntaxHighlighting = true
    @AppStorage("showLineNumbers") private var showLineNumbers = true
    @AppStorage("wrapLines") private var wrapLines = true
    @AppStorage(RepoModel.showBlameKey) private var showBlame = false
    @AppStorage(DiffContext.key) private var contextLines = DiffContext.standard
    @AppStorage(MarkdownRenderer.key) private var renderMarkdown = true
    var markdownColumn = MarkdownColumn()
    @AppStorage(ThemePrefs.lightKey) private var lightTheme = ThemeStore.defaultLight
    @AppStorage(ThemePrefs.darkKey) private var darkTheme = ThemeStore.defaultDark
    @Environment(\.colorScheme) private var colorScheme
    /// Files folded away by clicking their header.
    @StateObject private var collapsed = Box<Set<String>>([])
    /// How far the content is scrolled sideways (unwrapped lines); headers move along.
    @StateObject private var scrollX = Box<CGFloat>(0)
    /// Where ⌥⌘↓/↑ continue from: the change last jumped to, or the file last scrolled to.
    @StateObject private var cursor = Box<Cursor?>(nil)
    /// The file of the annotation just scrolled to: picking it in the pane also selects its
    /// file, which must not scroll to the file's top instead.
    @StateObject private var revealed = Box<String?>(nil)

    private enum Cursor {
        case change(PageRowID)
        case file(String)
    }

    private var theme: SyntaxTheme {
        ThemeStore.shared.theme(named: colorScheme == .dark ? darkTheme : lightTheme)
    }

    private var codeBackground: Color { Color(nsColor: theme.background ?? .textBackgroundColor) }

    var body: some View {
        detail
            .findContent(model.find, files: (model.allChanges ?? []).filter { !$0.diff.isBinary }
                .map { FindFile(id: $0.id, diff: $0.diff, layout: mode) })
            .onChange(of: tabWidth) { model.reloadDiff() }
            .onChange(of: syntaxHighlighting) { model.reloadDiff() }
            .onChange(of: lightTheme) { model.reloadDiff() }
            .onChange(of: darkTheme) { model.reloadDiff() }
            .onChange(of: colorScheme) { model.reloadDiff() }
            .onChange(of: contextLines) {
                model.unfoldedMarkdown = [:] // rendered Markdown is folded anew
                model.reloadDiff()
            }
            .onChange(of: showBlame) { model.loadBlame() }
            .onChange(of: renderMarkdown) {
                model.mark = nil // the marked rows are other rows in the other view
                model.reloadDiff()
            }
    }

    @ViewBuilder
    private var detail: some View {
        if let error = model.allChangesError {
            ContentUnavailableView("Can’t Read Changes", systemImage: "doc.badge.ellipsis",
                                   description: Text(error))
        } else if let files = model.allChanges {
            if files.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "checkmark.circle",
                                       description: Text("Nothing differs from HEAD."))
            } else {
                content(files)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(codeBackground)
        }
    }

    private func content(_ files: [CommitFile]) -> some View {
        let nsFont = FontPrefs.diffFont(family: family, size: size)
        let column = FontPrefs.digitWidth(nsFont)
        // One gutter width for every file, so the code lines up from file to file.
        let maxLine = files.map(\.diff.maxLineNumber).max() ?? 0
        let gutter = LineNumber.gutter(maxLine: maxLine, digitWidth: column, visible: showLineNumbers)
        let lineMode: DiffLineMode = wrapLines ? .wrap : (mode == .split ? .truncate : .scroll)
        let maxColumns = files.longestCodeLine(excluding: collapsed.value)
        // Blame column: for every file, so the code lines up (empty for files not at HEAD).
        let blameWidth: CGFloat? = showBlame ? (size * 15).rounded() : nil
        let contentWidth = (blameWidth ?? 0) + gutter * 2 + 16 + column + CGFloat(maxColumns) * column + 16

        // The divider keeps the scroll view off the window's top edge; touching it, AppKit lets
        // the content scroll under the (transparent) toolbar.
        return VStack(spacing: 0) {
            Divider()
            PageViewport { viewportWidth in
                let scrollsSideways = lineMode == .scroll
                ScrollViewReader { swiftUI in
                    let proxy = PageReader(swiftUI: swiftUI, canvas: coreText ? canvas : nil)
                    Group {
                        if coreText {
                            CoreTextPage(model: model, find: model.find, files: files, commit: nil,
                                         collapsed: collapsed.value, contextLines: contextLines, reader: canvas,
                                         font: nsFont, lineHeight: lineHeight, gutter: gutter,
                                         markdownGutter: markdownColumn.gutter(gutter), theme: theme,
                                         wrap: wrapLines, limit: markdownColumn.limit, layout: mode,
                                         blameWidth: blameWidth, blame: model.allBlameRows) { file in
                                AnyView(header(file))
                            }
                            .modifier(MarkdownSettings())
                        } else {
                            ScrollView(scrollsSideways ? [.vertical, .horizontal] : .vertical) {
                                DiffPage(files: files) { file in
                                    fileNote(file)
                                        .stayInView(scrollsSideways, scrollX: scrollX.value,
                                                    viewportWidth: viewportWidth)
                                    if !collapsed.value.contains(file.id) {
                                        fileContent(file, gutter: gutter)
                                    }
                                } header: { file in
                                    header(file)
                                        .stayInView(scrollsSideways, scrollX: scrollX.value,
                                                    viewportWidth: viewportWidth)
                                }
                                .coordinateSpace(.named(DiffLines.space))
                                .diffRowsStyle(font: Font(nsFont as CTFont), size: size, lineHeight: lineHeight,
                                               column: column, theme: theme, lineMode: lineMode)
                                .environment(\.diffBlameWidth, blameWidth)
                                .markdownLayout(in: viewportWidth, gutter: markdownColumn.gutter(gutter), layout: mode,
                                                blame: blameWidth, limit: markdownColumn.limit)
                                .modifier(DiffContent(lineWidth: scrollsSideways ? contentWidth : nil,
                                                      viewportWidth: viewportWidth))
                            }
                            .defaultScrollAnchor(.topLeading)
                            // Only the horizontal offset: vertical scrolling shouldn't redraw anything.
                            .onScrollGeometryChange(for: CGFloat.self) {
                                $0.contentOffset.x + $0.contentInsets.leading
                            } action: { _, x in
                                scrollX.value = scrollsSideways ? x : 0
                            }
                        }
                    }
                    .background { UnmarkOnEscape(model: model) }
                    .id("\(mode.rawValue)|\(wrapLines)") // back to the top on mode/wrap change
                    .background(codeBackground)
                    .onAppear { scrollIfRequested(proxy, files: files) }
                    .onChange(of: model.scrollRequest) { scrollIfRequested(proxy, files: files) }
                    .onChange(of: model.selection) { showSelectedFile(proxy, files: files) }
                    .onChange(of: model.changeJump) { jump(proxy, files: files) }
                    .onChange(of: model.unfoldedMarkdown) {
                        model.keepRowInPlace { proxy.scrollTo(PageRowID(path: $0.path, row: $0.row), anchor: $0.anchor) }
                    }
                    .onFindReveal(model.find) { match in
                        guard let file = files.first(where: { $0.id == match.slot.file }) else { return }
                        collapsed.value.remove(file.id)
                        // A match in folded-away text of a rendered Markdown file: unfold it.
                        if let markdown = file.diff.markdown {
                            model.unfoldMarkdown(row: match.slot.row, of: markdown, path: file.change.path,
                                                 layout: mode, context: contextLines)
                        }
                        cursor.value = .file(file.id) // ⌥⌘↓/↑ go on from this file
                        // Unwrapped lines scroll sideways too, as far as the match is along the line.
                        let sideways = scrollsSideways && file.diff.markdown == nil
                        scroll(proxy, to: PageRowID(path: file.id, row: match.slot.row),
                               anchor: UnitPoint(x: sideways ? match.fraction(of: maxColumns) : 0, y: 0.3))
                    }
                }
            }
        }
    }

    private func header(_ file: CommitFile) -> some View {
        let anchor = NoteAnchor(path: file.change.path)
        return DiffFileHeader(file: file, collapsed: collapsed.value.contains(file.id),
                              toggle: { toggle(file.id) },
                              annotation: (model.annotation(at: anchor) != nil, { model.beginEditing(anchor) }),
                              jump: FileJumpMenu(model: model, change: file.change))
            .contextMenu { FileOpenMenuItems(root: model.root, path: file.change.path) }
    }

    private func toggle(_ file: String) {
        if collapsed.value.contains(file) {
            collapsed.value.remove(file)
        } else {
            collapsed.value.insert(file)
        }
    }

    /// The note on the whole file (or its open editor), under the file's header; it stays when
    /// the file is folded away.
    @ViewBuilder
    private func fileNote(_ file: CommitFile) -> some View {
        let anchor = NoteAnchor(path: file.change.path)
        if model.editing?.note.anchor == anchor {
            InlineAnnotationEditor(model: model, indent: 12)
        } else if let note = model.annotation(at: anchor) {
            AnnotationNoteView(annotation: note, indent: 8,
                               onEdit: { model.beginEditing(anchor) },
                               onDelete: { model.removeAnnotation(note) })
                .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func fileContent(_ file: CommitFile, gutter: CGFloat) -> some View {
        let path = file.change.path
        let blame = model.allBlameRows[file.id]
        if file.diff.isBinary {
            BinaryPreview(root: model.root, change: file.change, inline: true)
        } else if file.diff.unified.isEmpty {
            note(DiffDetailView.summary(file.diff.notes, change: file.change))
        } else if let markdown = file.diff.markdown {
            MarkdownPageRows(model: model, document: markdown, path: path, layout: mode,
                             gutter: markdownColumn.gutter(gutter), context: contextLines)
        } else {
            switch mode {
            case .unified:
                ForEach(file.diff.unified.map { PageRow(path: path, row: $0) }) {
                    UnifiedRowView(model: model, path: path, row: $0.row, gutter: gutter, blame: blame?.unified[$0.row.id])
                }
            case .split:
                ForEach(file.diff.split.map { PageRow(path: path, row: $0) }) {
                    SplitRowView(model: model, path: path, row: $0.row, gutter: gutter, blame: blame?.split[$0.row.id])
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }

    // MARK: Scrolling

    /// - Parameter anchor: a leading one (x = 0). Unwrapped lines make the page wider than the
    ///   window, and any other anchor also scrolls sideways, e.g. `.top` to the page's middle.
    private func scroll(_ proxy: PageReader, to id: some Hashable, anchor: UnitPoint) {
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(id, anchor: anchor) }
        }
    }

    /// A file picked in the list (or ⌥⌘→/←): its header goes to the top.
    private func showSelectedFile(_ proxy: PageReader, files: [CommitFile]) {
        model.pendingChangeAnchor = nil
        // An annotation picked in the pane scrolls to its line instead (before or after this).
        let wasRevealed = revealed.value
        revealed.value = nil
        guard model.scrollRequest == nil, let path = model.selection, path != wasRevealed,
              files.contains(where: { $0.id == path }) else { return }
        cursor.value = .file(path)
        scroll(proxy, to: path, anchor: .topLeading)
    }

    /// Jump to an annotated line (or file) when one is picked in the annotations pane.
    private func scrollIfRequested(_ proxy: PageReader, files: [CommitFile]) {
        guard let request = model.scrollRequest else { return }
        model.scrollRequest = nil
        guard let file = files.first(where: { $0.change.path == request.path }) else { return }
        revealed.value = file.id
        cursor.value = .file(file.id)
        guard let key = request.key else {
            scroll(proxy, to: file.id, anchor: .topLeading)
            return
        }
        let row: Int?
        if let markdown = file.diff.markdown {
            row = markdown.rowID(showing: key, layout: mode)
        } else {
            row = switch mode {
            case .unified: file.diff.unified.first { $0.key == key }?.id
            case .split: file.diff.split.first { $0.left?.key == key || $0.right?.key == key }?.id
            }
        }
        guard let row else { return }
        collapsed.value.remove(file.id)
        scroll(proxy, to: PageRowID(path: file.id, row: row), anchor: .leading)
    }

    /// ⌥⌘↓/↑: the next/previous run of changed lines, from file to file.
    private func jump(_ proxy: PageReader, files: [CommitFile]) {
        guard let request = model.changeJump else { return }
        model.changeJump = nil
        let shown = files.filter { !collapsed.value.contains($0.id) && !$0.diff.isBinary }
        let starts = shown.flatMap { file in
            DiffDetailView.changeStarts(file.diff, layout: mode).map { PageRowID(path: file.id, row: $0) }
        }
        let index: Int
        switch cursor.value {
        case .change(let id) where starts.contains(id):
            index = starts.firstIndex(of: id)! + (request.forward ? 1 : -1)
        case .file(let path) where shown.contains(where: { $0.id == path }):
            // From a file's header: into that file, or back into the one before it.
            let first = starts.firstIndex { $0.path == path }
                ?? starts.firstIndex { id in
                    shown.firstIndex { $0.id == id.path }! > shown.firstIndex { $0.id == path }!
                } ?? starts.count
            index = request.forward ? first : first - 1
        default:
            index = request.forward ? 0 : starts.count - 1
        }
        guard starts.indices.contains(index) else { NSSound.beep(); return }
        cursor.value = .change(starts[index])
        scroll(proxy, to: starts[index], anchor: UnitPoint(x: 0, y: 0.2))
    }
}
