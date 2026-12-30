import SwiftUI
import XCTest
@testable import HootQuickLook

final class PreviewTests: XCTestCase {
    private let style = MarkdownRenderer.Style(tabWidth: 4, dark: false)

    private func preview(_ text: String, extension ext: String) throws -> PreviewDocument {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try PreviewDocument.load(url, style: style)
    }

    func testMarkdown() throws {
        for ext in ["md", "MARKDOWN"] {
            let text = "# Title\r\n\r\n```swift\r\nlet a = 1\r\nlet b = 2\r\n```"
            guard case .markdown(let rows) = try preview(text, extension: ext),
                  rows.count == 3, case .text(let title, .heading(1)) = rows[0].content,
                  case .code(_, let first) = rows[1].content,
                  case .code(_, let last) = rows[2].content else { return XCTFail(ext) }
            XCTAssertEqual(String(title.characters), "Title")
            XCTAssertEqual(rows[1].lines.lowerBound, 4)
            XCTAssertTrue(first.first && !first.last && !last.first && last.last)
        }
    }

    func testMarkdownUsesConsistentLinkStylesAndKeepsHeadingsDistinct() throws {
        let source = """
        ---
        guide: "[Guide](guide.md)"
        ---
        ## Title

        See the [Guide](guide.md).

        | Resource |
        | --- |
        | [Guide](guide.md) |
        """
        guard case .markdown(let rows) = try preview(source, extension: "md"),
              rows.count == 5, case .properties(let fields) = rows[0].content,
              case .text(let title, .heading(2)) = rows[1].content,
              case .text(let paragraph, .body) = rows[2].content,
              case .tableRow(let cells, _, _, _) = rows[4].content else { return XCTFail() }
        let body = try XCTUnwrap(paragraph.runs.first?.swiftUI.foregroundColor)
        let link = try XCTUnwrap(paragraph.runs.first { $0.swiftUI.underlineStyle != nil })
        let ink = try XCTUnwrap(link.swiftUI.foregroundColor)
        XCTAssertNotEqual(body, title.foregroundColor)
        XCTAssertNotEqual(ink, body)
        XCTAssertEqual(cells.first?.foregroundColor, ink)
        XCTAssertEqual(fields.cells[1].foregroundColor, ink)
    }

    func testFrontMatterAndFallback() throws {
        for (header, supported) in [("tags: [macOS, Swift]", true), ("tags: [unclosed", false)] {
            let text = "---\r\n" + header + "\r\n---\r\n# Heading"
            guard case .markdown(let rows) = try preview(text, extension: "md") else { return XCTFail() }
            switch rows.first?.content {
            case .properties: XCTAssertTrue(supported)
            case .code: XCTAssertFalse(supported)
            default: XCTFail()
            }
            XCTAssertEqual(rows.last?.lines, 4...4)
        }
    }

    @MainActor
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.compactMap { scrollView(in: $0) }.first
    }

    @MainActor
    func testPatchOnlyScrollsHorizontallyForLongLines() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "wrapLines")
        for length in [20, 200] {
            let text = "@@ -0,0 +1,80 @@\n" + String(repeating: "+" + String(repeating: "a", count: length) + "\n", count: 80)
            let document = try preview(text, extension: "diff")
            let host = NSHostingView(rootView: Preview(document: document, theme: BuiltinThemes.xcodeLight)
                .defaultAppStorage(prefs))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 444),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(scrollView(in: host))
            scroll.scrollerStyle = .legacy
            let content = try XCTUnwrap(scroll.documentView)
            // AppKit updates the clip view before SwiftUI lays out the document again.
            let deadline = Date().addingTimeInterval(1)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                host.layoutSubtreeIfNeeded()
            } while content.frame.width == host.frame.width && Date() < deadline
            XCTAssertGreaterThan(content.frame.height, scroll.contentSize.height)
            if length == 20 {
                XCTAssertLessThanOrEqual(content.frame.width, scroll.contentSize.width + 1)
                XCTAssertFalse(scroll.hasHorizontalScroller && scroll.horizontalScroller?.isHidden == false)
            } else {
                XCTAssertGreaterThan(content.frame.width, scroll.contentSize.width)
            }
        }
    }

    @MainActor
    func testReadingColumnTracksSharedPreferences() throws {
        struct Column: View {
            var column = MarkdownColumn()
            var body: some View {
                Color.clear.frame(width: MarkdownRenderer.columnWidth(available: 1000, limit: column.limit), height: 10)
            }
        }
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let host = NSHostingView(rootView: Column().defaultAppStorage(prefs))
        func check(_ expected: CGFloat) {
            let deadline = Date().addingTimeInterval(1)
            while host.fittingSize.width != expected && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertEqual(host.fittingSize.width, expected)
        }
        check(520)
        prefs.set(16.0, forKey: FontPrefs.markdownSize)
        check(640)
        prefs.set(60.0, forKey: FontPrefs.markdownWidthFactor)
        check(960)
        prefs.set(true, forKey: MarkdownRenderer.fullWidthKey)
        check(1000)
        prefs.set(30.0, forKey: FontPrefs.markdownWidthFactor)
        prefs.set(false, forKey: MarkdownRenderer.fullWidthKey)
        check(480)
    }

    @MainActor
    func testMarkdownScrollsAcrossTheWholeWindow() throws {
        _ = NSApplication.shared
        let text = String(repeating: "A paragraph.\n\n", count: 60)
        let document = try preview(text, extension: "md")
        let host = NSHostingView(rootView: Preview(document: document, theme: BuiltinThemes.xcodeLight))
        host.sizingOptions = []
        for width in [860.0, 1372.0] {
            host.setFrameSize(NSSize(width: width, height: 444))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(scrollView(in: host))
            XCTAssertEqual(scroll.convert(scroll.bounds, to: host).maxX, width, accuracy: 1)
        }
    }

    func testMultipleFilesAndHeaderLikeContent() throws {
        let patch = """
        Subject: Test
        --- a/file
        +++ b/file
        @@ -9 +7 @@
        --- removed
        \\ No newline at end of file
        +++ added
        --- a/second
        +++ b/second
        @@ -0,0 +1,2 @@
        +one
        +two
        Binary files a/image and b/image differ
        """
        for ext in ["diff", "patch"] {
            guard case .patch(let rows) = try preview(patch, extension: ext) else { return XCTFail(ext) }
            XCTAssertEqual(rows.compactMap(\.oldNo), [9])
            XCTAssertEqual(rows.compactMap(\.newNo), [7, 1, 2])
            XCTAssertEqual(rows.filter { $0.header == nil }.map(\.kind), [.removed, .added, .added, .added])
            XCTAssertEqual(rows.compactMap(\.header), patch.components(separatedBy: "\n").enumerated()
                .filter { ![4, 6, 10, 11].contains($0.offset) }.map(\.element))
        }
    }

    func testOversizedDocumentHasBoundedSourcePreview() throws {
        let text = String(repeating: "a", count: MarkdownRenderer.maxBytes + 1)
        guard case .source(let source, true) = try preview(text, extension: "md") else { return XCTFail() }
        XCTAssertEqual(source.utf8.count, MarkdownRenderer.maxBytes)
    }
}
