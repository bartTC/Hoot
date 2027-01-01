import SwiftUI

// MARK: - History list

/// The History tab: the newest commits, the selected one shown in the diff area.
struct HistoryListView: View {
    @ObservedObject var model: RepoModel
    @AppStorage(FontPrefs.listFamily) private var family = ""
    @AppStorage(FontPrefs.listSize) private var size = FontPrefs.defaultListSize

    var body: some View {
        let font = Font(FontPrefs.listFont(family: family, size: size) as CTFont)
        ScrollViewReader { proxy in
            List(selection: $model.selectedCommit) {
                ForEach(model.commits) { CommitRow(commit: $0, font: font, size: size).tag($0.id) }
                if model.historyHasMore {
                    Button("Load Older Commits") { Task { await model.loadMoreHistory() } }
                        .buttonStyle(.link)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first {
                    Button("Copy Commit Hash") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                    }
                }
            }
            .onAppear {
                if let id = model.selectedCommit { proxy.scrollTo(id) }
            }
        }
        .task(id: model.root) {
            if !model.historyLoaded { await model.loadHistory() }
        }
        .overlay {
            if model.historyLoaded && model.commits.isEmpty {
                ContentUnavailableView("No Commits", systemImage: "clock",
                                       description: Text("This repository has no commits yet."))
            }
        }
    }
}

/// A commit in the list: subject, then branches/tags, short hash, author and age.
private struct CommitRow: View {
    let commit: Commit
    let font: Font
    let size: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(commit.subject)
                .font(font)
                .lineLimit(1)
                .truncationMode(.tail)
            HStack(spacing: 6) {
                Text(commit.shortHash).monospaced().fixedSize()
                // Branches and tags in one pill that gives way first when space is short.
                if !refNames.isEmpty {
                    Text(refNames.joined(separator: ", "))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        .layoutPriority(-1)
                }
                Text(commit.author).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(commit.date, format: .relative(presentation: .named))
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.system(size: size * 0.82))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .help("\(commit.subject)\n\(commit.author), \(commit.date.formatted(date: .long, time: .shortened))")
    }

    /// Branch and tag names, without git's "HEAD -> " and "tag: " prefixes.
    private var refNames: [String] {
        commit.refs.compactMap { ref in
            if ref == "HEAD" { return nil }
            if ref.hasPrefix("HEAD -> ") { return String(ref.dropFirst("HEAD -> ".count)) }
            if ref.hasPrefix("tag: ") { return String(ref.dropFirst("tag: ".count)) }
            return ref
        }
    }
}

// MARK: - Commit detail

/// A commit in the diff area: its message, then every file it changed, one after another.
/// Read-only: nothing here can be annotated.
struct CommitDetailView: View {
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

    private var theme: SyntaxTheme {
        ThemeStore.shared.theme(named: colorScheme == .dark ? darkTheme : lightTheme)
    }

    private var codeBackground: Color { Color(nsColor: theme.background ?? .textBackgroundColor) }

    /// The commit's files, for Find to look through (none while it loads).
    private var findFiles: [FindFile] {
        guard model.commitError == nil, let commit = model.renderedCommit, commit.hash == model.selectedCommit
        else { return [] }
        return commit.files.filter { !$0.diff.isBinary }.map { FindFile(id: $0.id, diff: $0.diff, layout: mode) }
    }

    var body: some View {
        detail
            .findContent(model.find, files: findFiles)
            .onChange(of: model.selectedCommit) {
                collapsed.value = []
                scrollX.value = 0   // the new commit starts scrolled to the left edge
            }
            .onChange(of: tabWidth) { model.reloadDiff() }
            .onChange(of: syntaxHighlighting) { model.reloadDiff() }
            .onChange(of: lightTheme) { model.reloadDiff() }
            .onChange(of: darkTheme) { model.reloadDiff() }
            .onChange(of: colorScheme) { model.reloadDiff() }
            .onChange(of: contextLines) {
                model.unfoldedMarkdown = [:] // rendered Markdown is folded anew
                model.reloadDiff()
            }
            .onChange(of: renderMarkdown) { model.reloadDiff() }
    }

