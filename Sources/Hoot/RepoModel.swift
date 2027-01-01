import AppKit
import Combine
import SwiftUI

/// A "next/previous change" request (each request is distinct, so repeats trigger again).
struct ChangeJump: Equatable {
    enum Anchor { case first, last }
    let forward: Bool
    let nonce = UUID()
}

/// What the sidebar lists: changed files, all files, or the commit history.
enum SidebarTab: String, CaseIterable {
    case changes, files, history

    var title: String {
        switch self {
        case .changes: "Changes"
        case .files: "Files"
        case .history: "History"
        }
    }

    /// New windows start on the last tab picked.
    static var initial: SidebarTab {
        UserDefaults.standard.string(forKey: "sidebarTab").flatMap(SidebarTab.init(rawValue:)) ?? .changes
    }
}

/// One file of a commit, rendered for display.
struct CommitFile: Identifiable {
    let change: FileChange
    let diff: RenderedDiff
    var id: String { change.id }
}

extension Array where Element == CommitFile {
    /// Rendered Markdown wraps even when code doesn't. Hidden rows need no scrolling.
    func longestCodeLine(excluding collapsed: Set<String>) -> Int {
        reduce(0) { longest, file in
            guard file.diff.markdown == nil, !collapsed.contains(file.id) else { return longest }
            return Swift.max(longest, file.diff.maxColumns)
        }
    }
}

/// A commit shown in the diff area: its message and every file it changed.
struct RenderedCommit {
    let hash: String
    let parents: [String]
    let author: String
    let email: String
    let date: Date
    let subject: String
    let body: String
    let files: [CommitFile]
}

/// Owns the open target, selection and rendered pages of one window.
///
/// Each asynchronous loader checks its generation before publishing. A selection
/// or appearance change can start a newer job while the old one is still reading Git.
@MainActor
final class RepoModel: ObservableObject {
    private let annotationLibrary: AnnotationLibrary

    init(annotationLibrary: AnnotationLibrary? = nil) {
        self.annotationLibrary = annotationLibrary ?? .shared
    }

    @Published private(set) var target: OpenTarget?
    var isRepository: Bool { target?.isRepository == true }
    /// Base for relative file names and Markdown images. A direct file has its own annotation
    /// store and recent item, even if its parent is an open repository.
    var root: URL? {
        guard let target else { return nil }
        return target.isFile ? target.url.deletingLastPathComponent() : target.url
    }
    @Published var sidebarVisibility: NavigationSplitViewVisibility = .all
    @Published private(set) var folderTree: [FileTreeNode]?
    private var expandedFolders = Set<String>()
    @Published private(set) var documentError: String?
    @Published private(set) var imageRevision: Date?

    @Published private(set) var branch = ""
    /// The repository's working trees (`git worktree`), the main one first; the worktree menu
    /// switches between them.
    @Published private(set) var worktrees: [Worktree] = []
    @Published private(set) var changes: [FileChange] = []
    /// Unchanged files are loaded on demand for the Files tab.
    @Published private(set) var unchanged: [FileChange] = []
    @Published private(set) var rendered: RenderedDiff? {
        didSet { updateBlameRows() }
    }
    /// Blame of the shown file's HEAD version (while "Show Blame" is on).
    private var blame: FileBlame? {
        didSet { updateBlameRows() }
    }
    /// The blame column's content for the shown diff, by row.
    @Published private(set) var blameRows: BlameRows?
    let blameHover = BlameHover()
    private var blameCache: [String: [Int: BlameLine]] = [:]
    private var blameGeneration = 0
    @Published var error: String?
    /// The note (line, range or file) whose inline editor is open; one at a time.
    @Published var editing: EditSession?
    /// The open editor's text.
    let editorDraft = EditorDraft()
    /// Find in the diff area (⌘F).
    let find = FindState()
    /// Lines marked by clicking or dragging (to annotate together or copy).
    @Published var mark: LineMark?
    /// Source lines revealed by unfolding Markdown, by file (a commit's file by commit and path).
    @Published var unfoldedMarkdown: [String: IndexSet] = [:]
    /// The row a diff view scrolls to once `unfoldedMarkdown` has changed (see `unfoldAll`).
    var rowToKeep: MarkdownRowPlace?
    /// Frames of the line rows currently on screen, for finding the line under a drag.
    var lineFrames: [LineSlot: LineFrame] = [:]
    /// Mouse-down on a line: where a drag started, and when (for double-click detection).
    var lineDown: (target: LineTarget, time: Date)?
    @Published var scrollRequest: ScrollRequest?
    /// Keyboard navigation between changes (⌥⌘↓/↑); handled by the diff view.
    @Published var changeJump: ChangeJump?
    /// Where to land when navigation moves on to another file (first or last change).
    var pendingChangeAnchor: ChangeJump.Anchor?
    /// Briefly true after copying annotations (drives the "Copied" button state).
    @Published var justCopied = false
    var copiedResetTask: Task<Void, Never>?
    /// Annotations, shared by all windows of this repository (see `AnnotationStore`).
    var annotations: [Annotation] {
        get { annotationStore?.annotations ?? [] }
        set {
            do { try annotationStore?.replace(with: newValue) }
            catch { annotationError = "Couldn’t save annotations to disk. \(error.localizedDescription)" }
        }
    }
    @Published var annotationError: String?
    private(set) var annotationStore: AnnotationStore?
    private var annotationSubscription: AnyCancellable?
    /// The file shown in the diff area (main window: the active tab).
    @Published var selection: String? {
        didSet {
            guard oldValue != selection else { return }
            // An editor left open in the file shown before is saved, like by a click elsewhere.
            if let open = editing?.note, open.path != selection { saveEditing() }
            mark = nil
            if let selection, folderTree != nil { revealFolders(for: selection) }
            if !installingPage { loadDiff() }
            noteLocationChange()
        }
    }

