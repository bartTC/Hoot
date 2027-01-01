import SwiftUI

struct ContentView: View {
    @ObservedObject var model: RepoModel
    let handle: WindowHandle
    @AppStorage("diffMode") private var mode: DiffMode = .unified
    @AppStorage("wrapLines") private var wrapLines = true
    @AppStorage(AnnotationsPane.collapsedKey) private var annotationsCollapsed = false
    @AppStorage(RepoModel.showBlameKey) private var showBlame = false
    @AppStorage(RepoModel.showAllChangesKey) private var showAllChanges = false
    @AppStorage(MarkdownRenderer.key) private var renderMarkdown = true
    @AppStorage(MarkdownRenderer.fullWidthKey) private var fullWidthMarkdown = false

    /// The diff area shows one file, and it is a rendered Markdown file: what is about lines of
    /// code (wrapping, blame) has nothing to act on.
    private var rendersMarkdownAlone: Bool {
        guard model.sidebarTab != .history, !allChangesShown else { return false }
        return model.rendered?.markdown != nil
    }

    /// Every changed file on one page instead of the selected one is asked for: only on the
    /// Changes tab. (A change too large for one page is still shown file by file.)
    private var allChangesWanted: Bool {
        model.isRepository && !model.isFileWindow && showAllChanges && model.sidebarTab == .changes
    }

    private var allChangesShown: Bool { allChangesWanted && !model.tooManyChanges }

    /// The diff with its toolbar items. They're declared on the detail column itself so they
    /// (and the spacer pushing the buttons right) land in the detail part of the toolbar.
    private var diffView: some View {
        let inHistory = model.isRepository && model.sidebarTab == .history
        return VStack(spacing: 0) {
            FindBar(find: model.find, escCloses: model.editing == nil,
                    divider: !inHistory && !allChangesWanted)
            if inHistory {
                CommitDetailView(model: model, mode: mode)
            } else if allChangesShown {
                AllChangesView(model: model, mode: mode)
            } else {
                if allChangesWanted { TooManyChangesNotice() }
                DiffDetailView(model: model, mode: mode, showsFileList: !model.isFileWindow)
            }
        }
        .toolbar {
            if !model.isFileWindow {
                ToolbarItem(placement: .navigation) { BackForwardButtons(model: model) }
            }
            ToolbarItem(placement: .navigation) { RepoTitle(model: model) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup {
                // Without a drawn title nothing fills the middle; keep the buttons on the right.
                Spacer()
                if model.isRepository {
                    Picker("Layout", selection: $mode) {
                        Label("Stacked", systemImage: "rectangle.split.1x2").tag(DiffMode.unified)
                        Label("Side by Side", systemImage: "rectangle.split.2x1").tag(DiffMode.split)
                    }
                    .pickerStyle(.segmented)
                    .help("Stacked (⌘1) / Side by side (⌘2)")

                    if !model.isFileWindow {
                        Toggle(isOn: $showAllChanges) {
                            Label("Show All Changes", systemImage: "rectangle.stack")
                        }
                        .toggleStyle(.button)
                        .help("Show the changes of all files on one page (⇧⌘A)")
                        .disabled(model.sidebarTab != .changes)
                    }
                }
                Toggle(isOn: Binding(get: { !annotationsCollapsed }, set: { annotationsCollapsed = !$0 })) {
                    Label("Show Annotations", systemImage: "rectangle.bottomthird.inset.filled")
                }
                .toggleStyle(.button)
                .badge(annotationsCollapsed && model.hasAnnotationsPane ? model.paneAnnotations.count : 0)
                .help(annotationsCollapsed ? "Show annotations (⌥⌘A)" : "Hide annotations (⌥⌘A)")
                .disabled(!model.hasAnnotationsPane)

                if model.isFileWindow, !model.isRepository, let path = model.selection {
                    Button {
                        let anchor = NoteAnchor(path: path)
                        if model.editing?.note.anchor == anchor { model.saveEditing() }
                        else { model.beginEditing(anchor) }
                    } label: {
                        Label("Annotate File", systemImage: model.annotation(path: path, key: nil) == nil
                              ? "text.bubble" : "text.bubble.fill")
                    }
                    .background(EditorFrame(draft: model.editorDraft, target: \.fileAnnotationButton))
                    .help("Annotate this file")
                }
                Toggle(isOn: $renderMarkdown) {
                    Label("Render Markdown", systemImage: "doc.richtext")
                }
                .toggleStyle(.button)
                .help("Show Markdown files rendered instead of as source (⇧⌘M)")

                if rendersMarkdownAlone {
                    Toggle(isOn: $fullWidthMarkdown) {
                        Label("Full-Width Markdown", systemImage: "arrow.left.and.right")
                    }
                    .toggleStyle(.button)
                    .help(fullWidthMarkdown ? "Use a readable Markdown column" : "Use the full width for Markdown")
                } else {
                    Toggle(isOn: $wrapLines) {
                        Label("Wrap Lines", systemImage: "arrow.turn.down.left")
                    }
                    .toggleStyle(.button)
                    .help("Wrap long lines (⌥Z)")
                }

                if model.isRepository {
                    Toggle(isOn: $showBlame) {
                        Label("Show Blame", systemImage: "person.text.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("Show who last changed each line (⌥⌘B)")
                    .disabled(model.sidebarTab == .history || rendersMarkdownAlone)
                }
                Button { Task { await model.refresh() } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh (⇧⌘R)")
                .disabled(model.root == nil)
            }
        }
    }

    var body: some View {
        // Annotations pane sits below the split view and takes real space
        // (a safe-area inset would let the split view's columns scroll underneath it).
        Group {
            if model.target == nil {
                OpenItemView(handle: handle)
            } else {
                VStack(spacing: 0) {
                    NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
                        SidebarView(model: model, handle: handle)
                            .navigationSplitViewColumnWidth(min: 200, ideal: 280, max: 500)
                    } detail: {
                        diffView
                    }
                    .onChange(of: model.sidebarVisibility, initial: true) {
                        if model.sidebarVisibility != .detailOnly { model.browseFolder() }
                    }
                    if model.hasAnnotationsPane && !annotationsCollapsed {
                        AnnotationsPane(model: model)
                    }
                }
            }
        }
        // Let AppKit blur the document as it passes behind the toolbar.
        .scrollEdgeEffectStyle(.hard, for: .top)
        // The window title names the file (Window menu, Mission Control) but isn't drawn in the
        // toolbar; the toolbar shows the repository and its branch instead.
        .navigationTitle(windowTitle)
        .toolbar(removing: .title)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            WindowRouter.shared.open(url, preferring: handle)
            return true
        }
        .alert("Can’t open item", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .alert("Annotations", isPresented: Binding(
            get: { model.annotationError != nil },
            set: { if !$0 { model.annotationError = nil } }
        )) {
            Button("OK") { model.annotationError = nil }
        } message: {
            Text(model.annotationError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            handle.updateRex()
            Task { await model.refresh() }
        }
        .onChange(of: allChangesWanted, initial: true) { model.setShowsAllChanges(allChangesWanted) }
    }
}

extension ContentView {
    /// The shown file's name, or the shown commit's subject on the History tab.
    fileprivate var windowTitle: String {
        if model.sidebarTab == .history {
            return model.commits.first { $0.id == model.selectedCommit }?.subject ?? model.repoName
        }
        return model.selection.map { ($0 as NSString).lastPathComponent } ?? model.repoName
    }
}

/// Above the diff when Show All Changes is on but the change is too large for one page.
private struct TooManyChangesNotice: View {
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Label("Too many changes for one page (more than \(RepoModel.allChangesFileLimit) files or "
                  + "\(RepoModel.allChangesLineLimit.formatted()) lines): showing one file at a time.",
                  systemImage: "rectangle.stack")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

/// Back/forward through the files and commits shown (⌘[ / ⌘]), like Finder and Xcode.
private struct BackForwardButtons: View {
    @ObservedObject var model: RepoModel

    var body: some View {
        ControlGroup {
            Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .help("Back (⌘[)")
                .disabled(!model.canGoBack)
            Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .help("Forward (⌘])")
                .disabled(!model.canGoForward)
        }
        .controlGroupStyle(.navigation)
    }
}

/// The opened item and, in a repository, its current branch.
private struct RepoTitle: View {
    @ObservedObject var model: RepoModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.toolbarTitle)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            if !model.branch.isEmpty {
                Text(model.branch)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.quaternary))
            }
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) {
            WorktreeProgress(switching: model.isSwitchingRepository)
        }
        .padding(.leading, 6)
        .help(model.target?.url.path ?? "")
        .background(ToolbarPriorities())
    }
}

