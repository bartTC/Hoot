import AppKit
import SwiftUI
import XCTest
@testable import Hoot

final class CanvasTests: XCTestCase {
    func testIndexUsesHalfOpenRowBounds() {
        var index = CanvasIndex()
        let id = PageRowID(path: "notes.md", row: 1)
        index.append(9.5, id: nil)
        index.append(20, id: id)
        index.append(12, id: nil)
        XCTAssertEqual(index.height, 42)
        XCTAssertEqual(index.positions[id], 1)
        XCTAssertEqual(index.rows(in: CGRect(x: 0, y: 10, width: 10, height: 20)), 1..<2)
        XCTAssertEqual(index.first(at: 42), 3)
        XCTAssertEqual(index.first(at: -1), 0)
        index.resize(1, to: 7.25)
        XCTAssertEqual(index.edges, [0, 10, 18, 30])
        XCTAssertEqual(index.positions[id], 1)
    }

    @MainActor
    func testUnicodeWrapCoversEveryCharacter() async {
        let source = "café 👩🏻‍💻 hello 世界 e\u{301}"
        let block = CanvasText(AttributedString(source), font: .systemFont(ofSize: 14), color: .labelColor, wrap: 18)
        XCTAssertGreaterThan(block.lines.count, 1)
        var start = 0
        for line in block.lines {
            XCTAssertEqual(line.range.location, start)
            XCTAssertGreaterThan(line.range.length, 0)
            start = NSMaxRange(line.range)
        }
        XCTAssertEqual(start, source.utf16.count)
    }