    private var didInitialSelection = false
    /// The file the Changes and the Files tab each showed last. The tabs are independent: each
    /// has a file of its own, and nothing carries over from one to the other.
    private var tabSelection: [SidebarTab: String] = [:]
    /// A separate preview scopes annotations to one file even with the sidebar visible.
    private(set) var isFileWindow = false
    var hasAnnotationsPane: Bool { target != nil && sidebarTab != .history }

    /// An Option-click window shares its store with the sidebar, but can only reveal its own notes.
    var paneAnnotations: [Annotation] {
        guard isFileWindow, target?.isFile == false else { return annotations }
        return annotations.filter { $0.path == selection }
    }

    /// The Changes tab shows one of the changes: when the shown file stops being one (reverted,
    /// committed), the first change is shown instead, so the shown file is always the selected
    /// row. A file's own window keeps its file.
    private func keepToChanges() {
        guard sidebarTab == .changes, !isFileWindow, let selection,
              !changes.contains(where: { $0.path == selection }) else { return }
        self.selection = changes.first?.id
    }

    // MARK: Sidebar tabs and history

    /// Changes, Files (every file, unchanged ones too) or History.
    @Published var sidebarTab = SidebarTab.initial {
        didSet {
            guard isRepository, oldValue != sidebarTab else { return }
            UserDefaults.standard.set(sidebarTab.rawValue, forKey: "sidebarTab")
            mark = nil
            // Each file tab shows its own file again; Changes starts with the first change,
            // Files with none.
            if oldValue != .history { tabSelection[oldValue] = selection }
            if sidebarTab != .history {
                selection = tabSelection[sidebarTab] ?? (sidebarTab == .changes ? changes.first?.id : nil)
                keepToChanges()
            }
            // Unchanged files are only kept up to date on the Files tab.
            if oldValue == .files || sidebarTab == .files { Task { await refresh() } }
            noteLocationChange()
        }
    }
    /// The newest commits, loaded once the History tab is first shown.
    @Published private(set) var commits: [Commit] = []
    @Published private(set) var historyLoaded = false
    nonisolated private static let initialHistoryLimit = 500
    private var historyLimit = RepoModel.initialHistoryLimit
    var historyHasMore: Bool { commits.count >= historyLimit }
    /// The commit shown in the diff area on the History tab.
    @Published var selectedCommit: String? {
        didSet {
            guard oldValue != selectedCommit else { return }
            if !installingPage { loadCommit() }
            noteLocationChange()
        }
    }
    @Published private(set) var renderedCommit: RenderedCommit?

    // MARK: All changes on one page

    static let showAllChangesKey = "showAllChanges"
    /// The Changes tab is to show every changed file's diff on one page instead of the selected
    /// file's (View → Show All Changes). The window says so, see `ContentView`: it's off on
    /// the other tabs and in a file's own window.
    @Published private(set) var wantsAllChanges = false
    /// The change is too large for one page (see `loadAllChanges`): one file at a time is shown
    /// until it's smaller again.
    @Published private(set) var tooManyChanges = false
    /// Every changed file's diff is shown on one page.
    var showsAllChanges: Bool { wantsAllChanges && !tooManyChanges }
    /// Every changed file's diff, in list order, while they're shown on one page; nil until
    /// loaded.
    @Published private(set) var allChanges: [CommitFile]?
    @Published private(set) var allChangesError: String?
    private var allChangesGeneration = 0
    /// The blame column of each file shown on one page, by file (while "Show Blame" is on).
    @Published private(set) var allBlameRows: [String: BlameRows] = [:]
    private var allBlameGeneration = 0
    @Published private(set) var commitError: String?
    private var commitGeneration = 0

    // MARK: Back/forward history

    /// Places shown in the diff area, oldest first (see `goBack()`).
    @Published private(set) var backForward: [NavLocation] = []
    /// The entry of `backForward` currently shown.
    @Published private(set) var backForwardIndex = -1
    fileprivate var locationRecordScheduled = false