/// Keep the title's width fixed while Git prepares the next worktree. There is no
/// reliable completion fraction, so a moving segment signals activity only.
private struct WorktreeProgress: View {
    let switching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        ZStack {
            if visible {
                Capsule()
                    .fill(.blue.opacity(reduceMotion ? 1 : 0.32))
                    .overlay {
                        if !reduceMotion {
                            GeometryReader { proxy in
                                let width = proxy.size.width
                                Capsule()
                                    .fill(.blue)
                                    .frame(width: width * 0.4)
                                    .phaseAnimator([false, true]) { segment, trailing in
                                        segment.offset(x: trailing ? width * 0.6 : 0)
                                    } animation: { _ in .easeInOut(duration: 0.8) }
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Switching worktrees")
                    .transition(.opacity)
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .task(id: switching) {
            // Fast switches should finish without a flash or a delay to the actual swap.
            if switching {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.14)) { visible = switching }
        }
    }
}

/// Says which toolbar items stay longest when the window gets too narrow for all of them.
/// The buttons at the right go first, from right to left, as they do anyway; then back and
/// forward; then the title this sits in; last the sidebar's buttons. SwiftUI has no setting
/// for it, so this sets it on the AppKit items, and again when the toolbar makes new ones.
private struct ToolbarPriorities: NSViewRepresentable {
    var priority: NSToolbarItem.VisibilityPriority = .high

    func makeNSView(context: Context) -> NSView {
        let anchor = Anchor()
        anchor.priority = priority
        return anchor
    }
    func updateNSView(_ view: NSView, context: Context) { (view as? Anchor)?.applySoon() }

    final class Anchor: NSView {
        /// The sidebar's buttons, by their labels.
        static let last: Set = ["Switch Worktree", "Hide Sidebar", "Show Sidebar", "Open File or Folder"]
        var priority: NSToolbarItem.VisibilityPriority = .high
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if observers.isEmpty {
                // New items, and the moment the order matters.
                for name in [NSToolbar.willAddItemNotification, NSWindow.didResizeNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                        [weak self] _ in MainActor.assumeIsolated { self?.applySoon() }
                    })
                }
            }
            applySoon()
            // The sidebar's items come a little after the title.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.apply() }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        /// An item has its view, and is in its toolbar, only after the current update.
        func applySoon() { DispatchQueue.main.async { [weak self] in self?.apply() } }

        private func apply() {
            for item in NSApp.windows.flatMap({ $0.toolbar?.items ?? [] }) {
                let priority: NSToolbarItem.VisibilityPriority
                if let host = item.view, isDescendant(of: host) {
                    priority = self.priority
                } else if Self.last.contains(item.label) {
                    priority = .user
                } else {
                    continue
                }
                if item.visibilityPriority != priority { item.visibilityPriority = priority }
            }
        }
    }
}

// MARK: - Sidebar

/// Only repositories need the tab picker above the file list.
struct SidebarView: View {
    @ObservedObject var model: RepoModel
    @ObservedObject var handle: WindowHandle
    /// The Changes and the Files list, kept while the History tab is shown.
    @StateObject private var fileLists = FileListPanes()

    var body: some View {
        VStack(spacing: 0) {
            if model.isRepository {
                Picker("Show", selection: $model.sidebarTab) {
                    ForEach(SidebarTab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Changed files (⌃⌘1), all files (⌃⌘2), or the commit history (⌃⌘3)")
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

            }
            if model.sidebarTab == .history {
                HistoryListView(model: model)
            } else {
                FileListView(model: model, handle: handle, panes: fileLists, showAll: model.sidebarTab == .files)
            }
        }
        // macOS places its default toggle after every other sidebar item.
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            let hidden = model.sidebarVisibility == .detailOnly
            let placement: ToolbarItemPlacement = hidden ? .navigation : .automatic
            if model.isRepository, let rex = handle.installedRex {
                ToolbarItem(placement: placement) {
                    ControlGroup {
                        WorktreeMenu(model: model, handle: handle)
                        RexButton(rex: rex, connection: handle.rex, handle: handle)
                    }
                    .controlGroupStyle(.navigation)
                    .background(ToolbarPriorities(priority: .user))
                }
                ToolbarSpacer(.fixed, placement: placement)
            }
            ToolbarItemGroup(placement: placement) {
                if handle.installedRex == nil { WorktreeMenu(model: model, handle: handle) }
                Button {
                    withAnimation { model.sidebarVisibility = hidden ? .all : .detailOnly }
                } label: {
                    Label(hidden ? "Show Sidebar" : "Hide Sidebar", systemImage: "sidebar.left")
                }
                .help(hidden ? "Show Sidebar (⌃⌘S)" : "Hide Sidebar (⌃⌘S)")
                OpenItemButton(handle: handle)
            }
        }
    }
}

/// The sidebar's toolbar button for opening a file or folder.
struct OpenItemButton: View {
    let handle: WindowHandle
    var body: some View {
        Button { WindowRouter.shared.chooseItem(preferring: handle) } label: {
            Label("Open File or Folder", systemImage: "folder")
        }
        .help("Open File or Folder (⌘O)")
    }
}

/// The sidebar's toolbar button for switching between the repository's worktrees. Always
/// there, also with just the one worktree, so it's where one expects it.
struct WorktreeMenu: View {
    @ObservedObject var model: RepoModel
    let handle: WindowHandle

