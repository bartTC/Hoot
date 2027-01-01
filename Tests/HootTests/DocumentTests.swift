import AppKit
import SwiftUI
import Syntax
import XCTest
@testable import Hoot

final class DocumentTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    @MainActor private lazy var library = AnnotationLibrary()

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testSourceAndAnnotationIndexAgreeOnBlankAndUnterminatedLines() throws {
        let file = root.appendingPathComponent("file")
        for (text, expected) in [("", []), ("\n", [""]), ("\n\n", ["", ""]),
                                 ("one\n\n", ["one", ""]), ("🦉\r\nβ\n\tend", ["🦉", "β", "\tend"])] {
            try Data(text.utf8).write(to: file)
            let contents = try FileContents(file)
            let parsed = DiffParser.parse(contents.raw)
            XCTAssertEqual(parsed.hunks.flatMap(\.lines).map(\.text), expected)
            XCTAssertEqual(DiffParser.lineTexts(parsed), contents.lineTexts)
        }
    }

    @MainActor
    func testFailedGitReadPreservesNotesUntilFileCanBeChecked() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Note.swift")
        try Data("first\n".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        let note = Annotation(path: file.lastPathComponent, key: LineKey(side: .context, line: 1),
                              text: "Keep", lineText: "first")
        model.annotations = [note]
        // The temporary directory has no repository, so a tracked diff must fail.
        let tracked = FileChange(status: "M", path: note.path, oldPath: nil)
        XCTAssertThrowsError(try Git.diff(for: tracked, in: root, context: 3))
        await model.validateAnnotations(changes: [tracked], root: root)
        XCTAssertEqual(model.annotations, [note])

        // git diff --no-index returns 1 for a successful diff with changes.
        let untracked = FileChange(status: "?", path: note.path, oldPath: nil)
        XCTAssertTrue(try Git.diff(for: untracked, in: root, context: 3).contains("+first"))
        await model.validateAnnotations(changes: [untracked], root: root)
        XCTAssertTrue(model.annotations.isEmpty)
    }

    private func initializeRepository() throws {
        let result = try Git.run(["init", "--quiet"], in: root, changing: true)
        XCTAssertEqual(result.status, 0, result.text)
    }

    @MainActor
    func testOpeningSameNameInAnotherFolderReadsTheNewFile() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: library)
        for folder in ["one", "two"] {
            let directory = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let file = directory.appendingPathComponent("Readme.txt")
            try Data(folder.utf8).write(to: file)
            await model.open(.file(file))
            for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.rendered?.lineTexts[LineKey(side: .context, line: 1)], folder)
        }
    }

    @MainActor
    func testAllChangesRendersStagedAndUntrackedFilesBeforeFirstCommit() async throws {
        _ = NSApplication.shared
        try initializeRepository()
        try Data("staged".utf8).write(to: root.appendingPathComponent("A.txt"))
        let staged = try Git.run(["add", "--", "A.txt"], in: root, changing: true)
        XCTAssertEqual(staged.status, 0, staged.text)
        try Data("untracked".utf8).write(to: root.appendingPathComponent("B.txt"))
        let model = RepoModel(annotationLibrary: library)
        await model.open(.repository(root))
        model.setShowsAllChanges(true)
        for _ in 0..<150 where model.allChanges == nil && model.allChangesError == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(model.allChangesError)
        let files = try XCTUnwrap(model.allChanges)
        XCTAssertEqual(files.map(\.id), ["A.txt", "B.txt"])
        XCTAssertEqual(files.map { $0.diff.lineTexts[LineKey(side: .added, line: 1)] }, ["staged", "untracked"])
        let rendering = DiffRendering()
        for file in files {
            XCTAssertTrue(rendering.canReuse(file.diff, for: file.change, raw: file.diff.rawText))
            XCTAssertFalse(rendering.canReuse(file.diff, for: file.change, raw: "different"))
        }
        model.selection = "B.txt"
        model.reloadDiff()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.rendered)
        model.setShowsAllChanges(false)
        for _ in 0..<150 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.rendered?.changeID, "B.txt")
        XCTAssertEqual(model.rendered?.lineTexts[LineKey(side: .added, line: 1)], "untracked")
    }

    func testOpeningARepositoryAndItemsInsideIt() throws {
        try initializeRepository()
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appendingPathComponent("Read me.md")
        try "# Heading".write(to: file, atomically: true, encoding: .utf8)

        let repo = try OpenTarget.resolve(root)
        XCTAssertTrue(repo.isRepository)
        XCTAssertFalse(RepoTab(target: repo).standalone)
        XCTAssertEqual(try OpenTarget.resolve(docs), .folder(docs))
        XCTAssertEqual(try OpenTarget.resolve(file), .file(file))
        XCTAssertTrue(RepoTab(target: .file(file)).standalone)
        XCTAssertTrue(RepoTab(target: repo, file: "docs/Read me.md").standalone)
        XCTAssertThrowsError(try OpenTarget.resolve(root.appendingPathComponent("missing")))
    }

    func testBrowsingOnlyExpandedFolders() throws {
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("loop"), withDestinationURL: root)
        for name in ["docs/page10.md", "docs/page2.md", ".hidden", "cover.png"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        XCTAssertEqual(try OpenTarget.resolve(root), .folder(root))
        let folded = try FileTree.read(root, expanded: [])
        XCTAssertEqual(folded.map(\.name), ["docs", "cover.png"])
        XCTAssertTrue(folded[0].children.isEmpty)
        let expanded = try FileTree.read(root, expanded: ["docs"])
        XCTAssertEqual(expanded.flatMap(\.filePaths), ["docs/page2.md", "docs/page10.md", "cover.png"])
    }

    @MainActor
    func testHiddenLineNumbersReleaseTheirEntireColumn() {
        _ = NSApplication.shared
        let visible = LineNumber.gutter(maxLine: 123, digitWidth: 8, visible: true)
        let hidden = LineNumber.gutter(maxLine: 123, digitWidth: 8, visible: false)
        XCTAssertEqual(visible, 40)
        XCTAssertEqual(hidden, 0)
        for width in [visible, hidden] {
            let view = NSHostingView(rootView: HStack(spacing: 0) {
                LineNumber(number: nil, width: width)
                LineNumber(number: 123, width: width)
                Color.clear.frame(width: 16)
            })
            XCTAssertEqual(view.fittingSize.width, 2 * width + 16)
        }
        for layout in DiffMode.allCases {
            let wider = MarkdownRenderer.contentWidth(in: 600, gutter: hidden, layout: layout, blame: 80, limit: 520)
            let narrower = MarkdownRenderer.contentWidth(in: 600, gutter: visible, layout: layout, blame: 80, limit: 520)
            XCTAssertEqual(wider - narrower, visible)
        }
    }

    func testMarkdownLinksStayReadableOnChangedWords() throws {
        let old = "Open the [previous version](guide.md) for details."
        let new = "Open the [current version](guide.md) for details."
        let raw = "@@ -1 +1 @@\n-\(old)\n+\(new)\n"
        let diff = DiffRenderer.render(raw, changeID: "test", tabWidth: 4, showHunkHeaders: false)
        for dark in [false, true] {
            let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: old, new: new,
                style: .init(tabWidth: 4, dark: dark)))
            XCTAssertEqual(document.rows.map(\.change), [.removed, .added])
            for row in document.rows {
                guard case .text(let text, .body) = row.content else { return XCTFail() }
                let run = try XCTUnwrap(text.runs.first { $0.backgroundColor != nil })
                let ink = NSColor(try XCTUnwrap(run.swiftUI.foregroundColor))
                let background = NSColor(try XCTUnwrap(run.swiftUI.backgroundColor))
                XCTAssertGreaterThanOrEqual(ink.contrast(with: background), 4.5)
                XCTAssertNotNil(run.swiftUI.underlineStyle)
                XCTAssertNil(run.link)
            }
        }
    }

    func testMarkdownWidthFitsTheAvailableColumn() {
        for layout in DiffMode.allCases {
            func width(_ side: CGFloat, limit: CGFloat) -> CGFloat {
                let viewport = (layout == .split ? 2 * side + 1 : side) + 80
                return MarkdownRenderer.contentWidth(in: viewport, gutter: 40, layout: layout,
                                                     blame: 80, limit: limit)
            }
            let standard = FontPrefs.readingWidth(size: FontPrefs.defaultMarkdownSize,
                                                  factor: FontPrefs.defaultMarkdownWidthFactor)
            XCTAssertEqual(width(1200, limit: standard), 520)
            XCTAssertEqual(width(1200, limit: FontPrefs.readingWidth(size: 16, factor: 40)), 640)
            XCTAssertEqual(width(1200, limit: FontPrefs.readingWidth(size: 16, factor: 50)), 800)
            XCTAssertEqual(width(1200, limit: .infinity), 1200 - 40 - 16 - 30)
            XCTAssertEqual(width(500, limit: standard), width(500, limit: .infinity))
        }
    }

    @MainActor
    func testHidingRenderedMarkdownNumbersLeavesCodeAndAnnotationTargetsIntact() async throws {
        _ = NSApplication.shared
        let result = try Git.run(["init", "-b", "main"], in: root, changing: true)
        XCTAssertEqual(result.status, 0, result.text)
        try Data("# Review\n".utf8).write(to: root.appendingPathComponent("Notes.md"))
        try Data("let value = 42\n".utf8).write(to: root.appendingPathComponent("Code.swift"))
        let model = RepoModel(annotationLibrary: library)
        model.sidebarTab = .changes
        model.setShowsAllChanges(true)
        await model.open(.repository(root))
        for _ in 0..<100 where model.allChanges == nil { try await Task.sleep(for: .milliseconds(20)) }
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(true, forKey: CoreTextPage.key)
        prefs.set(true, forKey: "showLineNumbers")
        let host = NSHostingView(rootView: AllChangesView(model: model, mode: .unified).defaultAppStorage(prefs))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func canvas(in view: NSView) -> CanvasScrollView? {
            if let scroll = view as? CanvasScrollView { return scroll }
            return view.subviews.compactMap { canvas(in: $0) }.first
        }
        func lines() -> [String: CanvasLine] {
            host.layoutSubtreeIfNeeded()
            var result: [String: CanvasLine] = [:]
            for row in canvas(in: host)?.index ?? CanvasPageIndex() {
                if case .line(let cell) = row.kind { result[row.path] = cell }
            }
            return result
        }
        for _ in 0..<50 where lines().count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let code = try XCTUnwrap(lines()["Code.swift"])
        let markdown = try XCTUnwrap(lines()["Notes.md"])
        XCTAssertNotNil(markdown.markdown)
        XCTAssertNotNil(markdown.target)
        prefs.set(true, forKey: MarkdownRenderer.hideLineNumbersKey)
        for _ in 0..<50 where lines()["Notes.md"]?.indent == markdown.indent {
            try await Task.sleep(for: .milliseconds(10))
        }
        let hidden = try XCTUnwrap(lines()["Notes.md"])
        XCTAssertLessThan(hidden.indent, markdown.indent)
        XCTAssertEqual(hidden.target?.anchor, markdown.target?.anchor)
        XCTAssertEqual(lines()["Code.swift"]?.indent, code.indent)
        prefs.set(false, forKey: "showLineNumbers")
        prefs.set(false, forKey: MarkdownRenderer.hideLineNumbersKey)
        for _ in 0..<50 where lines()["Code.swift"]?.indent == code.indent {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(lines()["Notes.md"]?.indent, hidden.indent)
        XCTAssertLessThan(try XCTUnwrap(lines()["Code.swift"]).indent, code.indent)
    }

    @MainActor
    func testOnlyRenderedMarkdownCentersInTheViewport() async throws {
        _ = NSApplication.shared
        let diff = DiffRenderer.render("@@ -1 +1 @@\n # Title\n", changeID: "test",
                                       tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: "# Title",
                                                               style: .init(tabWidth: 4, dark: false)))
        let row = try XCTUnwrap(document.rows.first)
        let split = try XCTUnwrap(document.split.first)
        let source = try XCTUnwrap(diff.unified.first)
        let gutter: CGFloat = 40
        let limit = FontPrefs.readingWidth(size: 16, factor: 40)
        let side = limit + gutter + 16 + 30
        let cases: [(viewport: CGFloat, page: CGFloat, mode: DiffMode, fullWidth: Bool)] = [
            (1200, 1200, .unified, false),
            (1200, 1200, .unified, true),
            (600, 600, .unified, false),
            (1200, 2400, .unified, false),
            (1200, 2400, .unified, true),
            (2001, 2001, .split, false),
        ]
        for (width, page, mode, full) in cases {
            let model = RepoModel(annotationLibrary: library)
            let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) {
                if mode == .split {
                    MarkdownSplitRowView(model: model, path: "README.md", row: split, gutter: gutter)
                } else {
                    MarkdownRowView(model: model, path: "README.md", row: row, gutter: gutter)
                }
                UnifiedRowView(model: model, path: "source", row: source, gutter: gutter)
            }
            .frame(width: page, alignment: .leading)
            .coordinateSpace(.named(DiffLines.space))
            .markdownLayout(in: width, gutter: gutter, layout: mode, blame: nil, limit: full ? .infinity : limit)
            .environment(\.diffViewportWidth, page > width ? width : nil))
            host.sizingOptions = []
            host.setFrameSize(NSSize(width: page, height: 300))
            for _ in 0..<50 where model.lineFrames.count < (mode == .split ? 3 : 2) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            func frame(_ path: String, _ column: Int) throws -> CGRect {
                try XCTUnwrap(model.lineFrames[LineSlot(path: path, rowID: 0, column: column)]?.frame)
            }
            let bounds = try mode == .split
                ? frame("README.md", 1).union(frame("README.md", 2))
                : frame("README.md", 0)
            let readingWidth = mode == .split ? 2 * side + 1 : side
            XCTAssertEqual(bounds.midX, (full ? page : width) / 2, accuracy: 1)
            XCTAssertEqual(bounds.width, full ? page : min(width, readingWidth), accuracy: 1)
            XCTAssertEqual(try frame("source", 0).minX, 0, accuracy: 1)
        }
    }

    @MainActor
    func testMixedPageHeightStaysFixedWhenScrollingBetweenCodeAndMarkdown() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: library)
        let lines = Array(repeating: String(repeating: "A paragraph of text. ", count: 10), count: 18)
        let source = lines.joined(separator: "\n\n")
        let raw = "@@ -1,35 +1,35 @@\n" + source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { " " + $0 + "\n" }.joined()
        let files = try ["first.txt", "notes.md", "last.txt"].map { path in
            var diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
            if path.hasSuffix(".md") {
                diff.markdown = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: source,
                                                                        style: .init(tabWidth: 4, dark: false)))
            }
            return CommitFile(change: FileChange(status: "M", path: path, oldPath: nil), diff: diff)
        }
        let host = NSHostingView(rootView: ScrollView {
            DiffPage(files: files) { file in
                if let document = file.diff.markdown {
                    MarkdownPageRows(model: model, document: document, path: file.id, layout: .unified,
                                     gutter: 40, context: 3)
                } else {
                    ForEach(file.diff.unified) { _ in Color.clear.frame(height: 16) }
                }
            } header: { Text($0.id).frame(height: 32) }
        })
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { scrollView(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(scrollView(in: host))
        let page = try XCTUnwrap(scroll.documentView)
        let height = page.frame.height
        XCTAssertGreaterThan(height, scroll.contentView.bounds.height * 3)
        for fraction in [0.5, 1.0, 0.0] {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: (height - scroll.contentView.bounds.height) * fraction))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(page.frame.height, height, accuracy: 1)
            XCTAssertEqual(scroll.contentView.bounds.minY, (height - scroll.contentView.bounds.height) * fraction, accuracy: 1)
        }
    }

    @MainActor
    func testPageRewrapsOnceAfterSidebarResize() async throws {
        _ = NSApplication.shared
        var widths: [CGFloat] = []
        let host = NSHostingView(rootView: PageViewport { width in
            Color.clear.onChange(of: width, initial: true) { widths.append(width) }
        })
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        widths.removeAll()
        for width in [820, 730, 640, 550] {
            window.setContentSize(NSSize(width: width, height: 320))
            host.layoutSubtreeIfNeeded()
        }
        for _ in 0..<50 where widths.last != 550 {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(widths, [550])
    }

    @MainActor
    func testDistantMarkdownRowsKeepScrollTargetsAndHeight() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: library)
        let paragraphs = (0..<300).map { i in
            i < 150 ? "Short \(i)" : String(repeating: "A long **paragraph** with `code`. ", count: 10)
        }
        let source = paragraphs.joined(separator: "\n\n")
        let raw = "@@ -1,599 +1,599 @@\n" + source.components(separatedBy: "\n").map { " " + $0 + "\n" }.joined()
        let files = try ["first.md", "last.md"].map { path in
            var diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
            diff.markdown = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: source,
                                                                    style: .init(tabWidth: 4, dark: false)))
            return CommitFile(change: FileChange(status: "M", path: path, oldPath: nil), diff: diff)
        }
        var reader: ScrollViewProxy?
        let host = NSHostingView(rootView: ScrollViewReader { proxy in
            ScrollView {
                DiffPage(files: files) { file in
                    if let document = file.diff.markdown {
                        MarkdownPageRows(model: model, document: document, path: file.id, layout: .unified,
                                         gutter: 40, context: 3)
                    }
                } header: { Text($0.id).frame(height: 32) }
                .coordinateSpace(.named(DiffLines.space))
                .markdownLayout(in: 540, gutter: 40, layout: .unified, blame: nil, limit: 520)
            }.onAppear { reader = proxy }
        })
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { scrollView(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(scrollView(in: host))
        let page = try XCTUnwrap(scroll.documentView)
        let height = page.frame.height
        try await Task.sleep(for: .milliseconds(30))
        let proxy = try XCTUnwrap(reader)
        for (path, row) in [("last.md", 284), ("first.md", 40), ("last.md", 151)] {
            let slot = LineSlot(path: path, rowID: row, column: 0)
            XCTAssertNil(model.lineFrames[slot])
            proxy.scrollTo(PageRowID(path: path, row: row), anchor: .center)
            for _ in 0..<50 where model.lineFrames[slot] == nil {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            let frame = try XCTUnwrap(model.lineFrames[slot]?.frame)
            XCTAssertEqual(frame.midY, scroll.contentView.bounds.midY, accuracy: 2)
            XCTAssertEqual(page.frame.height, height, accuracy: 1)
            XCTAssertLessThan(model.lineFrames.count, 100)
        }
    }

    func testMarkdownMatchesRepeatedBlocksInOrderAndKeepsFormattingChanges() throws {
        let old = ["- skip", "- first", "- again", "- again", "- **last**"]
        let new = ["- again", "- first", "- again", "- last"]
        let raw = "@@ -1,5 +1,4 @@\n" + old.map { "-\($0)\n" }.joined() + new.map { "+\($0)\n" }.joined()
        let diff = DiffRenderer.render(raw, changeID: "notes.md", tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: old.joined(separator: "\n"),
            new: new.joined(separator: "\n"), style: .init(tabWidth: 4, dark: false)))
        XCTAssertEqual(document.rows.filter(\.isOld).map(\.lines.lowerBound), [1, 4, 5])
        XCTAssertEqual(document.rows.filter { !$0.isOld }.map(\.source), new)
    }

    @MainActor
    func testAnnotatingMarkdownKeepsVisibleContextInBothLayouts() async throws {
        _ = NSApplication.shared
        let path = "Notes.md"
        let lines = (1...7).flatMap { ["Paragraph \($0)", ""] }
            + ["```", "formula", "```", "", "- First", "- Second", "", "## Places of supply", ""]
        let prefix = lines.joined(separator: "\n") + "\n"
        let new = prefix + "New\n"
        let count = lines.count + 1
        let raw = "@@ -1,\(count) +1,\(count) @@\n" + lines.map { " \($0)\n" }.joined() + "-Old\n+New\n"
        let diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: prefix + "Old\n",
            new: new, style: .init(tabWidth: 4, dark: false)))
        let file = root.appendingPathComponent(path)
        try Data(new.utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }

        func folds() -> [[MarkdownFold]] {
            [model.markdownItems(document, path: path, context: 3).compactMap(\.fold),
             model.markdownSplitItems(document, path: path, context: 3).compactMap(\.fold)]
        }
        let initial = folds()
        let fold = try XCTUnwrap(initial[0].first)
        XCTAssertEqual(fold.lines, 1...16) // Includes the formula just above the three context blocks.
        XCTAssertEqual(initial, [[fold], [fold]])
        let heading = NoteAnchor(path: path, key: LineKey(side: .context, line: count - 2))
        model.beginEditing(heading)
        XCTAssertEqual(model.editing?.note.anchor, heading)
        XCTAssertEqual(folds(), initial)
        model.cancelEditing()
        XCTAssertEqual(folds(), initial)
        model.beginEditing(heading)
        model.editorDraft.text = "Check heading"
        model.saveEditing()
        XCTAssertEqual(model.annotations.first?.anchor, heading)
        XCTAssertEqual(folds(), initial)

        // Annotating a manually revealed paragraph must not fold the rest of the run again.
        model.unfold(fold, path: path)
        let paragraph = NoteAnchor(path: path, key: LineKey(side: .context, line: 7))
        model.beginEditing(paragraph)
        XCTAssertEqual(model.editing?.note.anchor, paragraph)
        XCTAssertEqual(folds(), [[], []])
        model.editorDraft.text = "Check paragraph"
        model.saveEditing()
        XCTAssertEqual(folds(), [[], []])
        model.unfoldedMarkdown = [:]
        // A saved note in otherwise hidden text keeps just its own paragraph visible.
        XCTAssertEqual(folds().map { $0.map(\.lines) }, [[1...5, 9...16], [1...5, 9...16]])
        model.unfold(try XCTUnwrap(folds()[0].first), path: path)
        XCTAssertEqual(folds().map { $0.map(\.lines) }, [[9...16], [9...16]])
    }

    func testUnfoldDurationUsesAllHiddenLinesAndStaysBounded() {
        func duration(_ lines: Int) -> TimeInterval {
            MarkdownFold(rows: 8..<11, lines: 20...(19 + lines), heading: nil).openingDuration
        }
        XCTAssertEqual(duration(1), 0.18)
        XCTAssertEqual(duration(3), 0.18)
        XCTAssertLessThan(duration(3), duration(24))
        XCTAssertLessThan(duration(24), duration(64))
        XCTAssertLessThan(duration(64), duration(128))
        XCTAssertEqual(duration(300), 0.54)
        XCTAssertEqual(duration(30_000), 0.54)
    }

    func testPaperPanelsCoverThePreviewWithoutGapsOrTinyTrailingPanels() {
        for count in [3, 10, 11, 19, 63, 64, 65, 300] {
            let rows = 17..<(17 + count)
            let panels = MarkdownFold(rows: rows, lines: 50...(49 + count), heading: nil).paperPanels
            XCTAssertEqual(panels.count, min(10, count))
            XCTAssertEqual(Array(panels.joined()), Array(rows.prefix(64)))
            let sizes = panels.map(\.count)
            XCTAssertLessThanOrEqual(sizes.max()! - sizes.min()!, 1)
        }
    }

    func testPaperFacesMeetAtEveryCreaseAndFinishFlat() {
        let width: CGFloat = 600
        for progress: CGFloat in [0.1, 0.5, 0.9, 1] {
            for rising in [true, false] {
                let first = PaperFace(progress: progress, rising: rising).effectValue(size: CGSize(width: width, height: 40))
                let next = PaperFace(progress: progress, rising: !rising).effectValue(size: CGSize(width: width, height: 80))
                for x in [0, width / 2, width] {
                    let edge = CGPoint(x: x, y: 40).applying(first)
                    let joint = CGPoint(x: x, y: 0).applying(next)
                    XCTAssertEqual(edge.x, joint.x, accuracy: 0.001)
                    XCTAssertEqual(edge.y, joint.y + 40 * progress, accuracy: 0.001)
                }
                if progress == 1 { XCTAssertTrue(first.isIdentity) }
            }
        }
    }

    func testMarkdownIsCompleteEvenWithZeroContext() throws {
        let file = root.appendingPathComponent("Notes.md")
        try "# Heading\n\nA paragraph\n\nLast paragraph".write(to: file, atomically: true, encoding: .utf8)
        let contents = try FileContents(file)
        let diff = DiffRenderer.render(contents.raw, changeID: "Notes.md", tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: contents.text,
            style: .init(tabWidth: 4, dark: false)))
        XCTAssertEqual(document.rows.count, 3)
        XCTAssertTrue(document.changeStarts.isEmpty)
        XCTAssertEqual(document.items(context: 0, unfolded: [], pinned: { _ in false }).count, 3)
        XCTAssertNotNil(document.rowID(showing: LineKey(side: .context, line: 5), layout: .unified))
    }

    @MainActor
    func testWatchesAtomicFileReplacements() async throws {
        let file = root.appendingPathComponent("Notes.md")
        try Data().write(to: file)
        let changed = expectation(description: "Document saved")
        let watcher = FileWatcher(root: root, file: file.lastPathComponent, latency: 0.05) {
            changed.fulfill()
        }
        defer { withExtendedLifetime(watcher) {} }
        try Data("# New".utf8).write(to: file, options: .atomic)
        await fulfillment(of: [changed], timeout: 5)
    }

    @MainActor
    private func visibleOutline(_ view: NSView) -> NSOutlineView? {
        guard !view.isHidden else { return nil }
        if let outline = view as? NSOutlineView { return outline }
        for child in view.subviews {
            if let outline = visibleOutline(child) { return outline }
        }
        return nil
    }

    @MainActor
    func testSidebarTransfersFocusBeforeHidingTheOldList() throws {
        final class FocusWindow: NSWindow {
            var directTransfers = 0

            override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
                if let old = firstResponder as? NSOutlineView, let next = responder as? NSOutlineView,
                   old !== next, !old.isHiddenOrHasHiddenAncestor, !next.isHiddenOrHasHiddenAncestor {
                    directTransfers += 1
                }
                return super.makeFirstResponder(responder)
            }
        }

        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: library)
        let panes = FileListPanes()
        let handle = WindowHandle()
        func list(_ showAll: Bool) -> FileListView {
            FileListView(model: model, handle: handle, panes: panes, showAll: showAll)
        }
        let window = FocusWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: list(false))
        view.frame = NSRect(x: 0, y: 0, width: 280, height: 400)
        window.contentView?.addSubview(view)
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        let changes = try XCTUnwrap(visibleOutline(view))
        XCTAssertTrue(window.makeFirstResponder(changes))
        view.rootView = list(true)
        view.layoutSubtreeIfNeeded()
        let files = try XCTUnwrap(visibleOutline(view))
        XCTAssertTrue(files !== changes)
        XCTAssertTrue(window.firstResponder === files)
        view.rootView = list(false)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.firstResponder === changes)
        XCTAssertEqual(window.directTransfers, 2)

        let editor = NSTextView(frame: NSRect(x: 280, y: 0, width: 320, height: 400))
        window.contentView?.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        view.rootView = list(true)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(visibleOutline(view) === files)
        XCTAssertTrue(window.firstResponder === editor)
    }

    @MainActor
    func testExpandingAndReadingAFolderInTheSidebar() async throws {
        _ = NSApplication.shared
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appendingPathComponent("Note.md")
        try Data("# First".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        let initial = SidebarTab.initial
        await model.open(.folder(root))
        XCTAssertEqual(model.sidebarVisibility, .all)
        XCTAssertEqual(model.sidebarTab, .files)
        XCTAssertEqual(SidebarTab.initial, initial)
        XCTAssertFalse(model.isRepository)
        let view = NSHostingView(rootView: SidebarView(model: model, handle: WindowHandle()))
        view.frame = NSRect(x: 0, y: 0, width: 280, height: 500)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        let outline = try XCTUnwrap(visibleOutline(view))
        XCTAssertEqual(outline.numberOfRows, 1)
        outline.expandItem(try XCTUnwrap(outline.item(atRow: 0)))
        for _ in 0..<100 where outline.numberOfRows != 2 {
            try await Task.sleep(for: .milliseconds(20))
            view.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(outline.numberOfRows, 2)
        guard outline.numberOfRows == 2 else { return }
        outline.selectRowIndexes([1], byExtendingSelection: false)
        XCTAssertEqual(model.selection, "docs/Note.md")
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.rendered?.added, 0)
        XCTAssertEqual(model.rendered?.removed, 0)
        XCTAssertTrue(model.rendered?.rawText.contains("# First") == true)
        try Data("# Updated".utf8).write(to: file, options: .atomic)
        for _ in 0..<150 where model.rendered?.rawText.contains("# Updated") != true {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.rendered?.rawText.contains("# Updated") == true)
    }

    @MainActor
    func testFileSidebarRevealsSiblingsAndKeepsNotesWithEachFile() async throws {
        _ = NSApplication.shared
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        try Data("# First".utf8).write(to: first)
        try Data("# Second".utf8).write(to: second)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(first))
        XCTAssertEqual(model.sidebarVisibility, .detailOnly)
        XCTAssertNil(model.folderTree)
        let store = model.annotationStore
        model.sidebarVisibility = .all
        model.browseFolder()
        for _ in 0..<100 where model.folderTree?.count != 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.folderTree?.map(\.path), ["First.md", "Second.md"])
        XCTAssertEqual(model.selection, "First.md")
        XCTAssertTrue(model.annotationStore === store)
        model.beginEditing(NoteAnchor(path: "First.md"))
        model.editorDraft.text = "For the first file"
        let tab = RepoTab.preview(in: .file(first), file: "Second.md")
        await model.open(tab.target, select: tab.file)
        XCTAssertEqual(model.sidebarVisibility, .all)
        XCTAssertEqual(model.target, .file(second))
        XCTAssertEqual(model.selection, "Second.md")
        XCTAssertEqual(model.annotationStore?.root, second)
        XCTAssertTrue(model.annotations.isEmpty)
        XCTAssertEqual(store?.annotations.map(\.text), ["For the first file"])
        model.sidebarVisibility = .detailOnly
        XCTAssertEqual(model.selection, "Second.md")
        XCTAssertTrue(model.hasAnnotationsPane)
    }

    @MainActor
    func testGitSidebarVisibilityIsIndependentOfTheOpenDiff() async throws {
        _ = NSApplication.shared
        try initializeRepository()
        try Data("let x = 1".utf8).write(to: root.appendingPathComponent("New.swift"))
        let main = RepoModel(annotationLibrary: library)
        await main.open(.repository(root))
        XCTAssertEqual(main.sidebarVisibility, .all)
        let detached = RepoModel(annotationLibrary: library)
        await detached.open(.repository(root), select: "New.swift")
        XCTAssertEqual(detached.sidebarVisibility, .detailOnly)
        XCTAssertTrue(detached.annotationStore === main.annotationStore)
        let tab = main.sidebarTab
        main.sidebarVisibility = .detailOnly
        detached.sidebarVisibility = .all
        XCTAssertEqual(main.sidebarVisibility, .detailOnly)
        XCTAssertEqual(main.sidebarTab, tab)
        XCTAssertEqual(detached.selection, "New.swift")
        XCTAssertEqual(detached.sidebarTab, .files)
        XCTAssertTrue(detached.isRepository)
        XCTAssertTrue(detached.hasAnnotationsPane)
    }

    @MainActor
    func testDocumentHasItsOwnNotesAndNoGitState() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Note.md")
        try Data("# Hello\r\n\r\nParagraph".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(try OpenTarget.resolve(file))
        XCTAssertEqual(model.root?.path, root.path)
        XCTAssertEqual(model.toolbarTitle, "Note.md")
        XCTAssertNil(model.folderTree)
        XCTAssertTrue(model.hasAnnotationsPane)
        XCTAssertTrue(model.worktrees.isEmpty)
        XCTAssertTrue(model.changes.isEmpty)
        XCTAssertNil(model.blameRows)
        XCTAssertEqual(model.annotationStore?.root.path, file.path)
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        let key = LineKey(side: .context, line: 3)
        XCTAssertEqual(model.rendered?.lineTexts[key], "Paragraph")
        model.beginEditing(NoteAnchor(path: "Note.md", key: key))
        model.editorDraft.text = "Check"
        model.saveEditing()
        XCTAssertTrue(model.hasAnnotationsPane)
        try Data("# Hello\n\nIntro\n\nParagraph".utf8).write(to: file, options: .atomic)
        await model.refresh()
        for _ in 0..<100 where model.annotations.first?.key?.line != 5 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.annotationsMarkdown, "## Note.md:5\nCheck\n")
    }

    func testXMLGrammarAndExtensions() throws {
        for ext in ["xml", "gpx", "TCX", "kml", "svg", "plist", "xsd", "xsl", "xslt", "xhtml"] {
            XCTAssertEqual(SyntaxLanguage.detect(path: "folder/file." + ext), .xml, ext)
        }
        XCTAssertEqual(SyntaxLanguage.detect(path: "index.html"), .html)
        let line = #"<trkpt lat="48.1" lon="11.5"/>"#
        let runs = try XCTUnwrap(syntaxHighlighter.lineTokens(for: line, language: .xml)?.first)
        func scope(at column: Int) -> String? {
            runs.first { $0.range.contains(column) }.map { syntaxHighlighter.scopeName($0.scope) }
        }
        XCTAssertEqual(scope(at: 1), "tag")
        XCTAssertEqual(scope(at: 7), "attribute")
        XCTAssertEqual(scope(at: 12), "string")
    }

    @MainActor
    func testStandaloneGPXUsesExtensionEvenWithXMLDeclaration() async throws {
        _ = NSApplication.shared
        let text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Hoot">
          <trk><trkseg><trkpt lat="48.1" lon="11.5"/></trkseg></trk>
        </gpx>
        """
        for ext in ["GPX", "txt"] {
            let file = root.appendingPathComponent("Track." + ext)
            try Data(text.utf8).write(to: file)
            let model = RepoModel(annotationLibrary: library)
            await model.open(try OpenTarget.resolve(file))
            for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
            let row = try XCTUnwrap(model.rendered?.unified.first { $0.key?.line == 3 })
            let colors = row.text.runs.compactMap { $0.swiftUI.foregroundColor }
            if ext == "GPX" { XCTAssertGreaterThan(Set(colors).count, 1) }
            else { XCTAssertTrue(colors.isEmpty) }
        }
    }

    @MainActor
    func testPatchHighlightingUsesDocumentLinesForFindCopyAndNotes() async throws {
        _ = NSApplication.shared
        let text = """
        --- a/first.txt
        +++ b/first.txt
        @@ -9 +7 @@
        -A red owl
        +A green owl
        --- a/second.txt
        +++ b/second.txt
        @@ -9 +7 @@
        -Another line
        +Replacement
        """
        for ext in ["diff", "PATCH"] {
            let file = root.appendingPathComponent("Review." + ext)
            try (text + "\n").write(to: file, atomically: true, encoding: .utf8)
            let model = RepoModel(annotationLibrary: library)
            await model.open(.file(file))
            for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
            let diff = try XCTUnwrap(model.rendered)
            XCTAssertEqual(diff.unified.map(\.id), Array(0..<10))
            XCTAssertEqual(diff.unified.filter { $0.kind == .removed }.map { $0.key?.line }, [4, 9])
            XCTAssertEqual(diff.unified.filter { $0.kind == .added }.map { $0.key?.line }, [5, 10])
            let changed = try XCTUnwrap(diff.unified.first { $0.kind == .added })
            XCTAssertGreaterThan(changed.text.runs.count, 1)
            let key = try XCTUnwrap(changed.key)
            model.lineMouseDown(LineTarget(path: file.lastPathComponent, key: key, rowID: changed.id, column: 0))
            XCTAssertEqual(model.markedCode, "+A green owl")
            model.beginEditing(NoteAnchor(path: file.lastPathComponent, key: key))
            model.editorDraft.text = "Check"
            model.saveEditing()
            XCTAssertEqual(model.annotationsMarkdown, "## \(file.lastPathComponent):5\nCheck\n")
            model.find.setContent([FindFile(id: file.lastPathComponent, diff: diff, layout: .unified)])
            model.find.show()
            model.find.query = "second.txt"
            XCTAssertEqual(model.find.matches.map { $0.slot.row }, [5, 6])
        }
    }

    @MainActor
    func testSidebarDoesNotAddHorizontalScrollRangeToShortLines() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Short.swift")
        try Data(String(repeating: "let x = 1\n", count: 100).utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "wrapLines")
        prefs.set(true, forKey: AnnotationsPane.collapsedKey)
        let host = NSHostingController(rootView: ContentView(model: model, handle: WindowHandle())
            .defaultAppStorage(prefs))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 900, height: 600))
        defer { window.contentViewController = nil }
        func codeScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.hasHorizontalScroller,
               scroll.bounds.width > 400 { return scroll }
            return view.subviews.compactMap { codeScroll(in: $0) }.first
        }
        for _ in 0..<100 where codeScroll(in: host.view) == nil {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let scroll = try XCTUnwrap(codeScroll(in: host.view))
        let document = try XCTUnwrap(scroll.documentView)
        for style in [NSScroller.Style.legacy, .overlay] {
            scroll.scrollerStyle = style
            for hidden in [false, true] {
                model.sidebarVisibility = hidden ? .detailOnly : .all
                // AppKit may extend the clip under the sidebar and inset the document instead.
                var visibleWidth: CGFloat = 0
                for _ in 0..<80 {
                    try await Task.sleep(for: .milliseconds(10))
                    host.view.layoutSubtreeIfNeeded()
                    let insets = scroll.contentInsets
                    visibleWidth = scroll.contentSize.width - insets.left - insets.right
                    if (hidden ? visibleWidth > 860 : visibleWidth < 710),
                       abs(visibleWidth - document.frame.width) < 1 { break }
                }
                XCTAssertTrue(hidden ? visibleWidth > 860 : visibleWidth < 710)
                XCTAssertEqual(document.frame.width, visibleWidth, accuracy: 1)
            }
        }
    }

    @MainActor
    func testUnwrappedCodeOnlyScrollsSidewaysWhenItOverflows() async throws {
        let code = String(repeating: "let value = 42\n", count: 100) + "// " + String(repeating: "a", count: 90)
        try await checkScrolling("Example.swift", text: code)
    }

    @MainActor
    func testLastPatchLineRemainsVisibleAfterResizing() async throws {
        let header = "diff --git a/test b/test\nindex abc..def 100644\n--- a/test\n+++ b/test\n"
        let longLine = "-" + String(repeating: "a", count: 90)
        let hunk = "@@ -1,8 +1,8 @@\n" + String(repeating: " context\n", count: 7) + longLine + "\n+after\n"
        let end = "@@ -1 +1,2 @@\n context\n+Last change"
        let patch = header + String(repeating: hunk, count: 5) + end
        try await checkScrolling("Review.diff", text: patch + "\n")
        try await checkScrolling("Long.diff", text: header + String(repeating: hunk, count: 60) + end)
    }

    @MainActor
    private func checkScrolling(_ name: String, text: String) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "wrapLines")
        let file = root.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        let host = NSHostingView(rootView: DiffDetailView(model: model, mode: .unified, showsFileList: false)
            .defaultAppStorage(prefs))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 440),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { scrollView(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(scrollView(in: host))
        let content = try XCTUnwrap(scroll.documentView)
        let last = try XCTUnwrap(model.rendered?.unified.last)
        XCTAssertEqual(last.key?.line, text.split(separator: "\n").count)
        let slot = LineSlot(path: file.lastPathComponent, rowID: last.id, column: 0)
        let sizes: [(CGFloat, NSScroller.Style)] = [
            (1100, .legacy), (420, .legacy), (420, .overlay), (420, .legacy),
            (1100, .legacy), (1100, .overlay), (420, .overlay), (1100, .overlay)
        ]
        for (width, style) in sizes {
            scroll.scrollerStyle = style
            window.setContentSize(NSSize(width: width, height: 440))
            let narrow = width == 420
            for _ in 0..<50 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                if content.frame.height > scroll.contentSize.height,
                   (narrow ? content.frame.width > scroll.contentSize.width + 1
                               : abs(content.frame.width - scroll.contentSize.width) <= 1) { break }
            }
            XCTAssertGreaterThan(content.frame.height, scroll.contentSize.height)
            let overflow = content.frame.width - scroll.contentSize.width
            XCTAssertEqual(overflow > 1, narrow)
            if !narrow {
                XCTAssertEqual(content.frame.width, scroll.contentSize.width, accuracy: 1)
            }
            if style == .legacy {
                XCTAssertEqual(scroll.hasHorizontalScroller && scroll.horizontalScroller?.isHidden == false, narrow)
            }
            if narrow {
                let bar = try XCTUnwrap(scroll.horizontalScroller)
                XCTAssertTrue(scroll.hasHorizontalScroller)
                XCTAssertGreaterThan(bar.frame.width, 0)
                XCTAssertLessThan(bar.knobProportion, 1)
                if style == .legacy {
                    XCTAssertGreaterThan(bar.frame.height, 0)
                    XCTAssertGreaterThanOrEqual(bar.frame.minY, scroll.contentView.frame.maxY)
                    XCTAssertLessThanOrEqual(bar.frame.maxY, scroll.bounds.maxY)
                }
                scroll.contentView.scroll(to: NSPoint(x: overflow, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                XCTAssertEqual(scroll.documentVisibleRect.maxX, content.frame.maxX, accuracy: 1)
                XCTAssertEqual(bar.doubleValue, 1, accuracy: 0.01)
            } else {
                XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
            }
            // Check the rendered last row against the visible clip, including any overlay.
            // The lazy stack refines its estimated height as new rows enter the viewport.
            var stableHeight: CGFloat?
            for _ in 0..<20 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: content.frame.height - scroll.contentSize.height))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
                if stableHeight == content.frame.height, abs(scroll.documentVisibleRect.maxY - content.frame.height) < 1,
                   model.lineFrames[slot] != nil { break }
                stableHeight = content.frame.height
            }
            XCTAssertEqual(scroll.documentVisibleRect.maxY, content.frame.height, accuracy: 1)
            let row = try XCTUnwrap(model.lineFrames[slot]?.frame)
            let visible = scroll.documentVisibleRect
            let overlay = style == .overlay && narrow ? (scroll.horizontalScroller?.frame.height ?? 0) : 0
            XCTAssertGreaterThanOrEqual(row.minY, visible.minY)
            let gap = visible.maxY - row.maxY
            let context = "\(name), width \(width), style \(style)"
            XCTAssertGreaterThanOrEqual(gap, max(1, overlay - 0.5), context)
            XCTAssertLessThanOrEqual(gap, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay) + 1, context)
        }
    }

    @MainActor
    func testCodeEditorHintClearsTheVerticalScroller() async throws {
        try await checkEditorInset(fileName: "Example.swift", wrap: false)
        try await checkEditorInset(fileName: "Example.swift", wrap: true)
    }

    @MainActor
    func testCenteredMarkdownEditorKeepsItsInset() async throws {
        try await checkEditorInset(fileName: "Example.md")
    }

    @MainActor
    func testFullWidthMarkdownEditorKeepsItsInset() async throws {
        try await checkEditorInset(fileName: "Example.md", fullWidth: true)
    }

    @MainActor
    private func checkEditorInset(fileName: String, wrap: Bool = false, fullWidth: Bool = false) async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent(fileName)
        let markdown = file.pathExtension == "md"
        let centered = markdown && !fullWidth
        let text = String(repeating: markdown ? "A paragraph.\n\n" : "let value = 42\n", count: 60)
        try text.write(to: file, atomically: true, encoding: .utf8)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.rendered?.markdown != nil, markdown)
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(wrap, forKey: "wrapLines")
        prefs.set(fullWidth, forKey: MarkdownRenderer.fullWidthKey)
        let host = NSHostingView(rootView: DiffDetailView(model: model, mode: .unified, showsFileList: false)
            .defaultAppStorage(prefs))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        model.beginEditing(NoteAnchor(path: fileName, key: LineKey(side: .context, line: 1)))
        for _ in 0..<50 where model.editorDraft.panel == nil || !(window.firstResponder is NSTextView) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let panel = try XCTUnwrap(model.editorDraft.panel)
        let scroll = try XCTUnwrap(panel.enclosingScrollView)
        // The text view and the keyboard hint share the same trailing edge.
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        let document = try XCTUnwrap(scroll.documentView)
        for style in [NSScroller.Style.overlay, .legacy] {
            scroll.scrollerStyle = style
            let bar = try XCTUnwrap(scroll.verticalScroller)
            for _ in 0..<30 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                if centered {
                    if panel.frame.width < document.frame.width { break }
                } else if abs(field.convert(field.bounds, to: bar).maxX + 12) < 1 { break }
            }
            let gap = -field.convert(field.bounds, to: bar).maxX
            XCTAssertGreaterThan(document.frame.height, scroll.contentSize.height)
            if centered {
                XCTAssertLessThan(panel.frame.width, document.frame.width)
                XCTAssertEqual(gap, field.convert(field.bounds, to: document).minX, accuracy: 1)
                XCTAssertEqual(panel.bounds.maxX - field.convert(field.bounds, to: panel).maxX, 12, accuracy: 1)
            } else {
                XCTAssertEqual(gap, 12, accuracy: 1, "wrap: \(wrap), style: \(style)")
            }
        }
    }

    @MainActor
    func testStandaloneFileAnnotationToolbarTogglesEditor() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Note.swift")
        try Data("let value = 42\n".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        let handle = WindowHandle()
        let host = NSHostingController(rootView: ContentView(model: model, handle: handle)
            .annotationEditorEvents(model: model, handle: handle))
        let window = NSWindow(contentViewController: host)
        handle.window = window
        window.setContentSize(NSSize(width: 1200, height: 600))
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentViewController = nil }
        for _ in 0..<50 where window.toolbar?.items.contains(where: { $0.label == "Annotate File" }) != true {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        func click() async throws {
            window.displayIfNeeded()
            let item = try XCTUnwrap(window.toolbar?.items.first { $0.label == "Annotate File" })
            let view = try XCTUnwrap(item.view)
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            let before = model.editing
            NSApp.sendEvent(try event(.leftMouseDown))
            XCTAssertEqual(model.editing, before, "Mouse-down must leave the toggle to the button.")
            NSApp.sendEvent(try event(.leftMouseUp))
            for _ in 0..<50 where model.editing == before {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let anchor = NoteAnchor(path: file.lastPathComponent)
        try await click()
        XCTAssertEqual(model.editing?.note.anchor, anchor)
        try await click()
        XCTAssertNil(model.editing)
        XCTAssertTrue(model.annotations.isEmpty)
        try await click()
        XCTAssertEqual(model.editing?.note.anchor, anchor)
        model.editorDraft.text = "Review this"
        try await click()
        XCTAssertNil(model.editing)
        XCTAssertEqual(model.annotation(at: anchor)?.text, "Review this")
        try await click()
        XCTAssertEqual(model.editing?.note.anchor, anchor)
        XCTAssertEqual(model.editorDraft.text, "Review this")
    }

    @MainActor
    func testAnnotationToolbarBadgeFollowsHiddenPane() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Note.swift")
        try Data("let value = 42\n".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.folder(root), select: file.lastPathComponent)
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(true, forKey: AnnotationsPane.collapsedKey)
        let host = NSHostingController(rootView: ContentView(model: model, handle: WindowHandle())
            .defaultAppStorage(prefs))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 600))
        defer { window.contentViewController = nil }
        func checkBadge(_ expected: String?, line: UInt = #line) async throws {
            for _ in 0..<50 {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                if let button = window.toolbar?.items.first(where: { $0.label == "Show Annotations" }),
                   button.badge?.text == expected { return }
            }
            let button = try XCTUnwrap(window.toolbar?.items.first { $0.label == "Show Annotations" })
            XCTAssertEqual(button.badge?.text, expected, line: line)
        }

        model.annotations = [Annotation(path: "Other.swift", text: "Other file")]
        try await checkBadge(nil)
        model.annotations.append(Annotation(path: file.lastPathComponent, text: "Review this"))
        try await checkBadge("1")
        model.annotations.append(Annotation(path: file.lastPathComponent, key: LineKey(side: .context, line: 1),
                                            text: "Check this line"))
        try await checkBadge("2")
        prefs.set(false, forKey: AnnotationsPane.collapsedKey)
        try await checkBadge(nil)
        prefs.set(true, forKey: AnnotationsPane.collapsedKey)
        try await checkBadge("2")
        model.annotations.removeAll()
        try await checkBadge(nil)
    }

    func testFileMenuGroupsFilesByFolderInListOrder() {
        func file(_ path: String) -> FileChange { FileChange(status: "M", path: path, oldPath: nil) }
        let files = ["Docs/a.md", "Sources/App/b.swift", "Sources/App/c.swift", "README.md"].map(file)
        XCTAssertEqual(FileJumpMenu.groups(files), [
            .init(folder: "Docs", files: [files[0]]),
            .init(folder: "Sources/App", files: [files[1], files[2]]),
            .init(folder: "", files: [files[3]]),
        ])
    }

    @MainActor
    func testFileMenuChecksTheShownFileAndBadgesChangedOnes() throws {
        let files = [FileChange(status: "M", path: "Sources/a.swift", oldPath: nil),
                     FileChange(status: "?", path: "Sources/b.swift", oldPath: nil),
                     FileChange(status: "M", path: "README.md", oldPath: nil)]
        let menu = FileJumpMenu.menu(files: files, current: "Sources/b.swift", badges: true, target: nil)
        // A header, a separator or the file an item goes to.
        XCTAssertEqual(menu.items.map { $0.representedObject as? String ?? $0.title },
                       ["Sources", "Sources/a.swift", "Sources/b.swift", "", "README.md"])
        XCTAssertEqual(menu.items.filter { $0.state == .on }.map { $0.representedObject as? String },
                       ["Sources/b.swift"])
        // The rows draw themselves; the titles stay, for VoiceOver and for typing a name.
        XCTAssertEqual(menu.items.map(\.title), ["Sources", "a.swift", "b.swift", "", "README.md"])
        let rows = menu.items.compactMap { $0.view as? FileMenuRow }
        XCTAssertEqual(rows.map(\.badge), ["M", "U", "M"])
        XCTAssertEqual(rows.map(\.checked), [false, true, false])

        let plain = FileJumpMenu.menu(files: files, current: nil, badges: false, target: nil)
        XCTAssertTrue(plain.items.compactMap { $0.view as? FileMenuRow }.allSatisfy { $0.badge == nil && !$0.checked })
    }

    /// A space before them would push the buttons away from the edge of a full-screen window.
    @MainActor
    func testSidebarButtonsStartTheToolbar() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Note.swift")
        try Data("let value = 42\n".utf8).write(to: file)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.folder(root))
        let host = NSHostingController(rootView: ContentView(model: model, handle: WindowHandle()))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1200, height: 600))
        defer { window.contentViewController = nil }
        for _ in 0..<50 where window.toolbar?.items.contains(where: { $0.label == "Hide Sidebar" }) != true {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let items = try XCTUnwrap(window.toolbar?.items)
        let separator = try XCTUnwrap(items.firstIndex { $0.itemIdentifier.rawValue.contains("splitViewSeparator") })
        XCTAssertEqual(items[..<separator].map(\.label), ["Hide Sidebar", "Open File or Folder"])
    }

    @MainActor
    func testDetachedFileShowsItsOwnNotesAndFullWidthEditor() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Short.swift")
        try String(repeating: "let x = 1\n", count: 60).write(to: file, atomically: true, encoding: .utf8)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.folder(root), select: file.lastPathComponent)
        XCTAssertEqual(model.sidebarVisibility, .detailOnly)
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "wrapLines")
        let paneHeight = 175.0
        prefs.set(paneHeight, forKey: "annotationsPaneHeight")
        prefs.set(true, forKey: AnnotationsPane.collapsedKey)
        let host = NSHostingView(rootView: ContentView(model: model, handle: WindowHandle())
            .defaultAppStorage(prefs))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        XCTAssertTrue(model.hasAnnotationsPane)
        let other = Annotation(path: "Other.swift", text: "Other file")
        model.annotations = [other]
        XCTAssertTrue(model.paneAnnotations.isEmpty)
        let anchor = NoteAnchor(path: file.lastPathComponent, key: LineKey(side: .context, line: 1))
        model.beginEditing(anchor)
        // The panel initially spans the window until AppKit reports the scrollbar width.
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
            if let panel = model.editorDraft.panel, let scroll = panel.enclosingScrollView,
               scroll.contentSize.width > 950, abs(panel.frame.width - scroll.contentSize.width) <= 1 { break }
        }
        let panel = try XCTUnwrap(model.editorDraft.panel)
        let scroll = try XCTUnwrap(panel.enclosingScrollView)
        XCTAssertEqual(panel.frame.width, scroll.contentSize.width, accuracy: 1)
        // Hiding the bar returns its entire height, including the header, to the document.
        XCTAssertEqual(scroll.frame.height, host.frame.height, accuracy: 1)
        for hidden in [false, true] {
            prefs.set(hidden, forKey: AnnotationsPane.collapsedKey)
            let expected = host.frame.height - (hidden ? 0 : paneHeight)
            for _ in 0..<50 where abs(scroll.frame.height - expected) > 1 {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            XCTAssertEqual(scroll.frame.height, expected, accuracy: 1)
            XCTAssertTrue(model.editorDraft.panel === panel)
        }
        model.editorDraft.text = "Review this"
        model.saveEditing()
        XCTAssertEqual(model.paneAnnotations.map(\.text), ["Review this"])
        XCTAssertEqual(model.annotationsMarkdown, "## Short.swift:1\nReview this\n")
        XCTAssertTrue(model.annotations.contains(other))
    }

    @MainActor
    func testReopeningStandaloneFileRestoresAnnotationPane() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Read.md")
        try Data("Paragraph".utf8).write(to: file)
        let key = LineKey(side: .context, line: 1)
        let anchor = NoteAnchor(path: file.lastPathComponent, key: key)
        do {
            let first = RepoModel(annotationLibrary: library)
            await first.open(.file(file))
            for _ in 0..<100 where first.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
            first.beginEditing(anchor)
            first.editorDraft.text = "Review this"
            first.saveEditing()
            XCTAssertTrue(first.hasAnnotationsPane)
        }

        let reopened = RepoModel(annotationLibrary: library)
        await reopened.open(.file(file))
        XCTAssertTrue(reopened.hasAnnotationsPane)
        let note = try XCTUnwrap(reopened.annotation(at: anchor))
        reopened.reveal(note)
        XCTAssertEqual(reopened.scrollRequest?.key, key)
        reopened.beginEditing(anchor)
        XCTAssertEqual(reopened.editorDraft.text, "Review this")
        reopened.editorDraft.text = "Updated"
        reopened.saveEditing()
        XCTAssertEqual(reopened.annotationsMarkdown, "## Read.md:1\nUpdated\n")
        reopened.removeAnnotation(note)
        XCTAssertTrue(reopened.hasAnnotationsPane)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Paragraph")
    }

    func testDocumentLineNumbersAndBinaryFiles() throws {
        let file = root.appendingPathComponent("Example")
        try "First\n\n+ literal\n- literal".write(to: file, atomically: true, encoding: .utf8)
        let diff = try DiffParser.parse(FileContents(file).raw)
        let lines = DiffParser.lineTexts(diff)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[LineKey(side: .context, line: 3)], "+ literal")
        XCTAssertEqual(lines[LineKey(side: .context, line: 4)], "- literal")
        try Data([0, 1, 2]).write(to: file)
        XCTAssertTrue(try DiffParser.parse(FileContents(file).raw).isBinary)
        try Data().write(to: file)
        XCTAssertEqual(try FileContents(file).raw, "")
    }
}