    func loadHistory() async {
        guard isRepository, let root else { return }
        let limit = historyLimit
        let commits = (try? await Task.detached { try Git.log(in: root, limit: limit) }.value) ?? []
        guard root == self.root, historyLimit == limit else { return }
        if self.commits != commits { self.commits = commits }
        historyLoaded = true
        if selectedCommit == nil { selectedCommit = commits.first?.id }
    }

    func loadMoreHistory() async {
        historyLimit += 500
        await loadHistory()
    }

    private var diffGeneration = 0
    private var isRefreshing = false
    private var refreshPending = false
    private var watcher: FileWatcher?

    var repoName: String { root?.lastPathComponent ?? "Hoot" }
    var toolbarTitle: String {
        if isFileWindow, !isRepository, let selection { return (selection as NSString).lastPathComponent }
        return repoName
    }

    /// Whether the window shows this worktree.
    func isCurrent(_ worktree: Worktree) -> Bool {
        guard let root else { return false }
        return worktree.path == root.path
            || URL(fileURLWithPath: worktree.path).resolvingSymlinksInPath() == root.resolvingSymlinksInPath()
    }

    // MARK: Navigation

    /// The files to step through and to jump to from a file's name: the changed files of a
    /// repository, or the visible files of a plain folder.
    var jumpFiles: [FileChange] {
        folderTree?.flatMap(\.filePaths).map { FileChange(status: " ", path: $0, oldPath: nil) } ?? changes
    }

    /// Step through changed files in a repository or visible files in a plain folder.
    func selectAdjacentFile(forward: Bool, landOn anchor: ChangeJump.Anchor = .first) {
        let files = jumpFiles.map(\.path)
        let target: String?
        if let selection, let i = files.firstIndex(of: selection) {
            target = forward ? files[safe: i + 1] : files[safe: i - 1]
        } else if let selection {   // an unchanged file on the Files tab, so find the nearest change
            target = forward ? files.first { Git.treeOrder(selection, $0) }
                             : files.last { Git.treeOrder($0, selection) }
        } else {
            target = forward ? files.first : files.last
        }
        guard let target else { NSSound.beep(); return }
        pendingChangeAnchor = isRepository ? anchor : nil
        selection = target
    }

    var selectedChange: FileChange? {
        guard let selection else { return nil }
        // A file opened in its own window that isn't changed (any more) is shown as an unchanged file.
        return changes.first { $0.id == selection } ?? unchanged.first { $0.id == selection }
            ?? FileChange(status: " ", path: selection, oldPath: nil)
    }

    // MARK: Opening

    /// Read the sidebar and render the initial page before publishing a repository switch.
    /// A refresh only needs the listing. It keeps the user's selection and reuses rendered files.
    private struct RepositorySnapshot {
        let changes: [FileChange]
        let unchanged: [FileChange]
        let branch: String
        let worktrees: [Worktree]
        var diff: RenderedDiff?
        var overview: [CommitFile]?
        var tooManyChanges = false
        var commits: [Commit]?
        var commit: RenderedCommit?
        var documentError: String?
        var allChangesError: String?
        var commitError: String?

        init(root: URL, tab: SidebarTab) throws {
            let changes = try Git.changes(in: root)
            self.changes = changes
            if tab == .files {
                let changed = Set(changes.map(\.path))
                unchanged = try Git.allFiles(in: root).filter { !changed.contains($0) }
                    .map { FileChange(status: " ", path: $0, oldPath: nil) }
            } else {
                unchanged = []
            }
            branch = Git.branch(in: root)
            worktrees = Git.worktrees(in: root)
        }

        mutating func prepare(in root: URL, tab: SidebarTab, all: Bool, rendering: DiffRendering) throws {
            try Task.checkCancellation()
            switch tab {
            case .files:
                break // No selection on the Files tab.
            case .history:
                let history = try Git.log(in: root, limit: RepoModel.initialHistoryLimit)
                commits = history
                guard let first = history.first else { return }
                do { commit = try RepoModel.renderCommit(first.id, in: root, rendering: rendering) }
                catch { commitError = error.localizedDescription }
            case .changes:
                if all {
                    switch RepoModel.renderPage(changes, in: root, rendering: rendering, previous: []) {
                    case .success(let files):
                        overview = files ?? []
                        return
                    case .failure(.readFailed(let message)):
                        allChangesError = message
                        return
                    case .failure(.tooManyChanges): tooManyChanges = true
                    case .failure(.cancelled): throw CancellationError()
                    }
                }
                guard let first = changes.first else { return }
                do {
                    let raw = try Git.diff(for: first, in: root, context: rendering.context(for: first))
                    diff = rendering.workingTree(first, raw: raw, in: root)
                } catch { documentError = error.localizedDescription }
            }
        }
    }