    var body: some View {
        if model.isRepository {
            Menu {
                WorktreeMenuItems(model: model, handle: handle)
            } label: {
                Label("Switch Worktree", systemImage: "arrow.triangle.branch")
            }
            .disabled(model.worktrees.isEmpty)
            .help("Switch to another worktree of this repository")
            .accessibilityLabel("Switch Worktree")
        }
    }
}

/// The repository's worktrees as menu items, the shown one checked. Picking another one shows
/// it in this window. The main worktree (git lists it first) and the linked ones are in
/// sections of their own, with headers: a folder named like a branch ("main") otherwise
/// reads as a branch, and the headers say that each row is a worktree.
struct WorktreeMenuItems: View {
    @ObservedObject var model: RepoModel
    let handle: WindowHandle

    var body: some View {
        if let main = model.worktrees.first {
            Section("Main Worktree") { item(main) }
        }
        let linked = model.worktrees.dropFirst()
        if !linked.isEmpty {
            Section("Linked Worktrees") {
                ForEach(linked) { item($0) }
            }
        }
    }

    private func item(_ worktree: Worktree) -> some View {
        Toggle(title(worktree), isOn: Binding(
            get: { model.isCurrent(worktree) },
            set: { on in
                guard on else { return }
                model.saveEditing() // an open annotation editor belongs to this worktree
                WindowRouter.shared.switchWorktree(to: worktree.path, from: handle)
            }))
            // The branch in a pill at the right, like next to the repository's name.
            .badge(worktree.branch)
            .help((worktree.path as NSString).abbreviatingWithTildeInPath)
    }

    /// The worktree's folder name; the whole path where folders share a name.
    private func title(_ worktree: Worktree) -> String {
        let sharesName = model.worktrees.contains { $0.name == worktree.name && $0.path != worktree.path }
        return sharesName ? (worktree.path as NSString).abbreviatingWithTildeInPath : worktree.name
    }
}

/// The starting point for an empty window.
struct OpenItemView: View {
    @ObservedObject var handle: WindowHandle

