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

    // MARK: Parsing

    func testEachHunkNumbersItsLinesFromItsHeader() {
        let parsed = DiffParser.parse("@@ -1,2 +1,2 @@ func a()\n one\n-two\n+TWO\n@@ -10,2 +10,3 @@\n ten\n+new\n eleven\n")
        XCTAssertEqual(parsed.hunks.map(\.header), ["@@ -1,2 +1,2 @@ func a()", "@@ -10,2 +10,3 @@"])
        guard parsed.hunks.count == 2 else { return }
        XCTAssertEqual(parsed.hunks[0].lines.map(\.key),
                       [LineKey(side: .context, line: 1), LineKey(side: .removed, line: 2), LineKey(side: .added, line: 2)])
        XCTAssertEqual(parsed.hunks[1].lines.map(\.oldNo), [10, nil, 11])
        XCTAssertEqual(parsed.hunks[1].lines.map(\.newNo), [10, 11, 12])

        // A header without counts (one line), and an added file.
        let added = DiffParser.parse("@@ -0,0 +1 @@\n+only\n\\ No newline at end of file\n")
        XCTAssertEqual(added.hunks.first?.lines.map(\.key), [LineKey(side: .added, line: 1)])
        XCTAssertEqual(added.hunks.first?.lines.first?.noNewlineAtEnd, true)
    }

    func testPatchOfSeveralFilesKeepsFileHeadersOutOfTheLines() {
        let parsed = DiffParser.parse("""
        diff --git a/a.txt b/a.txt
        index 1111111..2222222 100644
        --- a/a.txt
        +++ b/a.txt
        @@ -1 +1 @@
        -a
        +A
        diff --git a/b.txt b/b.txt
        new file mode 100644
        --- /dev/null
        +++ b/b.txt
        @@ -0,0 +1 @@
        +b

        """)
        XCTAssertEqual(parsed.hunks.map { $0.lines.map { "\($0.kind) \($0.text)" } }, [["removed a", "added A"], ["added b"]])
        XCTAssertEqual(parsed.notes, ["new file mode 100644"])
        XCTAssertFalse(parsed.isBinary)
    }

    func testBinaryFilesAndModeOrRenameNotes() {
        let binary = DiffParser.parse("diff --git a/i.png b/i.png\nindex 1..2 100644\nBinary files a/i.png and b/i.png differ\n")
        XCTAssertTrue(binary.isBinary)
        XCTAssertTrue(binary.hunks.isEmpty)
        XCTAssertTrue(DiffParser.parse("GIT binary patch\nliteral 4\n").isBinary)

        let renamed = DiffParser.parse("""
        diff --git a/old.sh b/new.sh
        old mode 100644
        new mode 100755
        similarity index 100%
        rename from old.sh
        rename to new.sh

        """)
        XCTAssertEqual(renamed.notes, ["old mode 100644", "new mode 100755", "similarity index 100%",
                                       "rename from old.sh", "rename to new.sh"])
        XCTAssertTrue(renamed.hunks.isEmpty)
        XCTAssertFalse(renamed.isBinary)

        let rendered = DiffRenderer.render("Binary files a/i.png and b/i.png differ\n", changeID: "i.png", tabWidth: 4)
        XCTAssertTrue(rendered.isBinary)
        XCTAssertTrue(rendered.lineTexts.isEmpty)
    }
}