    @Published private(set) var isSwitchingRepository = false
    private var openGeneration = 0
    private var installingPage = false

    private func prepareRepository(_ root: URL, generation: Int) async throws -> RepositorySnapshot {
        while true {
            try Task.checkCancellation()
            let tab = sidebarTab, all = wantsAllChanges, rendering = DiffRendering()
            let job = Task.detached {
                var repo = try RepositorySnapshot(root: root, tab: tab)
                try repo.prepare(in: root, tab: tab, all: all, rendering: rendering)
                return repo
            }
            let repo = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            guard generation == openGeneration, !Task.isCancelled else { throw CancellationError() }
            // The outgoing page is still interactive during a slow Git read.
            if tab == sidebarTab, all == wantsAllChanges { return repo }
        }
    }

    func open(_ target: OpenTarget, select: String? = nil) async {
        guard !Task.isCancelled else { return }
        openGeneration += 1
        let generation = openGeneration
        let switching = isRepository && !isFileWindow && target.isRepository && select == nil
        // A new request can supersede an in-flight switch, even by returning to the visible tree.
        let preparing = switching && target != self.target
        if isSwitchingRepository != preparing { isSwitchingRepository = preparing }
        var prepared: RepositorySnapshot?
        var incoming: FileWatcher?
        var needsRefresh = false
        if switching {
            guard preparing else { return }
            defer {
                if generation == openGeneration { isSwitchingRepository = false }
            }
            // Catch edits by the agent while its diff is being prepared.
            incoming = FileWatcher(root: target.url) { [weak self] in
                Task { @MainActor in
                    if let self, self.root == target.url { await self.refresh() }
                    else { needsRefresh = true }
                }
            }
            do {
                prepared = try await prepareRepository(target.url, generation: generation)
                guard !Task.isCancelled, generation == openGeneration else { return }
            } catch {
                guard !Task.isCancelled, generation == openGeneration else { return }
                self.error = error.localizedDescription
                return
            }
        }

        // No suspension between replacing the target and installing the complete page.
        // Keep the model and its window, toolbar, outline and event handlers in place.
        saveEditing()
        let browsing = self.target?.isFile == true && target.isFile && sidebarVisibility != .detailOnly
        let sameFolder = browsing && root == target.url.deletingLastPathComponent()
        // A detached Git diff starts on Files even if the main window was showing History.
        if select != nil && target.isRepository { sidebarTab = .files }
        self.target = target
        error = nil
        backForward = []
        backForwardIndex = -1
        editing = nil
        mark = nil
        unfoldedMarkdown = [:]
        diffGeneration += 1
        commitGeneration += 1
        allChangesGeneration += 1
        blameGeneration += 1
        allBlameGeneration += 1
        blame = nil
        allBlameRows = [:]
        changes = prepared?.changes ?? []
        unchanged = prepared?.unchanged ?? []
        rendered = prepared?.diff
        allChanges = prepared?.overview
        tooManyChanges = prepared?.tooManyChanges ?? false
        allChangesError = prepared?.allChangesError
        documentError = prepared?.documentError
        branch = prepared?.branch ?? ""
        worktrees = prepared?.worktrees ?? []
        didInitialSelection = prepared != nil
        tabSelection = [:]
        isFileWindow = target.isFile || select != nil
        if !switching { sidebarVisibility = isFileWindow && !browsing ? .detailOnly : .all }
        if !sameFolder {
            expandedFolders = []
            folderTree = !isRepository && sidebarVisibility == .all ? [] : nil
        }
        if !isRepository { sidebarTab = .files }
        commits = prepared?.commits ?? []
        historyLoaded = prepared?.commits != nil
        historyLimit = Self.initialHistoryLimit
        renderedCommit = prepared?.commit
        commitError = prepared?.commitError
        installingPage = prepared != nil
        selectedCommit = commits.first?.id
        do {
            let store = try annotationLibrary.store(for: target.url)
            annotationStore = store
            annotationSubscription = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        } catch {
            annotationStore = nil
            annotationSubscription = nil
            annotationError = "Couldn’t load annotations. \(error.localizedDescription)"
        }
        if prepared != nil {
            // The page was rendered offscreen. Assigning the selection must not start
            // another render or briefly replace it with a loading indicator.
            selection = sidebarTab == .changes ? changes.first?.id : nil
            installingPage = false
            noteLocationChange()
            watcher = incoming
            loadBlame()
            if needsRefresh { await refresh() }
            else { await validateAnnotations(changes: changes, root: target.url) }
            return
        }
        let next = target.isFile ? target.url.lastPathComponent : select
        if selection == next {
            // The same relative path in a different folder still needs a fresh read.
            loadDiff()
        } else {
            selection = next
        }
        guard let root else { return }
        watch(root)
        if isFileWindow && !isRepository && (folderTree == nil || sameFolder) {
            // Selecting a sibling keeps the same directory listing.
            await validateAnnotations(changes: [], root: root)
        } else {
            await refresh()
        }
    }