    var body: some View {
        ContentUnavailableView {
            Label("Open a File or Folder", systemImage: "folder")
        } description: {
            Text("Drop a file, folder or Git repository here,\nor open one with “hoot”.")
        } actions: {
            VStack(spacing: 16) {
                HStack {
                    Button("Open…") { WindowRouter.shared.chooseItem(preferring: handle) }
                    RecentRepositoriesMenu(handle: handle).fixedSize()
                }
                if let rex = handle.installedRex {
                    RexButton(rex: rex, connection: handle.rex, handle: handle, dashboard: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onAppear { RecentRepositories.shared.reload() }
        // The empty window has a toolbar too, with nothing in it: macOS leaves one blank that
        // is first created while the window is in full screen.
        .toolbar { ToolbarItem { Spacer() } }
    }
}

// MARK: - Diff detail

struct DiffDetailView: View {
    @AppStorage(CoreTextPage.key) private var coreText = true
    @StateObject private var canvas = CanvasReader()
    @ObservedObject var model: RepoModel
    let mode: DiffMode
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

    /// Theme for the current appearance (light/dark chosen separately in Settings).
    private var theme: SyntaxTheme {
        ThemeStore.shared.theme(named: colorScheme == .dark ? darkTheme : lightTheme)
    }

    private var codeBackground: Color { Color(nsColor: theme.background ?? .textBackgroundColor) }

    /// The change last jumped to (per file), for ⌥⌘↓/↑.
    @StateObject private var changeCursor = Box<(file: String, index: Int)?>(nil)
    /// False in a file's own window: change navigation then stays within the file.
    var showsFileList = true

    /// The file shown, for Find to look through (nothing while it loads, or for a picture).
    private var findFiles: [FindFile] {
        guard let change = model.selectedChange, let diff = model.rendered, diff.changeID == change.id,
              !diff.isBinary else { return [] }
        return [FindFile(id: change.path, diff: diff, layout: change.isUnchanged ? .unified : mode)]
    }

    var body: some View {
        detail
            .findContent(model.find, files: findFiles)
            .onChange(of: tabWidth) { model.reloadDiff() }
            .onChange(of: syntaxHighlighting) { model.reloadDiff() }
            .onChange(of: lightTheme) { model.reloadDiff() }
            .onChange(of: darkTheme) { model.reloadDiff() }
            .onChange(of: colorScheme) { model.reloadDiff() }
            .onChange(of: showBlame) { model.loadBlame() }
            .onChange(of: contextLines) {
                model.unfoldedMarkdown = [:] // rendered Markdown is folded anew
                model.reloadDiff()
            }
            .onChange(of: renderMarkdown) {
                model.mark = nil // the marked rows are other rows in the other view
                model.reloadDiff()
            }
    }

    @ViewBuilder
    private var detail: some View {
        if let change = model.selectedChange {
            VStack(spacing: 0) {
                if showsFileList || model.isRepository {
                    header(change)
                    Divider()
                }
                fileNote(change)
                if let error = model.documentError {
                    ContentUnavailableView("Can’t Read File", systemImage: "doc.badge.ellipsis",
                                           description: Text(error))
                } else if let diff = model.rendered, diff.changeID == change.id {
                    content(diff, change: change)
                } else {
                    codeBackground
                }
            }
            // Images, binary files and empty diffs have no changes to step through: go on to
            // the adjacent file. (Text diffs handle the jump in their scroll view.)
            .onChange(of: model.changeJump) {
                guard let request = model.changeJump, let diff = model.rendered, diff.changeID == change.id,
                      diff.isBinary || diff.unified.isEmpty else { return }
                model.changeJump = nil
                if showsFileList { model.selectAdjacentFile(forward: request.forward,
                                                            landOn: request.forward ? .first : .last) }
            }
        } else {
            ContentUnavailableView("No File Selected", systemImage: "doc.text.magnifyingglass")
        }
    }

    private func header(_ change: FileChange) -> some View {
        let target = NoteAnchor(path: change.path)
        return HStack(spacing: 8) {
            if let old = change.oldPath {
                Text(old).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            if showsFileList, let menu = FileJumpMenu(model: model, change: change) {
                menu
                    .contextMenu { FileOpenMenuItems(root: model.root, path: change.path) }
            } else {
                // Double-clicking the name annotates the file, like the speech-bubble button.
                Text(change.path).fontWeight(.semibold)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.beginEditing(target) }
                    .help("Double-click to annotate this file")
                    .contextMenu { FileOpenMenuItems(root: model.root, path: change.path) }
            }
            if model.isRepository {
                Text(change.statusDescription)
                    .font(.caption)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
            }
            Spacer()
            if let d = model.rendered, d.changeID == change.id, !d.isBinary, d.added + d.removed > 0 {
                Text("+\(d.added)").foregroundStyle(.green)
                Text("−\(d.removed)").foregroundStyle(.red)
            }
            Button { model.beginEditing(target) } label: {
                Image(systemName: model.annotation(path: change.path, key: nil) == nil
                      ? "text.bubble" : "text.bubble.fill")
            }
            .buttonStyle(.borderless)
            .help("Annotate this file")
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The note on the whole file (or its open editor), shown under the file header.
    @ViewBuilder
    private func fileNote(_ change: FileChange) -> some View {
        if model.editing?.note.anchor == NoteAnchor(path: change.path) {
            InlineAnnotationEditor(model: model, indent: 12) // under the file name
                .padding(.vertical, 2)
            Divider()
        } else if let note = model.annotation(path: change.path, key: nil) {
            AnnotationNoteView(annotation: note, indent: 8,
                               onEdit: { model.beginEditing(note.anchor) },
                               onDelete: { model.removeAnnotation(note) })
                .padding(.vertical, 2)
            Divider()
        }
    }

    @ViewBuilder
    private func content(_ diff: RenderedDiff, change: FileChange) -> some View {
        if diff.isBinary {
            BinaryPreview(root: model.root, change: change)
                .id(model.imageRevision)
        } else if diff.unified.isEmpty && !model.isRepository {
            ContentUnavailableView("Empty File", systemImage: "doc")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if diff.unified.isEmpty {
            ContentUnavailableView("No Content Changes", systemImage: "doc",
                                   description: Text(Self.summary(diff.notes, change: change)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let nsFont = FontPrefs.diffFont(family: family, size: size)
            let column = FontPrefs.digitWidth(nsFont)
            let gutter = LineNumber.gutter(maxLine: diff.maxLineNumber, digitWidth: column, visible: showLineNumbers)
            let markdownGutter = markdownColumn.gutter(gutter)
            let font = Font(nsFont as CTFont)
            // A Markdown file shown rendered: its blocks instead of its lines.
            let markdown = diff.markdown
            // Whole documents have one line-number column and no sides.
            let layout: DiffMode = change.isUnchanged ? .unified : mode

            // Without wrapping: stacked content is as wide as the longest line and scrolls sideways;
            // side-by-side keeps both halves on screen and cuts long lines off with "…".
            // (Rendered Markdown always wraps.)
            let lineMode: DiffLineMode = wrapLines || markdown != nil ? .wrap : (layout == .split ? .truncate : .scroll)
            let codeWidth = CGFloat(diff.maxColumns) * column + 16
            // Blame column: only for files that exist at HEAD (it stays empty until blame loads).
            let blameWidth: CGFloat? = model.isRepository && showBlame && change.hasBase && markdown == nil ? (size * 15).rounded() : nil
            let blame = model.blameRows.flatMap { $0.changeID == change.id ? $0 : nil }
            let contentWidth = (blameWidth ?? 0) + gutter * (change.isUnchanged ? 1 : 2) + 16 + column + codeWidth

            GeometryReader { viewport in
            let scrollsSideways = lineMode == .scroll
            ScrollViewReader { swiftUI in
                let proxy = PageReader(swiftUI: swiftUI, canvas: coreText ? canvas : nil)
                Group {
                    if coreText {
                        PageViewport { _ in
                            CoreTextPage(model: model, find: model.find, files: [CommitFile(change: change, diff: diff)],
                                         commit: nil, collapsed: [], contextLines: contextLines, reader: canvas,
                                         font: nsFont, lineHeight: lineHeight, gutter: gutter,
                                         markdownGutter: markdownGutter, theme: theme,
                                         wrap: wrapLines, limit: markdownColumn.limit, layout: layout,
                                         blameWidth: blameWidth, blame: blame.map { [change.id: $0] } ?? [:],
                                         opensCommit: showsFileList)
                                .modifier(MarkdownSettings())
                        }
                    } else {
                        ScrollView(scrollsSideways ? [.vertical, .horizontal] : .vertical) {
                            DocumentRows(count: diff.unified.count) {
                                if !diff.notes.isEmpty, markdown == nil {
                                    Text(diff.notes.joined(separator: "\n"))
                                        .foregroundStyle(.secondary)
                                        .padding(8)
                                }
                                if let markdown {
                                    switch layout {
                                    case .unified:
                                        ForEach(model.markdownItems(markdown, path: change.path, context: contextLines)) {
                                            switch $0 {
                                            case .row(let row):
                                                MarkdownRowView(model: model, path: change.path, row: row, gutter: markdownGutter)
                                            case .fold(let fold):
                                                MarkdownFoldView(model: model, path: change.path, fold: fold, gutter: markdownGutter,
                                                                 document: markdown, layout: layout)
                                            }
                                        }
                                    case .split:
                                        ForEach(model.markdownSplitItems(markdown, path: change.path, context: contextLines)) {
                                            switch $0 {
                                            case .row(let row):
                                                MarkdownSplitRowView(model: model, path: change.path, row: row, gutter: markdownGutter)
                                            case .fold(let fold):
                                                MarkdownFoldView(model: model, path: change.path, fold: fold, gutter: markdownGutter,
                                                                 document: markdown, layout: layout)
                                            }
                                        }
                                    }
                                } else {
                                    switch layout {
                                    case .unified:
                                        ForEach(diff.unified) {
                                            UnifiedRowView(model: model, path: change.path, row: $0, gutter: gutter,
                                                           singleNumber: change.isUnchanged, blame: blame?.unified[$0.id])
                                        }
                                    case .split:
                                        ForEach(diff.split) {
                                            SplitRowView(model: model, path: change.path, row: $0, gutter: gutter,
                                                         blame: blame?.split[$0.id])
                                        }
                                    }
                                }
                            }
                            .coordinateSpace(.named(DiffLines.space))
                            .diffRowsStyle(font: font, size: size, lineHeight: lineHeight, column: column,
                                           theme: theme, lineMode: lineMode)
                            .environment(\.diffBlameWidth, blameWidth)
                            .environment(\.diffBlameOpensCommit, showsFileList)
                            .markdownLayout(in: viewport.size.width, gutter: markdownGutter, layout: layout,
                                            blame: nil, limit: markdownColumn.limit)
                            .modifier(DiffContent(lineWidth: scrollsSideways ? contentWidth : nil,
                                                  viewportWidth: viewport.size.width))
                        }
                        .defaultScrollAnchor(.topLeading)
                    }
                }
                .background { UnmarkOnEscape(model: model) }
                // Reset scroll on file/mode/wrap change, and between rendered Markdown and source.
                .id("\(change.id)|\(layout.rawValue)|\(wrapLines)|\(markdown != nil)")
                .background(codeBackground)
                .onAppear {
                    scrollIfRequested(proxy, diff: diff, path: change.path, layout: layout)
                    landOnPendingChange(proxy, diff: diff, change: change, layout: layout)
                }
                .onChange(of: model.scrollRequest) {
                    scrollIfRequested(proxy, diff: diff, path: change.path, layout: layout)
                }
                .onChange(of: model.changeJump) {
                    jump(proxy, diff: diff, change: change, layout: layout)
                }
                .onChange(of: model.unfoldedMarkdown) {
                    model.keepRowInPlace { proxy.scrollTo($0.row, anchor: $0.anchor) }
                }
                .onFindReveal(model.find) { match in
                    guard match.slot.file == change.path else { return }
                    // A match in folded-away text of a rendered Markdown file: unfold it.
                    if let markdown {
                        model.unfoldMarkdown(row: match.slot.row, of: markdown, path: change.path, layout: layout,
                                             context: contextLines)
                    }
                    // Unwrapped lines scroll sideways too, as far as the match is along the line.
                    let x = scrollsSideways ? match.fraction(of: diff.maxColumns) : 0
                    DispatchQueue.main.async {
                        withAnimation { proxy.scrollTo(match.slot.row, anchor: UnitPoint(x: x, y: 0.3)) }
                    }
                }
            }
            }
        }
    }

    // MARK: Change navigation

    /// Rows where a run of changed lines starts, in the current layout.
    static func changeStarts(_ diff: RenderedDiff, layout: DiffMode) -> [Int] {
        if let markdown = diff.markdown { return markdown.changeStarts(layout: layout) }
        var starts: [Int] = []
        var inChange = false
        switch layout {
        case .unified:
            for row in diff.unified {
                let changed = row.header == nil && row.kind != .context
                if changed && !inChange { starts.append(row.id) }
                inChange = changed
            }
        case .split:
            for row in diff.split {
                let changed = row.header == nil
                    && !(row.left?.kind == .context && row.right?.kind == .context)
                if changed && !inChange { starts.append(row.id) }
                inChange = changed
            }
        }
        return starts
    }

    private func scroll(_ proxy: PageReader, to rowID: Int) {
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(rowID, anchor: UnitPoint(x: 0, y: 0.2)) }
        }
    }

    /// ⌥⌘↓/↑: the next/previous run of changes; past the last/first one, the adjacent file.
    private func jump(_ proxy: PageReader, diff: RenderedDiff, change: FileChange, layout: DiffMode) {
        guard let request = model.changeJump else { return }
        model.changeJump = nil
        let starts = Self.changeStarts(diff, layout: layout)
        let current = changeCursor.value?.file == change.id ? changeCursor.value?.index : nil
        let index = request.forward ? (current.map { $0 + 1 } ?? 0) : (current ?? starts.count) - 1
        guard starts.indices.contains(index) else {
            if showsFileList { model.selectAdjacentFile(forward: request.forward,
                                                        landOn: request.forward ? .first : .last) }
            else { NSSound.beep() }
            return
        }
        changeCursor.value = (change.id, index)
        scroll(proxy, to: starts[index])
    }

    /// After moving to another file: land on its first (or last) change.
    private func landOnPendingChange(_ proxy: PageReader, diff: RenderedDiff, change: FileChange, layout: DiffMode) {
        guard let anchor = model.pendingChangeAnchor else { return }
        model.pendingChangeAnchor = nil
        let starts = Self.changeStarts(diff, layout: layout)
        guard let index = anchor == .first ? starts.indices.first : starts.indices.last else { return }
        changeCursor.value = (change.id, index)
        scroll(proxy, to: starts[index])
    }

    /// Plain-language description of a change that has no content diff (rename, mode change, empty file).
    static func summary(_ notes: [String], change: FileChange) -> String {
        func value(_ prefix: String) -> String? {
            notes.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }
        }
        var lines: [String] = []
        if let old = change.oldPath {
            lines.append(change.status == "C" ? "Copied from \(old) without changes." : "Renamed from \(old) without changes.")
        }
        if let from = value("old mode"), let to = value("new mode") {
            lines.append("File mode changed from \(from) to \(to).")
        }
        if value("new file mode") != nil { lines.append("Empty file added.") }
        if value("deleted file mode") != nil { lines.append("Empty file deleted.") }
        return lines.isEmpty ? "The diff is empty." : lines.joined(separator: "\n")
    }

    /// Jump to an annotated line when one is picked in the annotations pane.
    private func scrollIfRequested(_ proxy: PageReader, diff: RenderedDiff, path: String, layout: DiffMode) {
        guard let req = model.scrollRequest, req.path == path else { return }
        guard req.key != nil else { model.scrollRequest = nil; return }   // file note: no line
        let rowID: Int?
        if let markdown = diff.markdown, let key = req.key {
            rowID = markdown.rowID(showing: key, layout: layout)
        } else {
            rowID = switch layout {
            case .unified: diff.unified.first { $0.key == req.key }?.id
            case .split: diff.split.first { $0.left?.key == req.key || $0.right?.key == req.key }?.id
            }
        }
        model.scrollRequest = nil
        guard let rowID else { return }
        DispatchQueue.main.async {
            // A leading anchor: `.center` would also scroll unwrapped lines sideways, to their middle.
            withAnimation { proxy.scrollTo(rowID, anchor: .leading) }
        }
    }
}

// MARK: - Rows

/// Align the note editor with the start of the widest line number.
let lineNumberInset: CGFloat = 12

/// The break between two sections of a diff: a gap, then a band with "⋯" under the line
/// numbers and the enclosing function lined up with the code.
private struct HunkHeaderView: View {
    let hunk: HunkInfo
    /// Width of the line-number columns and of the +/− marker column in front of the code.
    let numbersWidth: CGFloat
    let markerWidth: CGFloat
    @Environment(\.diffColumnWidth) private var columnWidth
    @Environment(\.diffBlameWidth) private var blameWidth
    @Environment(\.diffLinePadding) private var linePadding
    @AppStorage(FontPrefs.diffSize) private var size = FontPrefs.defaultDiffSize

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(.secondary)
                // With numbers hidden the ellipsis takes the marker's place.
                .padding(.trailing, numbersWidth > 0 ? markerWidth + 4 : 0)
                .frame(width: numbersWidth + markerWidth, alignment: numbersWidth > 0 ? .trailing : .center)
                .padding(.leading, blameWidth ?? 0)
            Text(hunk.context)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, columnWidth)
                .padding(.trailing, 10)
        }
        .padding(.vertical, 3 + linePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DiffStyle.hunkBG)
        .overlay(alignment: .top) { Rectangle().fill(DiffStyle.hunkEdge).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(DiffStyle.hunkEdge).frame(height: 1) }
        // Breathing room between sections (none above the first one).
        .padding(.top, hunk.isFirst ? 0 : 14)
    }
}

private struct DiffLinePaddingKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct DiffColumnWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 8
}

private struct DiffLineNumberColorKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

/// Measure short documents in full. LazyVStack estimates the height of offscreen
/// rows, which can move the bottom of a patch as its taller headers leave the screen.
struct DocumentRows<Content: View>: View {
    let count: Int
    var limit = 128
    @ViewBuilder let content: () -> Content

    var body: some View {
        if count <= limit {
            VStack(alignment: .leading, spacing: 0, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: 0, content: content)
        }
    }
}

/// How long diff lines are shown.
enum DiffLineMode {
    case wrap       // wrap onto following lines
    case scroll     // one line, the view scrolls sideways
    case truncate   // one line, cut off with "…" (side by side without wrapping)
}

/// AppKit can extend the scroll view behind the sidebar. Start with the detail
/// column's width and subtract only space occupied by a non-overlay scrollbar.
struct DiffContent: ViewModifier {
    let lineWidth: CGFloat?
    let viewportWidth: CGFloat
    @State private var scrollerWidth: CGFloat = 0

    func body(content: Content) -> some View {
        let visibleWidth = max(0, viewportWidth - scrollerWidth)
        // A two-axis scroll view lets code run under the overlay scroller.
        // Keep the editor controls clear of it without narrowing the document.
        let overlay = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        let editorWidth = max(0, viewportWidth - max(scrollerWidth, overlay))
        content
            .environment(\.diffViewportWidth, lineWidth == nil ? nil : visibleWidth)
            .environment(\.diffEditorWidth, lineWidth == nil ? nil : editorWidth)
            .frame(width: lineWidth.map { max($0, visibleWidth) }, alignment: .topLeading)
            .padding(.bottom, overlay)
            .background {
                if lineWidth != nil { ScrollerWidth(width: $scrollerWidth) }
            }
    }
}

extension EnvironmentValues {
    @Entry var diffViewportWidth: CGFloat? = nil
    @Entry var diffEditorWidth: CGFloat? = nil
}

private struct ScrollerWidth: NSViewRepresentable {
    @Binding var width: CGFloat

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.report = { width = $0 }
        return view
    }

    func updateNSView(_ nsView: Observer, context: Context) {}

    final class Observer: NSView {
        var report: ((CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(measure),
                                                   name: NSView.frameDidChangeNotification, object: clip)
            measure()
        }

        @objc private func measure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = enclosingScrollView else { return }
                report?(scroll.bounds.width - scroll.contentSize.width)
            }
        }
    }
}

private struct DiffBlameWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct DiffBlameOpensCommitKey: EnvironmentKey {
    static let defaultValue = true
}

private struct DiffAnnotatableKey: EnvironmentKey {
    static let defaultValue = true
}

private struct DiffLineModeKey: EnvironmentKey {
    static let defaultValue = DiffLineMode.wrap
}

private struct DiffColumnGuideKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

/// Reads the column guide setting once for all rows of a diff.
private struct ColumnGuideSetting: ViewModifier {
    @AppStorage(FontPrefs.columnGuide) private var column = FontPrefs.defaultColumnGuide

