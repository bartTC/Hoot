import XCTest
@testable import Hoot

/// The kinds of blocks a Markdown file is rendered as.
final class MarkdownBlockTests: XCTestCase {
    /// The rows of a file without changes, each as "lines kind: text".
    private func rows(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        let lines = text.components(separatedBy: "\n")
        let raw = "@@ -1,\(lines.count) +1,\(lines.count) @@\n" + lines.map { " \($0)\n" }.joined()
        let diff = DiffRenderer.render(raw, changeID: "Notes.md", tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: text,
                                                               style: .init(tabWidth: 4, dark: false)),
                                     file: file, line: line)
        return document.rows.map { row in
            let lines = row.lines.count == 1 ? "\(row.lines.lowerBound)" : "\(row.lines.lowerBound)-\(row.lines.upperBound)"
            let marker: String
            switch row.marker {
            case .bullet?: marker = "• "
            case .number(let number)?: marker = "\(number). "
            case .task(let done)?: marker = done ? "[x] " : "[ ] "
            case .definition?: marker = ": "
            case nil: marker = ""
            }
            let content: String
            switch row.content {
            case .text(let text, .body): content = String(text.characters)
            case .text(let text, .heading(let level)): content = "h\(level) " + String(text.characters)
            case .text(let text, .term): content = "term " + String(text.characters)
            case .code(let text, _): content = "code " + String(text.characters)
            case .tableRow(let cells, let header, _, _):
                content = (header ? "header " : "cells ") + cells.map { String($0.characters) }.joined(separator: " | ")
            case .rule: content = "rule"
            case .image(let source, let alt): content = "image \(source) (\(alt))"
            case .properties: content = "properties"
            }
            return "\(lines) \(marker)\(content)"
        }
    }

    func testHeadingsWithMarksAndUnderlines() throws {
        XCTAssertEqual(try rows("# One\n\nTitle\n=====\n\nSub\n---\n\n### Three ###\n\nBody"),
                       ["1 h1 One", "3-4 h1 Title", "6-7 h2 Sub", "9 h3 Three", "11 Body"])
    }

    func testListMarkers() throws {
        XCTAssertEqual(try rows("- [x] Done\n- [ ] Open\n- Plain\n\n3. Third\n4. Fourth"),
                       ["1 [x] Done", "2 [ ] Open", "3 • Plain", "5 3. Third", "6 4. Fourth"])
    }

    func testRulesStandOnTheirOwnLine() throws {
        XCTAssertEqual(try rows("Above\n\n---\n\nBetween\n\n* * *\n\nBelow"),
                       ["1 Above", "3 rule", "5 Between", "7 rule", "9 Below"])
    }

    func testAPictureAloneIsShownAndOneInATextIsNamed() throws {
        XCTAssertEqual(try rows("![An owl](images/owl.png)\n\nSee ![the owl](owl.png) here."),
                       ["1 image images/owl.png (An owl)", "3 See [image: the owl] here."])
    }

    func testRawHTMLIsShownAsItIsWritten() throws {
        XCTAssertEqual(try rows("<div>\nraw\n</div>\n\nAfter"),
                       ["1 code <div>", "2 code raw", "3 code </div>", "5 After"])
    }

    func testCodeBlocksKeepEveryLineAndSkipTheFences() throws {
        XCTAssertEqual(try rows("Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter"),
                       ["1 Before", "4 code let a = 1", "5 code  ", "6 code let b = 2", "9 After"],
                       "an empty line of code is a space, so that it has a height")
    }

    func testTablesHaveAHeaderAndOneRowPerLine() throws {
        XCTAssertEqual(try rows("| Name | Count |\n| --- | ---: |\n| Owl | 2 |\n| Wren | 10 |"),
                       ["1 header Name | Count", "3 cells Owl | 2", "4 cells Wren | 10"])
    }

    func testDefinitionListsHaveTermsAndDefinitions() throws {
        XCTAssertEqual(try rows("Owl\n: A bird of the night\n\nNot a term"),
                       ["1 term Owl", "2 : A bird of the night", "4 Not a term"])
    }
}