    private func watch(_ root: URL) {
        watcher = FileWatcher(root: root, file: !isRepository && folderTree == nil ? selection : nil) { [weak self] in
            Task { await self?.refresh() }
        }
    }

    /// A file preview doesn't enumerate or watch its siblings until the sidebar is requested.
    func browseFolder() {
        guard !isRepository, folderTree == nil, let root else { return }
        folderTree = []
        if let selection { revealFolders(for: selection) }
        watch(root)
        Task { await refresh() }
    }

    /// The folder browser only reads unfolded directories, including ancestors of a file
    /// selected via Back, Forward or an annotation.
    func setExpanded(_ path: String, _ expanded: Bool) {
        guard folderTree != nil else { return }
        if expanded { expandedFolders.insert(path) } else { expandedFolders.remove(path) }
        Task { await refresh() }
    }

    private func revealFolders(for path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        var changed = false
        while !parent.isEmpty && parent != "/" {
            if expandedFolders.insert(parent).inserted { changed = true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        if changed { Task { await refresh() } }
    }

    // MARK: Refresh

    func refresh() async {
        guard root != nil else { return }
        // Coalesce: if a refresh is running, run exactly one more after it.
        if isRefreshing { refreshPending = true; return }
        isRefreshing = true
        repeat {
            refreshPending = false
            await refreshOnce()
        } while refreshPending
        isRefreshing = false
    }

    private func refreshOnce() async {
        guard let root else { return }
        if !isRepository {
            if folderTree != nil {
                let expanded = expandedFolders
                do {
                    let tree = try await Task.detached { try FileTree.read(root, expanded: expanded) }.value
                    guard root == self.root, expandedFolders == expanded else { return }
                    if folderTree != tree { folderTree = tree }
                    if !isFileWindow, let selection, !FileActions.exists(selection, in: root) { self.selection = nil }
                } catch {
                    self.error = error.localizedDescription
                }
            }
            loadDiff()
            await validateAnnotations(changes: [], root: root)
            return
        }
        do {
            let tab = sidebarTab
            let repo = try await Task.detached { try RepositorySnapshot(root: root, tab: tab) }.value
            guard root == self.root else { return } // repo switched meanwhile
            if branch != repo.branch { branch = repo.branch }
            if worktrees != repo.worktrees { worktrees = repo.worktrees }
            if changes != repo.changes { changes = repo.changes }
            // Off the Files tab its list stays as it was, to be there again when the tab is.
            if tab == .files, unchanged != repo.unchanged { unchanged = repo.unchanged }

            // The shown file is gone (no longer changed and not on disk): show the first change.
            let known = Set(changes.map(\.path) + unchanged.map(\.path))
            if let selection, !known.contains(selection),
               !FileManager.default.fileExists(atPath: root.appendingPathComponent(selection).path) {
                self.selection = sidebarTab == .files ? nil : changes.first?.id
            }
            // Show the first change when the repo is opened (the Files tab starts with no file).
            if !didInitialSelection {
                didInitialSelection = true
                if selection == nil, sidebarTab != .files { selection = changes.first?.id }
            }
            keepToChanges()
            loadDiff() // the shown file may have changed on disk
            loadAllChanges()
            if historyLoaded { await loadHistory() } // new commits, checkouts
            guard root == self.root else { return }
            await validateAnnotations(changes: changes, root: root)
        } catch {
            // Transient failures (e.g. mid-rebase) are ignored; the next file event retries.
        }
    }

    /// Renders again after a display setting changed (theme, tab width, highlighting).
    func reloadDiff() {
        loadDiff()
        loadAllChanges()
        if selectedCommit != nil { loadCommit() }
    }

    private func loadDiff() {
        // Selecting a file on the page just scrolls to it. Its diff and blame
        // are already part of the page, including on a refresh.
        guard !showsAllChanges else { return }
        loadBlame()
        diffGeneration += 1
        let generation = diffGeneration
        if documentError != nil { documentError = nil }
        guard let root, let change = selectedChange else {
            rendered = nil
            return
        }
        let previous = rendered
        let rendering = DiffRendering()
        Task {
            do {
                let (diff, modified) = try await Task.detached { () throws -> (RenderedDiff?, Date?) in
                    let contents = change.isUnchanged ? try FileContents(root.appendingPathComponent(change.path)) : nil
                    let raw = try contents?.raw ?? Git.diff(for: change, in: root, context: rendering.context(for: change))
                    // Binary files share a placeholder patch. Refresh the image even on a cache hit.
                    let modified = contents?.text == nil ? contents?.modified : nil
                    if let previous, rendering.canReuse(previous, for: change, raw: raw) { return (nil, modified) }
                    return (rendering.workingTree(change, raw: raw, in: root, contents: contents), modified)
                }.value
                guard generation == diffGeneration else { return }
                if let modified, imageRevision != modified { imageRevision = modified }
                if let diff { rendered = diff }
            } catch {
                guard generation == diffGeneration else { return }
                documentError = error.localizedDescription
                rendered = nil
            }
        }
    }
}

extension RepoModel {
    /// Commits with more files than this are shown without syntax highlighting (each file
    /// needs both versions read from git).
    nonisolated private static let highlightFileLimit = 100

    /// Turns the one-page view of all changes on or off. An open editor is saved: its line
    /// may not be shown in the other view.
    func setShowsAllChanges(_ on: Bool) {
        guard on != wantsAllChanges else { return }
        saveEditing()
        mark = nil
        wantsAllChanges = on
        tooManyChanges = false
        allChanges = nil
        allChangesError = nil
        allChangesGeneration += 1
        if on {
            clearSingleFile()
            loadAllChanges()
        } else {
            loadDiff()
        }
    }

    private func clearSingleFile() {
        diffGeneration += 1
        blameGeneration += 1
        rendered = nil
        blame = nil
    }

    /// One page is for an overview of a small change. More files or diff lines than this are
    /// shown one file at a time: every refresh would run git and highlight for each file.
    nonisolated static let allChangesFileLimit = 100
    nonisolated static let allChangesLineLimit = 20_000

    /// The change became too large for one page, or small enough again.
    private func setTooManyChanges(_ tooMany: Bool) {
        guard tooMany != tooManyChanges else { return }
        saveEditing() // its line may not be shown in the other view
        mark = nil
        tooManyChanges = tooMany
        if tooMany {
            allChanges = nil
            loadDiff()
        } else {
            clearSingleFile()
        }
    }

    /// Renders every changed file for the one-page view. Files whose diff is the same as last
    /// time keep their rows, and nothing is published when no file changed (cheap refreshes).
    fileprivate func loadAllChanges() {
        guard isRepository, wantsAllChanges, let root else { return }
        allChangesGeneration += 1
        let generation = allChangesGeneration
        let changes = self.changes
        guard changes.count <= Self.allChangesFileLimit else {
            setTooManyChanges(true)
            return
        }
        let previous = allChanges ?? []
        let rendering = DiffRendering()
        Task {
            let result = await Task.detached {
                Self.renderPage(changes, in: root, rendering: rendering, previous: previous)
            }.value
            guard generation == allChangesGeneration, wantsAllChanges else { return }
            switch result {
            case .failure(.cancelled): return
            case .failure(.tooManyChanges):
                setTooManyChanges(true)
            case .failure(.readFailed(let message)):
                allChangesError = message
            case .success(let files):
                if allChangesError != nil { allChangesError = nil }
                setTooManyChanges(false)
                if let files { allChanges = files } else if allChanges == nil { allChanges = previous }
                loadAllBlame()
            }
        }
    }

    nonisolated private static func renderPage(_ changes: [FileChange], in root: URL, rendering: DiffRendering,
                                               previous: [CommitFile]) -> Result<[CommitFile]?, PageError> {
        guard changes.count <= allChangesFileLimit else { return .failure(.tooManyChanges) }
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = previous.map(\.change) != changes
        // The diffs first: too many lines are not rendered at all.
        var lines = 0
        var raws: [String] = []
        // An unborn repository uses the empty tree. Probe once for the entire page.
        lazy var base = Git.base(in: root)
        for change in changes {
            if Task.isCancelled { return .failure(.cancelled) }
            let raw: String
            do {
                raw = try Git.diff(for: change, in: root, context: rendering.context(for: change),
                                   baseRevision: change.isUntracked ? nil : base)
            } catch {
                return .failure(.readFailed(error.localizedDescription))
            }
            lines += raw.utf8.count(where: { $0 == UInt8(ascii: "\n") })
            guard lines <= Self.allChangesLineLimit else { return .failure(.tooManyChanges) }
            raws.append(raw)
        }
        var files: [CommitFile] = []
        for (change, raw) in zip(changes, raws) {
            if Task.isCancelled { return .failure(.cancelled) }
            if let was = old[change.id], was.change == change,
               rendering.canReuse(was.diff, for: change, raw: raw) {
                files.append(was)
                continue
            }
            changed = true
            let diff = rendering.workingTree(change, raw: raw, in: root) {
                (try? Git.diff(for: change, in: root, context: rendering.context,
                               baseRevision: change.isUntracked ? nil : base)) ?? raw
            }
            files.append(CommitFile(change: change, diff: diff))
        }
        return .success(changed ? files : nil)
    }

    private enum PageError: Error {
        case cancelled
        case tooManyChanges
        case readFailed(String)
    }

    nonisolated private static func renderCommit(_ hash: String, in root: URL, rendering: DiffRendering) throws -> RenderedCommit {
        let details = try Git.commitDetails(hash, in: root, context: rendering.context)
        let plain = details.files.count > Self.highlightFileLimit
        let files = try details.files.map { file in
            try Task.checkCancellation()
            let diff = rendering.committed(file.change, patch: file.patch, in: details,
                                           root: root, plain: plain)
            return CommitFile(change: file.change, diff: diff)
        }
        return RenderedCommit(hash: details.hash, parents: details.parents, author: details.author,
                              email: details.email, date: details.date, subject: details.subject,
                              body: details.body, files: files)
    }

    fileprivate func loadCommit() {
        commitGeneration += 1
        let generation = commitGeneration
        commitError = nil
        guard let root, let hash = selectedCommit else {
            renderedCommit = nil
            return
        }
        let rendering = DiffRendering()
        Task {
            let result = await Task.detached {
                Result { try Self.renderCommit(hash, in: root, rendering: rendering) }
            }.value
            guard generation == commitGeneration else { return }
            switch result {
            case .success(let commit): renderedCommit = commit
            case .failure(let error): commitError = error.localizedDescription
            }
        }
    }
}

// MARK: - Blame

/// Blame of one file's HEAD version, by HEAD line number.
struct FileBlame {
    let changeID: String
    let lines: [Int: BlameLine]
}

/// One row's entry in the blame column; the name is shown at the first line of a run of lines
/// from the same commit.
struct BlameCell: Equatable {
    let line: BlameLine
    /// The run this line belongs to.
    let run: BlameRun
    let startsRun: Bool
    /// A run starting right below another one (gets a separator line).
    let followsRun: Bool
}

/// A run of lines from the same commit: its file and the row id of its first line.
struct BlameRun: Hashable {
    let file: String
    let row: Int
}

/// The blame run under the pointer. Kept apart from `RepoModel` so hovering only redraws the
/// rows, not everything observing the model.
@MainActor
final class BlameHover: ObservableObject {
    @Published private(set) var run: BlameRun?

    /// The pointer entered (or left) a blame cell of `run`.
    func hover(_ run: BlameRun?, inside: Bool) {
        if inside, let run {
            if self.run != run { self.run = run }
        } else if self.run != nil, self.run == run || run == nil {
            self.run = nil
        }
    }
}

/// The blame column for a rendered diff, by row id, for each layout.
struct BlameRows: Equatable {
    let changeID: String
    let unified: [Int: BlameCell]
    let split: [Int: BlameCell]
}

extension RepoModel {
    static let showBlameKey = "showBlame"

    /// Loads blame for the shown file (HEAD version), from the cache when HEAD hasn't moved.
    func loadBlame() {
        loadAllBlame()
        guard !showsAllChanges else { return }
        blameGeneration += 1
        let generation = blameGeneration
        guard isRepository, UserDefaults.standard.bool(forKey: Self.showBlameKey), let root, let change = selectedChange,
              change.hasBase else {
            blame = nil
            return
        }
        let path = change.oldPath ?? change.path
        if blame?.changeID != change.id { blame = nil }
        Task {
            guard let head = await Task.detached(operation: { Git.headHash(in: root) }).value else { return }
            guard generation == blameGeneration, root == self.root else { return }
            let key = head + ":" + path
            var lines = blameCache[key]
            if lines == nil {
                let result = await Task.detached { Git.blame(path, at: head, in: root) }.value
                if blameCache.count > 100 { blameCache.removeAll() }
                blameCache[key] = result
                lines = result
            }
            guard generation == blameGeneration, root == self.root, let lines else { return }
            blame = FileBlame(changeID: change.id, lines: lines)
        }
    }

    /// Shows a commit on the History tab (clicking a name in the blame column).
    func showCommit(_ hash: String) {
        blameHover.hover(nil, inside: false) // the column goes away without a hover-exit
        sidebarTab = .history
        selectedCommit = hash
    }

    /// Matches the blame to the rendered diff's rows: context and removed lines by their HEAD
    /// line number; added lines and hunk headers have none and end a run.
    fileprivate func updateBlameRows() {
        blameHover.hover(nil, inside: false) // rows were replaced; run ids may now mean other lines
        guard let rendered, let blame, rendered.changeID == blame.changeID else {
            if blameRows != nil { blameRows = nil }
            return
        }
        blameRows = Self.blameRows(for: rendered, lines: blame.lines)
    }

    /// The blame column for a diff's rows, from the blame of the file's HEAD version.
    nonisolated private static func blameRows(for diff: RenderedDiff, lines: [Int: BlameLine]) -> BlameRows {
        func cells(_ rows: [(id: Int, oldLine: Int?)]) -> [Int: BlameCell] {
            var result: [Int: BlameCell] = [:]
            var previous: String?
            var run = BlameRun(file: diff.changeID, row: 0)
            for row in rows {
                guard let number = row.oldLine, let line = lines[number] else {
                    previous = nil
                    continue
                }
                let starts = line.commit != previous
                if starts { run = BlameRun(file: diff.changeID, row: row.id) }
                result[row.id] = BlameCell(line: line, run: run, startsRun: starts,
                                           followsRun: starts && previous != nil)
                previous = line.commit
            }
            return result
        }
        return BlameRows(
            changeID: diff.changeID,
            unified: cells(diff.unified.map { ($0.id, $0.header == nil ? $0.oldNo : nil) }),
            split: cells(diff.split.map { ($0.id, $0.header == nil ? $0.left?.number : nil) }))
    }

    /// Blame for every file shown on one page (those that exist at HEAD), from the cache where
    /// HEAD hasn't moved.
    func loadAllBlame() {
        allBlameGeneration += 1
        let generation = allBlameGeneration
        guard showsAllChanges, UserDefaults.standard.bool(forKey: Self.showBlameKey), let root,
              let files = allChanges?.filter({ $0.change.hasBase }), !files.isEmpty else {
            if !allBlameRows.isEmpty { allBlameRows = [:] }
            return
        }
        Task {
            guard let head = await Task.detached(operation: { Git.headHash(in: root) }).value else { return }
            guard generation == allBlameGeneration, root == self.root else { return }
            func key(_ file: CommitFile) -> String { head + ":" + (file.change.oldPath ?? file.change.path) }
            let missing = files.filter { blameCache[key($0)] == nil }.map { $0.change.oldPath ?? $0.change.path }
            let loaded = await Task.detached { missing.map { ($0, Git.blame($0, at: head, in: root)) } }.value
            guard generation == allBlameGeneration, root == self.root else { return }
            if blameCache.count + loaded.count > 300 {
                let visible = Set(files.map(key))
                blameCache = blameCache.filter { visible.contains($0.key) }
            }
            for (path, lines) in loaded { blameCache[head + ":" + path] = lines }
            var rows: [String: BlameRows] = [:]
            for file in files {
                if let lines = blameCache[key(file)] { rows[file.id] = Self.blameRows(for: file.diff, lines: lines) }
            }
            guard rows != allBlameRows else { return }
            blameHover.hover(nil, inside: false) // rows were replaced; runs may now mean other lines
            allBlameRows = rows
        }
    }
}

// MARK: - Back/forward

/// A place in the back/forward history: a file or a commit, and the sidebar tab it was shown on.
struct NavLocation: Equatable {
    enum Target: Equatable {
        case file(String)
        case commit(String)
    }

    var tab: SidebarTab
    var target: Target
}

extension RepoModel {
    private static let backForwardLimit = 200

    /// What the diff area shows now (nil while nothing is picked).
    var currentLocation: NavLocation? {
        if sidebarTab == .history {
            return selectedCommit.map { NavLocation(tab: .history, target: .commit($0)) }
        }
        return selection.map { NavLocation(tab: sidebarTab, target: .file($0)) }
    }

    var canGoBack: Bool { backForwardIndex > 0 }
    var canGoForward: Bool { backForwardIndex < backForward.count - 1 }

    /// Shows the previous place (⌘[), skipping files that no longer exist.
    func goBack() {
        step(by: -1)
    }

    /// Shows the next place (⌘]) after going back.
    func goForward() {
        step(by: 1)
    }

    private func step(by delta: Int) {
        var index = backForwardIndex + delta
        while let location = backForward[safe: index] {
            if isAvailable(location) {
                backForwardIndex = index
                show(location)
                return
            }
            index += delta
        }
        NSSound.beep()
    }

    private func show(_ location: NavLocation) {
        sidebarTab = location.tab
        switch location.target {
        case .file(let path): selection = path
        case .commit(let hash): selectedCommit = hash
        }
    }

    /// A file that's neither changed (deleted files count) nor on disk can't be shown any more.
    private func isAvailable(_ location: NavLocation) -> Bool {
        guard case .file(let path) = location.target, let root else { return true }
        // On the Changes tab only a change is shown.
        if location.tab == .changes { return changes.contains { $0.path == path } }
        return changes.contains { $0.path == path }
            || (sidebarTab == .files && unchanged.contains { $0.path == path })
            || FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    /// Records the shown place once the current action is done, so a jump that sets the tab and
    /// then the commit (a blame click) is one step, not two.
    fileprivate func noteLocationChange() {
        guard !locationRecordScheduled else { return }
        locationRecordScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            locationRecordScheduled = false
            recordLocation()
        }
    }

    private func recordLocation() {
        guard let location = currentLocation else { return }
        if let current = backForward[safe: backForwardIndex], current.target == location.target {
            // Same file on the other file tab (Changes/Files): not a step of its own.
            if current.tab != location.tab { backForward[backForwardIndex] = location }
            return
        }
        backForward.removeSubrange((backForwardIndex + 1)...)
        backForward.append(location)
        if backForward.count > Self.backForwardLimit {
            backForward.removeFirst(backForward.count - Self.backForwardLimit)
        }
        backForwardIndex = backForward.count - 1
    }
}