    func body(content: Content) -> some View {
        content.environment(\.diffColumnGuide, column > 0 ? column : nil)
    }
}

/// The column guide behind a line of code: a vertical hairline after the guide's column, running
/// through the line's vertical padding so that it continues from line to line. Left out where
/// the code is narrower than that (one half of side by side), so it doesn't cross into the
/// other half.
private struct ColumnGuideLine: View {
    @Environment(\.diffColumnGuide) private var guide
    @Environment(\.diffColumnWidth) private var columnWidth
    @Environment(\.diffLinePadding) private var linePadding
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let guide {
            // The code starts one column in (its leading padding). One pixel wide, on a pixel.
            let x = (columnWidth * CGFloat(guide + 1) * displayScale).rounded() / displayScale
            ColumnGuideShape(x: x, width: 1 / displayScale)
                .fill(.quaternary)
                .padding(.vertical, -linePadding)
                .allowsHitTesting(false)
        }
    }
}

private struct ColumnGuideShape: Shape {
    let x: CGFloat
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        guard x + width <= rect.width else { return Path() }
        return Path(CGRect(x: rect.minX + x, y: rect.minY, width: width, height: rect.height))
    }
}

extension View {
    /// Font, line height, theme colors and line mode for diff rows.
    func diffRowsStyle(font: Font, size: Double, lineHeight: Double, column: CGFloat,
                       theme: SyntaxTheme, lineMode: DiffLineMode) -> some View {
        self.font(font)
            // Line height: extra space split above/below each row, and between wrapped lines.
            .lineSpacing((lineHeight - 1) * size)
            .environment(\.diffLinePadding, (lineHeight - 1) * size / 2)
            .environment(\.diffColumnWidth, column)
            .environment(\.diffLineNumberColor, theme.lineNumber.map { Color(nsColor: $0) })
            .foregroundStyle(theme.text.map { Color(nsColor: $0) } ?? Color.primary)
            .environment(\.diffLineMode, lineMode)
            .modifier(ColumnGuideSetting())
    }

