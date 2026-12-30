import SwiftUI
import XCTest
@testable import Hoot

final class DiffTests: XCTestCase {
    func testXcodeThemesBoldSwiftKeywordsOnly() throws {
        let source = """
        import AppKit
        struct EditSession {
            let note = "func"
            func save() {} // let
        }
        """
        for theme in [BuiltinThemes.xcodeLight, BuiltinThemes.xcodeDark] {
            let tokens = try XCTUnwrap(syntaxHighlighter.lineTokens(for: source, language: .swift) {
                theme.style(for: $0) != nil
            })
            let styler = ThemeStyler(theme: theme)
            let bold = source.components(separatedBy: "\n").enumerated().flatMap { index, line in
                let text = DiffRenderer.attributed(DiffLine(kind: .context, text: line, oldNo: nil, newNo: nil),
                                                   highlight: nil, tokens: tokens[safe: index] ?? [],
                                                   styler: styler, tabWidth: 4)
                return text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
                    .map { String(text[$0.range].characters) }
            }
            XCTAssertEqual(bold, ["import", "struct", "let", "func"], theme.name)
        }
    }

    func testSplitAndUnifiedRowsShareHighlightsAndKeepOriginalLineNumbers() {
        let raw = "@@ -3,3 +4,4 @@\n-\tlet n = 1\r\n-\tremoved\r\n+\tlet n = 2\r\n keep\r\n"
            + "+last\r\n+end\r\n\\ No newline at end of file\n"
        let diff = DiffRenderer.render(raw, changeID: "test", tabWidth: 4, showHunkHeaders: false)
        let rows = diff.unified
        let pairs = diff.split
        XCTAssertEqual(rows.map(\.kind), [.removed, .removed, .added, .context, .added, .added])
        XCTAssertEqual(rows.map(\.oldNo), [3, 4, nil, 5, nil, nil])
        XCTAssertEqual(rows.map(\.newNo), [nil, nil, 4, 5, 6, 7])
        XCTAssertEqual(rows.map(\.id), Array(0..<6))
        XCTAssertEqual(pairs.map(\.id), Array(0..<5))
        guard rows.count == 6, pairs.count == 5 else { return }
        XCTAssertEqual(pairs[0].left?.text, rows[0].text)
        XCTAssertEqual(pairs[0].right?.text, rows[2].text)
        XCTAssertNil(pairs[1].right)
        XCTAssertNil(pairs[3].left)
        XCTAssertEqual(pairs[4].right?.text, rows[5].text)
        XCTAssertEqual(String(rows[0].text.characters), "    let n = 1")
        let highlighted = rows[0].text.runs.filter { $0.backgroundColor != nil }
        XCTAssertEqual(highlighted.map { String(rows[0].text[$0.range].characters) }, ["1"])
        XCTAssertTrue(String(rows[5].text.characters).contains("no newline"))
        XCTAssertEqual(diff.lineTexts[LineKey(side: .removed, line: 3)], "\tlet n = 1")
        XCTAssertEqual(diff.lineTexts[LineKey(side: .added, line: 7)], "end")
    }
}