    @ViewBuilder
    private var detail: some View {
        if let error = model.commitError {
            ContentUnavailableView("Can’t Show Commit", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if model.selectedCommit == nil {
            ContentUnavailableView("No Commit Selected", systemImage: "clock")
        } else if let commit = model.renderedCommit, commit.hash == model.selectedCommit {
            content(commit)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(codeBackground)
        }
    }

    private func content(_ commit: RenderedCommit) -> some View {
        let nsFont = FontPrefs.diffFont(family: family, size: size)
        let column = FontPrefs.digitWidth(nsFont)
        // One gutter width for every file, so the code lines up from file to file.
        let maxLine = commit.files.map(\.diff.maxLineNumber).max() ?? 0
        let gutter = LineNumber.gutter(maxLine: maxLine, digitWidth: column, visible: showLineNumbers)
        let lineMode: DiffLineMode = wrapLines ? .wrap : (mode == .split ? .truncate : .scroll)
        let maxColumns = commit.files.longestCodeLine(excluding: collapsed.value)
        let contentWidth = gutter * 2 + 16 + column + CGFloat(maxColumns) * column + 16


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
                            CoreTextPage(model: model, find: model.find, files: commit.files, commit: commit,
                                         collapsed: collapsed.value, contextLines: contextLines, reader: canvas,
                                         font: nsFont, lineHeight: lineHeight, gutter: gutter,
                                         markdownGutter: markdownColumn.gutter(gutter), theme: theme,
                                         wrap: wrapLines, limit: markdownColumn.limit, layout: mode) { file in
                                AnyView(header(file, in: commit, proxy: proxy))
                            }
                            .modifier(MarkdownSettings())
                        } else {
                            ScrollView(scrollsSideways ? [.vertical, .horizontal] : .vertical) {
                                VStack(alignment: .leading, spacing: 0) {
                                    CommitMessageView(commit: commit)
                                        .stayInView(scrollsSideways, scrollX: scrollX.value, viewportWidth: viewportWidth)
                                    DiffPage(files: commit.files) { file in
                                        if !collapsed.value.contains(file.id) {
                                            fileContent(file, gutter: gutter, commit: commit)
                                        }
                                    } header: { file in
                                        header(file, in: commit, proxy: proxy)
                                            .stayInView(scrollsSideways, scrollX: scrollX.value, viewportWidth: viewportWidth)
                                    }
                                }
                                .diffRowsStyle(font: Font(nsFont as CTFont), size: size, lineHeight: lineHeight,
                                               column: column, theme: theme, lineMode: lineMode)
                                .environment(\.diffAnnotatable, false)
                                .markdownLayout(in: viewportWidth, gutter: markdownColumn.gutter(gutter), layout: mode,
                                                blame: nil, limit: markdownColumn.limit)
                                .modifier(DiffContent(lineWidth: scrollsSideways ? contentWidth : nil,
                                                      viewportWidth: viewportWidth))
                            }
                            .defaultScrollAnchor(.topLeading)
                            // Headers follow horizontal movement. Ignore vertical scrolling to avoid redraws.
                            .onScrollGeometryChange(for: CGFloat.self) {
                                $0.contentOffset.x + $0.contentInsets.leading
                            } action: { _, x in
                                scrollX.value = scrollsSideways ? x : 0
                            }
                        }
                    }
                    .id("\(commit.hash)|\(mode.rawValue)|\(wrapLines)") // back to the top on commit/mode/wrap change
                    .background(codeBackground)
                    .onChange(of: model.unfoldedMarkdown) {
                        model.keepRowInPlace { proxy.scrollTo(PageRowID(path: $0.path, row: $0.row), anchor: $0.anchor) }
                    }
                    .onFindReveal(model.find) { match in
                        guard let file = commit.files.first(where: { $0.id == match.slot.file }) else { return }
                        collapsed.value.remove(file.id)
                        // A match in folded-away text of a rendered Markdown file: unfold it.
                        if let markdown = file.diff.markdown {
                            model.unfoldMarkdown(row: match.slot.row, of: markdown, path: file.change.path,
                                                 layout: mode, context: contextLines, commit: commit.hash)
                        }
                        // A leading anchor, or the page scrolls sideways; unwrapped lines do scroll
                        // sideways, as far as the match is along the line.
                        let sideways = scrollsSideways && file.diff.markdown == nil
                        let anchor = UnitPoint(x: sideways ? match.fraction(of: maxColumns) : 0, y: 0.3)
                        DispatchQueue.main.async {
                            withAnimation { proxy.scrollTo(PageRowID(path: file.id, row: match.slot.row), anchor: anchor) }
                        }
                    }
                }
            }
        }
    }

    private func header(_ file: CommitFile, in commit: RenderedCommit, proxy: PageReader) -> DiffFileHeader {
        let menu = FileJumpMenu(commit: commit, change: file.change) { path in
            // A history jump stays on this page and leaves the working tree selection alone.
            DispatchQueue.main.async {
                guard model.selectedCommit == commit.hash else { return }
                withAnimation { proxy.scrollTo(path, anchor: .topLeading) }
            }
        }
        return DiffFileHeader(file: file, collapsed: collapsed.value.contains(file.id), toggle: {
            if !collapsed.value.insert(file.id).inserted { collapsed.value.remove(file.id) }
        }, jump: menu)
    }

    @ViewBuilder
    private func fileContent(_ file: CommitFile, gutter: CGFloat, commit: RenderedCommit) -> some View {
        let path = file.change.path
        if file.diff.isBinary {
            BinaryPreview(root: model.root, change: file.change,
                          commit: (commit.hash, commit.parents.first), inline: true)
        } else if file.diff.unified.isEmpty {
            note(DiffDetailView.summary(file.diff.notes, change: file.change))
        } else if let markdown = file.diff.markdown {
            MarkdownPageRows(model: model, document: markdown, path: path, layout: mode,
                             gutter: markdownColumn.gutter(gutter), context: contextLines, commit: commit.hash)
        } else {
            switch mode {
            case .unified:
                ForEach(file.diff.unified.map { PageRow(path: path, row: $0) }) {
                    UnifiedRowView(model: model, path: path, row: $0.row, gutter: gutter)
                }
            case .split:
                ForEach(file.diff.split.map { PageRow(path: path, row: $0) }) {
                    SplitRowView(model: model, path: path, row: $0.row, gutter: gutter)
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
}

/// Width taken by the vertical scroll bar: only when scroll bars are always shown (they
/// overlay the content otherwise).
var visibleScrollerWidth: CGFloat {
    NSScroller.preferredScrollerStyle == .legacy
        ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
}

extension View {
    /// Headers in the commit view: as wide as the visible area. When the content scrolls
    /// sideways (unwrapped lines), they move along so they stay in view.
    @ViewBuilder
    func stayInView(_ scrollsSideways: Bool, scrollX: CGFloat, viewportWidth: CGFloat) -> some View {
        if scrollsSideways {
            frame(width: max(viewportWidth - visibleScrollerWidth, 0), alignment: .leading)
                .offset(x: scrollX)
        } else {
            frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Subject, body, author, date and hash at the top of a commit.
struct CommitMessageView: View {
    let commit: RenderedCommit

    var body: some View {
        let added = commit.files.reduce(0) { $0 + $1.diff.added }
        let removed = commit.files.reduce(0) { $0 + $1.diff.removed }
        VStack(alignment: .leading, spacing: 8) {
            Text(commit.subject)
                .font(.title3.weight(.semibold))
            if !commit.body.isEmpty {
                Text(commit.body)
                    .font(.body)
            }
            HStack(spacing: 10) {
                Text(commit.author).help(commit.email)
                Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                Text(commit.hash.prefix(10)).monospaced().help(commit.hash)
                if commit.parents.count > 1 {
                    Text("Merge, compared with its first parent")
                }
                Spacer()
                Text("\(commit.files.count) \(commit.files.count == 1 ? "file" : "files")")
                Text("+\(added)").foregroundStyle(.green)
                Text("−\(removed)").foregroundStyle(.red)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
        .lineSpacing(2)
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// A file's header where several files' diffs follow one another (a commit, or all changes on
/// one page); stays pinned while its diff scrolls by. Click to fold it away.
struct DiffFileHeader: View {
    let file: CommitFile
    let collapsed: Bool
    let toggle: () -> Void
    /// Where files can be annotated: whether this one has a note, and what the button does.
    var annotation: (exists: Bool, begin: () -> Void)? = nil
    var jump: FileJumpMenu? = nil

    var body: some View {
        let change = file.change
        HStack(spacing: 8) {
            Image(systemName: "chevron.down")
                .rotationEffect(.degrees(collapsed ? -90 : 0))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            if let old = change.oldPath {
                Text(old).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            if let jump {
                jump
            } else {
                Text(change.path).fontWeight(.semibold)
            }
            Text(change.statusDescription)
                .font(.caption)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
            Spacer()
            if !file.diff.isBinary, file.diff.added + file.diff.removed > 0 {
                Text("+\(file.diff.added)").foregroundStyle(.green)
                Text("−\(file.diff.removed)").foregroundStyle(.red)
            }
            if let annotation {
                Button(action: annotation.begin) {
                    Image(systemName: annotation.exists ? "text.bubble.fill" : "text.bubble")
                }
                .buttonStyle(.borderless)
                .help("Annotate this file")
            }
        }
        .font(.body)
        .lineSpacing(0)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .help(collapsed ? "Click to show this file’s changes" : "Click to fold away this file’s changes")
    }
}