    /// Applies the current line mode to a line of diff text.
    func diffLine(_ mode: DiffLineMode) -> some View {
        lineLimit(mode == .wrap ? nil : 1)
            .truncationMode(.tail)
            .fixedSize(horizontal: mode == .scroll, vertical: false)
    }
}

extension EnvironmentValues {
    /// Width of one character column of the diff font: the gap between the +/− marker and the code.
    var diffColumnWidth: CGFloat {
        get { self[DiffColumnWidthKey.self] }
        set { self[DiffColumnWidthKey.self] = newValue }
    }

    /// Vertical padding above and below each diff line (from the line height setting).
    var diffLinePadding: CGFloat {
        get { self[DiffLinePaddingKey.self] }
        set { self[DiffLinePaddingKey.self] = newValue }
    }

    /// Width of the blame column at the left of each line; nil when it isn't shown.
    var diffBlameWidth: CGFloat? {
        get { self[DiffBlameWidthKey.self] }
        set { self[DiffBlameWidthKey.self] = newValue }
    }

    /// Whether clicking a name in the blame column shows its commit (not in a file's own window,
    /// which has no History tab).
    var diffBlameOpensCommit: Bool {
        get { self[DiffBlameOpensCommitKey.self] }
        set { self[DiffBlameOpensCommitKey.self] = newValue }
    }

    /// False for commits in the history: lines can't be marked or annotated, and the working
    /// tree's notes aren't shown on them.
    var diffAnnotatable: Bool {
        get { self[DiffAnnotatableKey.self] }
        set { self[DiffAnnotatableKey.self] = newValue }
    }

