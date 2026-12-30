import XCTest
import Syntax
@testable import Hoot

final class FrontMatterTests: XCTestCase {
    static let source = """
    title: "Luft & **Licht**"
    author: 'Müller''s 🦉'
    tags:
      - quick-look
      - schön
    draft: false
    image: {src: cover.jpg, alt: 'Im Wald'}
    aliases: ["eins, zwei", drei]
    description: |
      Ein **Absatz**.

      Noch einer.
    """

    func testYAMLTypesAndOrder() throws {
        let properties = try XCTUnwrap(YAMLProperty.parse(Self.source))
        XCTAssertEqual(properties.map(\.key), ["title", "author", "tags", "draft", "image", "src", "alt", "aliases", "description"])
        XCTAssertEqual(properties.map(\.depth), [0, 0, 0, 0, 0, 1, 1, 0, 0])
        guard case .text("Müller's 🦉") = properties[1].value,
              case .list(let tags) = properties[2].value,
              case .boolean(false) = properties[3].value,
              case .group = properties[4].value,
              case .list(let aliases) = properties[7].value,
              case .text(let description) = properties[8].value else { return XCTFail() }
        XCTAssertEqual(tags, ["quick-look", "schön"])
        XCTAssertEqual(aliases, ["eins, zwei", "drei"])
        XCTAssertEqual(description, "Ein **Absatz**.\n\nNoch einer.")
    }

    func testKeepsUnsupportedYAMLAsSource() {
        for text in ["key: [one, two", "key: 1\nkey: 2", "key: &a 1\nother: *a", "items:\n  - name: test"] {
            XCTAssertNil(YAMLProperty.parse(text), text)
        }
    }

    @MainActor
    func testReadingAndSearchingMetadataPreservesBodyPositions() throws {
        let text = "---\ntitle: '**Buch**'\ntags: [Lesen, Eule]\n---\n\n# Kapitel"
        let raw = "@@ -1,6 +1,6 @@\n" + text.components(separatedBy: "\n").map { " " + $0 }.joined(separator: "\n")
        var diff = DiffRenderer.render(raw, changeID: "test", tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: nil, new: text,
            style: .init(tabWidth: 4, dark: false)))
        guard case .properties(let fields) = document.rows.first?.content else { return XCTFail() }
        XCTAssertEqual(document.rows.first?.lines, 2...3)
        XCTAssertEqual(document.rows.last?.lines, 6...6)
        XCTAssertEqual(String(fields.cells[1].characters), "Buch")
        XCTAssertTrue(fields.cells[1].runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        diff.markdown = document
        let find = FindState()
        find.setContent([FindFile(id: "test", diff: diff, layout: .unified)])
        find.show()
        find.query = "Eule"
        XCTAssertEqual(find.currentMatch?.slot.cell, 4)
    }

    func testChangedMetadataKeepsLineDiff() throws {
        let raw = "@@ -1,4 +1,4 @@\n ---\n-draft: true\n+draft: false\n ---\n # Title"
        let diff = DiffRenderer.render(raw, changeID: "test", tabWidth: 4, showHunkHeaders: false)
        let document = try XCTUnwrap(MarkdownRenderer.document(diff: diff, old: "---\ndraft: true\n---\n# Title",
            new: "---\ndraft: false\n---\n# Title",
            style: .init(tabWidth: 4, dark: false)))
        XCTAssertEqual(document.rows.map(\.change), [.removed, .added, .context])
        XCTAssertEqual(document.rows.first?.lines, 2...2)
        XCTAssertEqual(document.rows.last?.lines, 4...4)
    }
}