    @MainActor
    func testSyntaxColorsSurviveShaping() async throws {
        var source = AttributedString("let")
        source.foregroundColor = Color(nsColor: .red)
        source += AttributedString(" x = 1")
        let block = CanvasText(source, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                               color: .black, wrap: 300)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.translateBy(x: 0, y: 32)
        context.scaleBy(x: 1, y: -1)
        block.draw(at: .zero, in: context)
        graphics.flushGraphics()
        var red = 0, black = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
                if color.redComponent > 0.8 && color.greenComponent < 0.2 { red += 1 }
                if color.redComponent < 0.2 && color.greenComponent < 0.2 { black += 1 }
            }
        }
        XCTAssertGreaterThan(red, 0)
        XCTAssertGreaterThan(black, 0)
    }

    private func file(_ path: String, _ source: String) throws -> CommitFile {
        let lines = source.components(separatedBy: "\n")
        let raw = "@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+\($0)\n" }.joined()
        var diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
        if path.hasSuffix(".md") {
            diff.markdown = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: source,
                                                                    style: .init(tabWidth: 4, dark: false)))
        }
        return CommitFile(change: FileChange(status: "A", path: path, oldPath: nil), diff: diff)
    }

    @MainActor
    private func page(_ files: [CommitFile], model: RepoModel, reader: CanvasReader,
                      collapsed: Set<String> = [], commit: RenderedCommit? = nil, wrap: Bool = true) -> CoreTextPage {
        CoreTextPage(model: model, find: model.find, files: files, commit: commit, collapsed: collapsed,
                     contextLines: 3, reader: reader, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                     lineHeight: 1.3, gutter: 40, markdownGutter: 40, theme: BuiltinThemes.xcodeLight,
                     wrap: wrap, limit: 520) { file in
            AnyView(DiffFileHeader(file: file, collapsed: collapsed.contains(file.id), toggle: {}))
        }
    }

    @MainActor
    private func window<V: View>(_ host: NSHostingView<V>) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor
    func testMixedCanvasDrawingAndNavigation() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let source = """
        # Review changes

        Here is **bold**, *italic*, ~~removed~~ and `inline code`.

        - First item
        - Second item

        > A quotation.

        ```swift
        let value = 42
        ```

        | Name | Value |
        | ---- | ----- |
        | Code | Swift |

        """ + (0..<300).map { "\nParagraph \($0). " + String(repeating: "Another word. ", count: $0 % 12) + "\n" }.joined()
        let files = try [file("test.swift", "let value = 42\nprint(value)"), file("test.md", source)]
        let host = NSHostingView(rootView: page(files, model: model, reader: reader))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        let height = scroll.index.height
        XCTAssertGreaterThan(scroll.index.count, 300)
        XCTAssertEqual(scroll.surface.frame.size, scroll.contentView.bounds.size)
        try capture(host, name: "mixed")
        XCTAssertGreaterThan(scroll.surface.lastDrawCount, 0)
        XCTAssertLessThan(scroll.surface.lastDrawCount, 40)
        guard case .line(let original) = scroll.index[200].kind else { return XCTFail("Expected paragraph") }
        let id = try XCTUnwrap(scroll.index[200].id)
        scroll.reveal(id, anchor: .leading)
        XCTAssertTrue(scroll.index.rows(in: scroll.contentView.bounds).contains(200))
        XCTAssertEqual(scroll.surface.frame.origin, scroll.contentView.bounds.origin)
        XCTAssertEqual(scroll.index.height, height)
        window.setContentSize(NSSize(width: 455, height: 640))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(scroll.index.height, height)
        XCTAssertTrue(scroll.index.rows(in: scroll.contentView.bounds).contains(200))
        window.setContentSize(NSSize(width: 900, height: 640))
        host.layoutSubtreeIfNeeded()
        guard case .line(let restored) = scroll.index[200].kind else { return XCTFail("Expected paragraph") }
        XCTAssertTrue(restored.text === original.text)
        XCTAssertEqual(scroll.index.height, height)
        host.rootView = page(files, model: model, reader: reader, collapsed: ["test.md"])
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(scroll.index.position(of: id))
        XCTAssertLessThan(scroll.index.height, 200)
    }

    @MainActor
    func testOffscreenCodeIsShapedOnDemand() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let code = try file("test.swift", (0..<500).map { "let value\($0) = \($0)" }.joined(separator: "\n"))
        let host = NSHostingView(rootView: page([code], model: model, reader: reader))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        model.find.setContent([FindFile(id: code.id, diff: code.diff, layout: .unified)])
        model.find.show()
        model.find.query = "value314"
        let match = try XCTUnwrap(model.find.currentMatch)
        let id = PageRowID(path: match.slot.file, row: match.slot.row)
        let i = try XCTUnwrap(scroll.index.position(of: id))
        guard case .line(let line) = scroll.index[i].kind else { return XCTFail("Expected code") }
        XCTAssertTrue(line.text.lines.isEmpty)
        let height = scroll.index.height
        scroll.reveal(id, anchor: .leading)
        host.layoutSubtreeIfNeeded()
        try capture(host, name: "find")
        XCTAssertEqual(line.text.lines.count, 1)
        XCTAssertEqual(scroll.index.height, height)
        XCTAssertEqual(model.find.highlights(in: match.slot), [4..<12])
    }

    @MainActor
    func testCommitFileMenuUsesCommitPathsAndChecksTheHeaderFile() throws {
        _ = NSApplication.shared
        let files = try [file("A/Note.swift", "let a = 1"), file("B/Note.swift", "let b = 2")]
        func commit(_ files: [CommitFile]) -> RenderedCommit {
            RenderedCommit(hash: "abcdef", parents: [], author: "Test", email: "", date: .now,
                           subject: "Change files", body: "", files: files)
        }
        let jump = try XCTUnwrap(FileJumpMenu(commit: commit(files), change: files[1].change, pick: { _ in }))
        let menu = jump.makeMenu(nil)
        let items = menu.items.filter { $0.view is FileMenuRow }
        XCTAssertEqual(items.compactMap { $0.representedObject as? String }, ["A/Note.swift", "B/Note.swift"])
        XCTAssertEqual(items.map(\.state), [.off, .on])
        XCTAssertEqual(items.compactMap { ($0.view as? FileMenuRow)?.badge }, ["A", "A"])
        XCTAssertNil(FileJumpMenu(commit: commit([files[0]]), change: files[0].change, pick: { _ in }))
    }

    @MainActor
    func testCommitPageScrollsLongCodeWithoutMovingHeadersSideways() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let files = try [file("first.swift", String(repeating: "wide", count: 100)),
                         file("second.swift", (0..<200).map { "line \($0)" }.joined(separator: "\n"))]
        let commit = RenderedCommit(hash: "abcdef", parents: [], author: "Test", email: "", date: .now,
                                    subject: "Change files", body: "", files: files)
        let host = NSHostingView(rootView: page(files, model: model, reader: reader, commit: commit, wrap: false))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        XCTAssertGreaterThan(scroll.index.edge(1), 40)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        scroll.reveal("second.swift", anchor: .topTrailing)
        host.layoutSubtreeIfNeeded()
        let viewport = scroll.contentView.bounds
        XCTAssertGreaterThan(viewport.minX, 0)
        let first = scroll.index.first(at: viewport.minY)
        XCTAssertEqual(scroll.index[first].path, "second.swift")
        XCTAssertEqual(scroll.index.section(for: "second.swift")?.start, first)
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(document.subviews.contains { $0 !== scroll.surface && $0.frame.origin == viewport.origin })
    }

    @MainActor
    func testSingleDocumentUsesOneGutterAndIntegerScrollTargets() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try (0..<500).map { "line \($0)" }.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        await model.open(.file(url))
        for _ in 0..<100 where model.rendered == nil { try await Task.sleep(for: .milliseconds(20)) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        defaults.register(defaults: [CoreTextPage.key: true, "showLineNumbers": true])
        let host = NSHostingView(rootView: DiffDetailView(model: model, mode: .split, showsFileList: false)
            .defaultAppStorage(defaults))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> CanvasScrollView? {
            if let canvas = view as? CanvasScrollView { return canvas }
            for child in view.subviews {
                if let canvas = find(child) { return canvas }
            }
            return nil
        }
        let scroll = try XCTUnwrap(find(host))
        XCTAssertEqual(scroll.index.count, 500)
        XCTAssertNotNil(scroll.index.first?.id)
        guard case .line(let cell) = scroll.index[300].kind else { return XCTFail("Expected one line") }
        XCTAssertNil(cell.old)
        XCTAssertEqual(cell.new, 301)
        scroll.reveal(try XCTUnwrap(scroll.index[300].id?.row), anchor: .leading)
        XCTAssertTrue(scroll.index.rows(in: scroll.contentView.bounds).contains(300))
    }

    private func modified(_ path: String, from old: String, to new: String) throws -> CommitFile {
        let raw = "@@ -1,3 +1,3 @@\n before\n-\(old)\n+\(new)\n after\n"
        var diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
        if path.hasSuffix(".md") {
            diff.markdown = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: "before\n\(old)\nafter",
                new: "before\n\(new)\nafter", style: .init(tabWidth: 4, dark: false)))
        }
        return CommitFile(change: FileChange(status: "M", path: path, oldPath: nil), diff: diff)
    }

    @MainActor
    private func capture(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["HOOT_CANVAS_CAPTURE"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory + "/\(name).png"))
        }
    }

    @MainActor
    func testCanvasOpensMarkdownWithPaperPreviewOnlyForOrdinaryClicks() async throws {
        _ = NSApplication.shared
        let path = "Notes.md"
        let lines = (1...24).flatMap { ["Paragraph \($0)", ""] }
        let prefix = lines.joined(separator: "\n") + "\n"
        let raw = "@@ -1,49 +1,49 @@\n" + lines.map { " \($0)\n" }.joined() + "-Old\n+New\n"
        var diff = DiffRenderer.render(raw, changeID: path, tabWidth: 4, showHunkHeaders: false)
        diff.markdown = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: prefix + "Old\n",
            new: prefix + "New\n", style: .init(tabWidth: 4, dark: false)))
        let files = try [file("first.swift", "let value = 42"),
                         CommitFile(change: FileChange(status: "M", path: path, oldPath: nil), diff: diff)]
        let tail = try file("last.swift", String(repeating: "let value = 42\n", count: 60))

        for (layout, reduced, shift) in [(DiffMode.unified, false, false), (.split, false, false),
                                         (.unified, true, false), (.split, false, true)] {
            let model = RepoModel(annotationLibrary: AnnotationLibrary())
            let reader = CanvasReader()
            // Exercise a page that first needs a scrollbar mid-animation and one that already scrolls.
            var root = page(layout == .split ? files + [tail] : files, model: model, reader: reader)
            root.layout = layout
            let host = NSHostingView(rootView: root)
            let window = window(host)
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(reader.scroll)
            let first = try XCTUnwrap(scroll.index.section(for: files[0].id)?.file)
            let width = scroll.contentView.bounds.width
            let section = try XCTUnwrap(scroll.index.section(for: path))
            let row = section.start + 1
            guard case .fold(let fold) = scroll.index[row].kind else { return XCTFail("Expected fold") }
            XCTAssertTrue(section.file.overlays.isEmpty)
            let surface = scroll.surface
            surface.reduceMotion = reduced
            let point = surface.convert(CGPoint(x: 450, y: scroll.index.edge(row) + 10), to: nil)
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            surface.mouseDown(with: click)
            surface.mouseUp(with: click)
            if reduced || shift {
                XCTAssertTrue(section.file.overlays.isEmpty)
                XCTAssertTrue(model.unfoldedMarkdown[path]?.contains(shift ? MarkdownFold.allKey : fold.key) == true)
                continue
            }
            XCTAssertNil(model.unfoldedMarkdown[path])
            let preview = try XCTUnwrap(section.file.overlays[1])
            let initial = preview.frame.height
            var heights = Set<CGFloat>()
            for _ in 0..<100 where preview.superview != nil {
                host.layoutSubtreeIfNeeded()
                heights.insert(preview.frame.height)
                if heights.count == 6, ProcessInfo.processInfo.environment["HOOT_CANVAS_CAPTURE"] != nil {
                    try capture(host, name: "paper-\(layout.rawValue)")
                }
                try await Task.sleep(for: .milliseconds(16))
            }
            XCTAssertGreaterThan(heights.count, 2)
            XCTAssertGreaterThan(preview.frame.height, initial)
            XCTAssertLessThanOrEqual(preview.frame.height, scroll.contentView.bounds.height)
            XCTAssertNil(preview.superview)
            XCTAssertNotNil(scroll.index.position(of: PageRowID(path: path, row: fold.rows.lowerBound)))
            if scroll.contentView.bounds.width == width {
                XCTAssertTrue(scroll.index.section(for: files[0].id)?.file === first)
            }
        }
    }

    @MainActor
    func testSplitCodeBlameWrappingAndHitTesting() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let file = try modified("test.swift", from: "let old = 1", to: "let new = " + String(repeating: "12345 + ", count: 13) + "0")
        var root = page([file], model: model, reader: reader)
        root.header = nil
        root.layout = .split
        root.blameWidth = 160
        let host = NSHostingView(rootView: root)
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        let surface = scroll.surface
        XCTAssertEqual(scroll.index.count, 3)
        guard case .split(let left?, let right?) = scroll.index[1].kind else { return XCTFail("Expected a pair") }
        XCTAssertEqual(left.target?.column, 1)
        XCTAssertEqual(right.target?.column, 2)
        XCTAssertGreaterThan(right.height, left.height)
        XCTAssertEqual(scroll.index.edge(2) - scroll.index.edge(1), ceil(right.height))
        XCTAssertFalse(scroll.hasHorizontalScroller)
        let edges = (0...scroll.index.count).map(scroll.index.edge)
        let author = BlameLine(commit: "1234567890", author: "Test Author", date: .now, summary: "Change value")
        let cell = BlameCell(line: author, run: BlameRun(file: file.id, row: 1), startsRun: true, followsRun: false)
        root.blame = [file.id: BlameRows(changeID: file.id, unified: [:], split: [1: cell])]
        host.rootView = root
        model.find.setContent([FindFile(id: file.id, diff: file.diff, layout: .split)])
        model.find.show()
        model.find.query = "new"
        XCTAssertEqual(model.find.currentMatch?.slot.column, 2)
        try capture(host, name: "split")
        XCTAssertEqual((0...scroll.index.count).map(scroll.index.edge), edges)
        func click(_ x: CGFloat) throws {
            let point = surface.convert(CGPoint(x: x, y: edges[1] + 8), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            surface.mouseDown(with: event)
            surface.mouseUp(with: event)
        }
        try click(280)
        XCTAssertEqual(model.mark?.anchor, left.target)
        try click(650)
        XCTAssertEqual(model.mark?.anchor, right.target)
        var truncated = page([file], model: model, reader: reader, wrap: false)
        truncated.header = nil
        truncated.layout = .split
        truncated.blame = root.blame
        truncated.blameWidth = root.blameWidth
        host.rootView = truncated
        try capture(host, name: "truncated")
        XCTAssertLessThan(scroll.index.height, edges.last!)
        XCTAssertFalse(scroll.hasHorizontalScroller)
        let note = Annotation(path: file.id, key: right.target?.key, text: "", lineText: nil)
        model.editing = EditSession(note: note, isNew: true)
        try await Task.sleep(for: .milliseconds(50))
        try capture(host, name: "editor")
        XCTAssertEqual(scroll.index.count, 4)
        guard case .hosted = scroll.index[2].kind else { return XCTFail("Expected inline editor") }
        XCTAssertGreaterThan(scroll.index.edge(3) - scroll.index.edge(2), 40)
        model.editing = nil
        try click(45)
        XCTAssertEqual(model.selectedCommit, author.commit)
    }

    @MainActor
    func testSplitMarkdownUsesTallestBlockAndKeepsMissingSidesEmpty() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let files = try [modified("notes.md", from: "Old text", to: String(repeating: "New **word**. ", count: 20)),
                         file("added.md", "# Added\n\nA new paragraph.\n\n| A | B |\n| - | - |\n| one | two |")]
        var root = page(files, model: model, reader: reader, wrap: false)
        root.layout = .split
        let host = NSHostingView(rootView: root)
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        try capture(host, name: "markdown-split")
        let scroll = try XCTUnwrap(reader.scroll)
        let pairs = scroll.index.indices.filter { if case .split = scroll.index[$0].kind { true } else { false } }
        let index = try XCTUnwrap(pairs.first)
        guard case .split(let left?, let right?) = scroll.index[index].kind else { return XCTFail("Missing pair") }
        XCTAssertNotEqual(String(left.text.source.characters), String(right.text.source.characters))
        XCTAssertGreaterThan(right.height, left.height)
        XCTAssertEqual(scroll.index.edge(index + 1) - scroll.index.edge(index), ceil(right.height))
        XCTAssertTrue(scroll.index.contains { if case .split(nil, .some) = $0.kind { true } else { false } })
        XCTAssertTrue(scroll.index.contains { if case .hosted = $0.kind { true } else { false } })
        XCTAssertFalse(scroll.hasHorizontalScroller)
    }

    @MainActor
    func testUpdatingFilesReusesOtherLayoutsAndKeepsTheVisibleLine() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let paragraphs = (0..<120).map { "Paragraph \($0). " + String(repeating: "More text. ", count: $0 % 12) }
        let first = try file("first.md", paragraphs.joined(separator: "\n\n"))
        let second = try file("second.swift", (0..<200).map { "let a\($0) = \($0)" }.joined(separator: "\n"))
        let added = try file("added.md", paragraphs.prefix(40).joined(separator: "\n\n"))
        let changed = try file("added.md", paragraphs.prefix(65).joined(separator: "\n\n"))
        for mode in [DiffMode.unified, .split] {
            func root(_ files: [CommitFile], collapsed: Set<String> = []) -> CoreTextPage {
                var view = page(files, model: model, reader: reader, collapsed: collapsed)
                view.layout = mode
                return view
            }
            let host = NSHostingView(rootView: root([first, second]))
            let window = window(host)
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(reader.scroll)
            let originalHeight = scroll.index.height
            let markdown = try XCTUnwrap(scroll.index.section(for: first.id)?.file)
            let code = try XCTUnwrap(scroll.index.section(for: second.id)?.file)
            let target = PageRowID(path: second.id, row: 80)
            scroll.reveal(target, anchor: .leading)
            func distance() throws -> CGFloat {
                let row = try XCTUnwrap(scroll.index.position(of: target))
                return scroll.index.edge(row) - scroll.contentView.bounds.minY
            }
            let initial = try distance()
            func update(_ files: [CommitFile], collapsed: Set<String> = []) throws {
                host.rootView = root(files, collapsed: collapsed)
                host.layoutSubtreeIfNeeded()
                XCTAssertTrue(scroll.index.section(for: first.id)?.file === markdown)
                XCTAssertTrue(scroll.index.section(for: second.id)?.file === code)
                XCTAssertEqual(try distance(), initial, accuracy: 1)
                let row = try XCTUnwrap(scroll.index.position(of: target))
                XCTAssertEqual(scroll.index[scroll.index.first(at: scroll.index.edge(row))].id, target)
            }
            try update([added, first, second])
            let addedLayout = try XCTUnwrap(scroll.index.section(for: added.id)?.file)
            XCTAssertEqual(scroll.index.height, originalHeight + addedLayout.index.height)
            try update([first, added, second])
            XCTAssertTrue(scroll.index.section(for: added.id)?.file === addedLayout)
            try update([first, changed, second])
            XCTAssertFalse(scroll.index.section(for: added.id)?.file === addedLayout)
            XCTAssertGreaterThan(scroll.index.height, originalHeight + addedLayout.index.height)
            try update([first, changed, second], collapsed: [changed.id])
            XCTAssertEqual(scroll.index.height, originalHeight + 34)
            try update([first, second])
            XCTAssertNil(scroll.index.section(for: added.id))
            XCTAssertNil(scroll.index.position(of: PageRowID(path: added.id, row: 0)))
            XCTAssertEqual(scroll.index.height, originalHeight)
        }
    }

    @MainActor
    func testInsertingAFileKeepsHostedBlocksAndBothMarkdownWidths() async throws {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let body = (0..<100).map { "Block \($0) " + String(repeating: "Some words. ", count: 10) }.joined(separator: "\n\n")
        let rich = try file("rich.md", "| Name | Value |\n| ---- | ----- |\n| Code | Swift |\n\n" + body)
        let added = try file("added.swift", "let x = 1")
        let host = NSHostingView(rootView: page([rich], model: model, reader: reader))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        func layout() throws -> CanvasFileLayout {
            try XCTUnwrap(scroll.index.section(for: rich.id)?.file)
        }
        let wide = try layout()
        let table = try XCTUnwrap(wide.overlays.values.first)
        let slot = try XCTUnwrap(wide.text.keys.first)
        let text = try XCTUnwrap(wide.text[slot])
        window.setContentSize(NSSize(width: 440, height: 640))
        host.layoutSubtreeIfNeeded()
        let narrow = try layout()
        XCTAssertFalse(narrow.text[slot] === text)
        let y = table.frame.minY
        host.rootView = page([added, rich], model: model, reader: reader)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(try layout() === narrow)
        XCTAssertTrue(narrow.overlays.values.contains { $0 === table })
        XCTAssertEqual(table.frame.minY, y + (try XCTUnwrap(scroll.index.section(for: rich.id))).top)
        window.setContentSize(NSSize(width: 900, height: 640))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(try layout().text[slot] === text)
        let before = try layout()
        let key = try XCTUnwrap(added.diff.unified.first?.key)
        model.editing = EditSession(note: Annotation(path: added.id, key: key, text: "", lineText: nil), isNew: true)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(try layout() === before)
        XCTAssertEqual(scroll.index.section(for: added.id)?.file.overlays.count, 1)
    }

    /// Run with HOOT_CANVAS_BENCHMARK=1 swift test -c release --filter CanvasTests/testPageBenchmark
    @MainActor
    func testPageBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOOT_CANVAS_BENCHMARK"] == "1")
        _ = NSApplication.shared
        let markdown = try (0..<20).map { f in
            let source = (0..<80).map { i in
                "Paragraph \(i) in file \(f), with **bold** and `code`. " +
                String(repeating: "A paragraph of text. ", count: i < 40 ? 1 : 15)
            }.joined(separator: "\n\n")
            return try file("notes-\(f).md", source)
        }
        let code = try (0..<20).map { f in
            try file("code-\(f).swift", (0..<500).map { "let value\($0) = \($0)" }.joined(separator: "\n"))
        }
        try await benchmarkInsertion(markdown)
        for files in [markdown, code] {
            for canvas in [false, true, true, false] {
                try await benchmark(files, canvas: canvas)
            }
        }
    }

    /// Compare inserting one new file with an empty layout cache. Prepare
    /// identical content up front so neither timing includes parsing or Git.
    @MainActor
    private func benchmarkInsertion(_ files: [CommitFile]) async throws {
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let added = try file("extra.md", (0..<80).map { "Extra paragraph \($0). " +
            String(repeating: "Another **change**. ", count: $0 % 12) }.joined(separator: "\n\n"))
        let host = NSHostingView(rootView: page(files, model: model, reader: reader))
        let window = window(host)
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(reader.scroll)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        func show(_ files: [CommitFile]) -> Double {
            let start = CACurrentMediaTime()
            host.rootView = page(files, model: model, reader: reader)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return ((CACurrentMediaTime() - start) * 10000).rounded() / 10
        }
        var insertion = [Double](), full = [Double](), removal = [Double]()
        for _ in 0..<3 {
            let before = scroll.index.sections
            insertion.append(show([added] + files))
            for section in before {
                let path = try XCTUnwrap(section.file.state?.path)
                XCTAssertTrue(scroll.index.section(for: path)?.file === section.file)
            }
            let height = scroll.index.height
            removal.append(show(files))
            _ = show([])
            full.append(show([added] + files))
            XCTAssertEqual(scroll.index.height, height)
            _ = show(files)
        }
        print("INSERT \(files.count) + 1 Markdown files, ms add=\(insertion) remove=\(removal) full=\(full)")
    }

    @MainActor
    private func benchmark(_ files: [CommitFile], canvas: Bool) async throws {
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        let reader = CanvasReader()
        let prototype = page(files, model: model, reader: reader)
        let root = GeometryReader { geo in
            if canvas {
                prototype
            } else {
                ScrollView {
                    DiffPage(files: files) { file in
                        if let document = file.diff.markdown {
                            MarkdownPageRows(model: model, document: document, path: file.id,
                                             layout: .unified, gutter: 40, context: 3)
                        } else {
                            ForEach(file.diff.unified.map { PageRow(path: file.id, row: $0) }) {
                                UnifiedRowView(model: model, path: file.id, row: $0.row, gutter: 40, blame: nil)
                            }
                        }
                    } header: { DiffFileHeader(file: $0, collapsed: false, toggle: {}) }
                    .coordinateSpace(.named(DiffLines.space))
                    .diffRowsStyle(font: Font(prototype.font as CTFont), size: 13, lineHeight: 1.3,
                                   column: FontPrefs.digitWidth(prototype.font), theme: prototype.theme, lineMode: .wrap)
                    .markdownLayout(in: geo.size.width, gutter: 40, layout: .unified, blame: nil, limit: 520)
                    .modifier(DiffContent(lineWidth: nil, viewportWidth: geo.size.width))
                }
            }
        }
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScrollView(in: child) { return scroll }
            }
            return nil
        }
        let start = CACurrentMediaTime()
        let host = NSHostingView(rootView: root)
        let window = window(host)
        defer { window.contentView = nil }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        func paint(since time: Double) -> Double {
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return ((CACurrentMediaTime() - time) * 10000).rounded() / 10
        }
        let initial = paint(since: start)
        let scroll = try XCTUnwrap(findScrollView(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        var heights = [Int(document.frame.height)]
        var scrolls = [Double]()
        for fraction in [0.01, 0.02, 0.05, 0.5, 1.0, 0.0] {
            let time = CACurrentMediaTime()
            let y = (document.frame.height - scroll.contentView.bounds.height) * fraction
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            scrolls.append(paint(since: time))
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            heights.append(Int(document.frame.height))
        }
        if canvas { XCTAssertEqual(Set(heights).count, 1) }
        var resize = [Double]()
        for width in [700, 460, 900, 460, 900] {
            let time = CACurrentMediaTime()
            window.setContentSize(NSSize(width: width, height: 640))
            resize.append(paint(since: time))
            try await Task.sleep(for: .milliseconds(50))
        }
        print("BENCH \(files[0].id) canvas=\(canvas) initial=\(initial) scroll=\(scrolls) resize=\(resize) heights=\(heights)")
    }
}