    /// The column after which the column guide is drawn; nil when it isn't shown.
    var diffColumnGuide: Int? {
        get { self[DiffColumnGuideKey.self] }
        set { self[DiffColumnGuideKey.self] = newValue }
    }

    /// How long diff lines are shown (wrap / scroll sideways / truncate).
    var diffLineMode: DiffLineMode {
        get { self[DiffLineModeKey.self] }
        set { self[DiffLineModeKey.self] = newValue }
    }

    /// Line number color from the syntax theme (nil = system tertiary).
    var diffLineNumberColor: Color? {
        get { self[DiffLineNumberColorKey.self] }
        set { self[DiffLineNumberColorKey.self] = newValue }
    }
}

/// A changed line's background: stronger tint behind the line numbers and marker, lighter
/// behind the code.
struct GutterBackground: View {
    let kind: RowKind
    let width: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            DiffStyle.gutterBackground(kind).frame(width: width)
            DiffStyle.background(kind)
        }
    }
}

struct LineNumber: View {
    /// Total column width, including both insets. Zero removes the column entirely.
    static func gutter(maxLine: Int, digitWidth: CGFloat, visible: Bool) -> CGFloat {
        guard visible else { return 0 }
        return CGFloat(max(String(maxLine).count, 2)) * digitWidth + lineNumberInset + 4
    }

    let number: Int?
    let width: CGFloat
    /// Overrides the theme's line-number color (on a changed line's tinted gutter).
    var tint: Color? = nil
    @Environment(\.diffLineNumberColor) private var color
    var body: some View {
        if width > 0 {
            Text(number.map(String.init) ?? "")
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tertiary))
                .padding(.trailing, 4)
                .frame(width: width, alignment: .trailing)
        }
    }
}

/// Click marks a line, dragging marks several, double-click (or right-click → Annotate) opens
/// the annotation editor for the marked lines.
struct AnnotatableLine: ViewModifier {
    @ObservedObject var model: RepoModel
    let target: LineTarget
    let text: AttributedString
    @StateObject private var hovered = Box(false)
    @StateObject private var pressed = Box(false)
    @Environment(\.diffAnnotatable) private var annotatable

    @ViewBuilder
    func body(content: Content) -> some View {
        if annotatable { annotatableBody(content) } else { content }
    }

    private func annotatableBody(_ content: Content) -> some View {
        let marked = model.isMarked(target)
        return content
            .overlay(Color.accentColor.opacity(marked ? 0.2 : 0).allowsHitTesting(false))
            // Marked lines: a solid bar down the left edge.
            .overlay(alignment: .leading) {
                if marked { Rectangle().fill(Color.accentColor).frame(width: 5).allowsHitTesting(false) }
            }
            .overlay(Color.primary.opacity(hovered.value ? 0.06 : 0).allowsHitTesting(false))
            .onHover { hovered.value = $0 }
            .contentShape(Rectangle())
            // Remember where the line is, to find the line under the pointer while dragging.
            .onGeometryChange(for: LineFrame.self) {
                LineFrame(frame: $0.frame(in: .named(DiffLines.space)), target: target)
            } action: {
                model.lineFrames[LineSlot(path: target.path, rowID: target.rowID, column: target.column)] = $0
            }
            .onDisappear { model.lineFrames[LineSlot(path: target.path, rowID: target.rowID, column: target.column)] = nil }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(DiffLines.space))
                    .onChanged { drag in
                        if !pressed.value {
                            pressed.value = true
                            model.lineMouseDown(target)
                        } else if abs(drag.translation.height) > 2 || abs(drag.translation.width) > 2 {
                            model.lineDragged(to: drag.location)
                        }
                    }
                    .onEnded { _ in pressed.value = false }
            )
            .contextMenu {
                let annotating = marked ? (model.markedTarget ?? target) : target
                Button(model.annotation(at: annotating.anchor) == nil
                       ? "Add Annotation…" : "Edit Annotation…") { model.annotate(at: target) }
                if marked, model.markedTarget?.endLine != nil {
                    Button("Copy Lines") { model.copyMarkedCode() }
                } else {
                    Button("Copy Line") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(text.characters), forType: .string)
                    }
                }
            }
    }
}

/// The diff's content coordinate space (line frames and drag locations).
enum DiffLines {
    static let space = "diffLines"
}

/// Shades every line of a blame run (lines from the same commit) while any of its blame cells
/// is hovered — the same shade as hovering a line.
private struct BlameRunHighlight: ViewModifier {
    @ObservedObject var hover: BlameHover
    let run: BlameRun?

    func body(content: Content) -> some View {
        content.overlay(Color.primary.opacity(run != nil && hover.run == run ? 0.06 : 0)
            .allowsHitTesting(false))
    }
}

/// Orange bar at the left edge of a line that belongs to a range note.
struct RangeMarker: View {
    let visible: Bool
    var body: some View {
        if visible { Rectangle().fill(Color.orange).frame(width: 3) }
    }
}

/// The blame column's tint and the divider on its right.
private struct BlameColumnGround: View {
    var body: some View {
        Color.secondary.opacity(0.05)
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            }
    }
}

extension View {
    /// Places a line's notes (or the note editor) next to the blame column, continuing the
    /// column alongside them so it isn't interrupted.
    @ViewBuilder
    func besideBlameColumn(_ width: CGFloat?) -> some View {
        if let width {
            transformEnvironment(\.diffEditorWidth) { limit in
                limit = limit.map { max(0, $0 - width) }
            }
                .padding(.leading, width)
                .background(alignment: .leading) { BlameColumnGround().frame(width: width) }
        } else {
            self
        }
    }
}

/// The blame column of one line: author and age at the first line of each run of lines from
/// the same commit. Click to see the commit on the History tab.
private struct BlameCellView: View {
    @ObservedObject var model: RepoModel
    let cell: BlameCell?
    let width: CGFloat
    @Environment(\.diffLinePadding) private var linePadding
    @Environment(\.diffBlameOpensCommit) private var opensCommit
    @AppStorage(FontPrefs.diffSize) private var size = FontPrefs.defaultDiffSize

    var body: some View {
        HStack(spacing: 6) {
            if let cell, cell.startsRun {
                Text(cell.line.author)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(cell.line.date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: size * 0.9))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, linePadding)
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BlameColumnGround())
        .overlay(alignment: .top) {
            if cell?.followsRun == true { Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1) }
        }
        .contentShape(Rectangle())
        .onHover { model.blameHover.hover(cell?.run, inside: $0) }
        .onTapGesture { if opensCommit, let cell { model.showCommit(cell.line.commit) } }
        .help(cell.map { blame in
            "\(blame.line.summary)\n\(blame.line.author), "
                + "\(blame.line.date.formatted(date: .long, time: .shortened)) · \(blame.line.commit.prefix(10))"
                + (opensCommit ? "\nClick to show the commit" : "")
        } ?? "")
    }
}

struct UnifiedRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffLinePadding) private var linePadding
    @Environment(\.diffColumnWidth) private var columnWidth
    @Environment(\.diffLineMode) private var lineMode
    @Environment(\.diffBlameWidth) private var blameWidth
    let path: String
    let row: UnifiedRow
    let gutter: CGFloat
    /// One line-number column (file shown without a diff) instead of old + new.
    var singleNumber = false
    /// Who last changed the line (blame column), if shown.
    var blame: BlameCell? = nil

    var body: some View {
        if let hunk = row.hunk {
            HunkHeaderView(hunk: hunk, numbersWidth: gutter * (singleNumber ? 1 : 2), markerWidth: 16)
        } else if let key = row.key {
            let target = LineTarget(path: path, key: key, rowID: row.id, column: 0)
            VStack(spacing: 0) {
                let numberTint = DiffStyle.gutterText(row.kind)
                HStack(spacing: 0) {
                    if let blameWidth { BlameCellView(model: model, cell: blame, width: blameWidth) }
                    HStack(alignment: .top, spacing: 0) {
                        if !singleNumber { LineNumber(number: row.oldNo, width: gutter, tint: numberTint) }
                        LineNumber(number: singleNumber ? key.line : row.newNo, width: gutter, tint: numberTint)
                        Text(DiffStyle.marker(row.kind))
                            .foregroundStyle(numberTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                            .frame(width: 16)
                        FindableText(find: model.find, text: row.text,
                                     slot: FindSlot(file: path, row: row.id, column: 0))
                            .fontWeight(row.isFileHeader ? .semibold : nil)
                            .opacity(row.header == nil || row.isFileHeader ? 1 : 0.75)
                            .diffLine(lineMode)
                            .padding(.leading, columnWidth)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { ColumnGuideLine() }
                    }
                    .padding(.vertical, linePadding + (row.header == nil ? 0 : (row.isFileHeader ? 4 : 2)))
                    .background(row.headerBackground)
                    .background(GutterBackground(kind: row.kind,
                                                 width: gutter * (singleNumber ? 1 : 2) + 16))
                    .overlay(alignment: .leading) {
                        RangeMarker(visible: annotatable && model.isInRange(path: path, key: key))
                    }
                    .modifier(AnnotatableLine(model: model, target: target, text: row.text))
                }
                .fixedSize(horizontal: false, vertical: true) // the blame cell takes the line's height
                .modifier(BlameRunHighlight(hover: model.blameHover, run: blame?.run))

                let indent = gutter * (singleNumber ? 1 : 2) + 16 + columnWidth
                ForEach(annotatable ? model.noteItems(path: path, key: key) : []) { item in
                    Group {
                        switch item {
                        case .editor:
                            InlineAnnotationEditor(model: model, indent: lineNumberInset)
                        case .note(let note):
                            AnnotationNoteView(annotation: note, indent: indent,
                                               onEdit: { model.beginEditing(note.anchor) },
                                               onDelete: { model.removeAnnotation(note) })
                        }
                    }
                    .besideBlameColumn(blameWidth)
                }
            }
        }
    }
}

struct SplitRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffColumnWidth) private var columnWidth
    @Environment(\.diffBlameWidth) private var blameWidth
    let path: String
    let row: SplitRow
    let gutter: CGFloat
    /// Who last changed the left (HEAD) line, if the blame column is shown.
    var blame: BlameCell? = nil

    var body: some View {
        if let hunk = row.hunk {
            HunkHeaderView(hunk: hunk, numbersWidth: gutter, markerWidth: 14)
        } else if row.header == nil {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if let blameWidth { BlameCellView(model: model, cell: blame, width: blameWidth) }
                    SideCellView(model: model, path: path, rowID: row.id, column: 1, cell: row.left, gutter: gutter)
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1)
                    SideCellView(model: model, path: path, rowID: row.id, column: 2, cell: row.right, gutter: gutter)
                }
                .fixedSize(horizontal: false, vertical: true) // both halves take the taller height
                .modifier(BlameRunHighlight(hover: model.blameHover, run: blame?.run))

                if annotatable { notes.besideBlameColumn(blameWidth) }
            }
        }
    }

    private var notes: some View {
        SplitNotes(model: model, indent: gutter + 14 + columnWidth,
                   left: row.left.map { model.noteItems(path: path, key: $0.key) } ?? [],
                   right: row.right.map { model.noteItems(path: path, key: $0.key) } ?? [])
    }
}

/// Keep notes and editors under their own half. A shared context line spans both.
struct SplitNotes: View {
    let model: RepoModel
    let indent: CGFloat
    let left: [NoteItem]
    let right: [NoteItem]

    var body: some View {
        if !left.isEmpty, left == right {
            VStack(spacing: 0) { ForEach(left) { item($0) } }
        } else if !left.isEmpty || !right.isEmpty {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) { ForEach(left) { item($0) } }
                    .frame(maxWidth: .infinity)
                VStack(spacing: 0) { ForEach(right) { item($0) } }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func item(_ item: NoteItem) -> some View {
        switch item {
        case .editor:
            InlineAnnotationEditor(model: model, indent: lineNumberInset)
        case .note(let a):
            AnnotationNoteView(annotation: a, indent: indent,
                               onEdit: { model.beginEditing(a.anchor) },
                               onDelete: { model.removeAnnotation(a) })
        }
    }
}

private struct SideCellView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffLinePadding) private var linePadding
    @Environment(\.diffColumnWidth) private var columnWidth
    @Environment(\.diffLineMode) private var lineMode
    let path: String
    let rowID: Int
    let column: Int
    let cell: SideCell?
    let gutter: CGFloat

    var body: some View {
        if let cell {
            let numberTint = DiffStyle.gutterText(cell.kind)
            HStack(alignment: .top, spacing: 0) {
                LineNumber(number: cell.number, width: gutter, tint: numberTint)
                Text(DiffStyle.marker(cell.kind))
                    .foregroundStyle(numberTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                    .frame(width: 14)
                FindableText(find: model.find, text: cell.text,
                             slot: .side(column, of: rowID, in: path, unchanged: cell.kind == .context))
                    .diffLine(lineMode)
                    .padding(.leading, columnWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { ColumnGuideLine() }
            }
            .padding(.vertical, linePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(GutterBackground(kind: cell.kind, width: gutter + 14))
            .overlay(alignment: .leading) {
                RangeMarker(visible: annotatable && model.isInRange(path: path, key: cell.key))
            }
            .modifier(AnnotatableLine(
                model: model,
                target: LineTarget(path: path, key: cell.key, rowID: rowID, column: column),
                text: cell.text))
        } else {
            DiffStyle.fillerBG
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
