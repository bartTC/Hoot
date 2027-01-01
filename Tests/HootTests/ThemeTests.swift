import AppKit
import XCTest
@testable import Hoot

final class ThemeTests: XCTestCase {
    private let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/themes")

    private func text(_ value: TOML.Value?) -> String {
        switch value {
        case .string(let string)?: "\"\(string)\""
        case .array(let items)?: "[" + items.map { text($0) }.joined(separator: ", ") + "]"
        case .table(let table)?: "{" + table.keys.sorted().map { "\($0) = \(text(table[$0]))" }.joined(separator: ", ") + "}"
        case .other?: "other"
        case nil: "nil"
        }
    }

    func testTOMLReadsWhatHelixThemesUse() {
        let document = TOML.parse("""
        # A theme
        inherits = "base"   # with a comment
        "keyword" = "red"
        'comment' = { fg = "gray", modifiers = ["italic"] }
        "ui.background" = { bg = "#101010" }
        "string".fg = "green"
        function.bg = "#ffffff"
        "multi" = {
            fg = "blue",
            modifiers = [
                "bold",   # the first
                "italic",
            ],
        }
        rainbow = ["red", { fg = "blue" }]
        count = 42
        "escaped" = "a \\"quote\\""
        not a line at all

        [palette]
        red = "#ff0000"
        attention.fg = "#123456"
        """)
        let top = document[""] ?? [:]
        XCTAssertEqual(text(top["inherits"]), "\"base\"")
        XCTAssertEqual(text(top["keyword"]), "\"red\"")
        XCTAssertEqual(text(top["comment"]), "{fg = \"gray\", modifiers = [\"italic\"]}")
        XCTAssertEqual(text(top["ui.background"]), "{bg = \"#101010\"}")
        XCTAssertEqual(text(top["string"]), "{fg = \"green\"}", "a dotted style property sets one property of the scope")
        XCTAssertEqual(text(top["function"]), "{bg = \"#ffffff\"}")
        XCTAssertEqual(text(top["multi"]), "{fg = \"blue\", modifiers = [\"bold\", \"italic\"]}")
        XCTAssertEqual(text(top["rainbow"]), "[\"red\", {fg = \"blue\"}]")
        XCTAssertEqual(text(top["count"]), "other")
        XCTAssertEqual(text(top["escaped"]), "\"a \"quote\"\"")
        XCTAssertEqual(top.count, 10)
        XCTAssertEqual(text(document["palette"]?["red"]), "\"#ff0000\"")
        XCTAssertEqual(text(document["palette"]?["attention.fg"]), "\"#123456\"", "other dotted keys stay flat")
        XCTAssertEqual(document.keys.sorted(), ["", "palette"])
    }

    func testEveryBundledThemeLoadsWithColors() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: bundled.path)
            .filter { $0.hasSuffix(".toml") }.map { String($0.dropLast(5)) }.sorted()
        XCTAssertGreaterThan(names.count, 100)
        let store = ThemeStore()
        let broken = names.filter { name in
            let theme = store.theme(named: name)
            // A theme that can't be read falls back to Xcode Light.
            return theme.name != name || theme.syntaxScopes.isEmpty || !theme.styles.values.contains { $0.fg != nil }
        }
        XCTAssertEqual(broken, [])

        let listed = store.names()
        XCTAssertEqual(Array(listed.prefix(2)), [ThemeStore.defaultLight, ThemeStore.defaultDark])
        XCTAssertTrue(Set(names).isSubset(of: Set(listed)))
    }

    func testInheritedThemeKeepsItsParentsScopesWithItsOwnPalette() throws {
        let store = ThemeStore()
        let parent = store.theme(named: "catppuccin_mocha"), child = store.theme(named: "catppuccin_latte")
        XCTAssertEqual(child.syntaxScopes, parent.syntaxScopes)
        XCTAssertFalse(child.syntaxScopes.isEmpty)
        // Latte only has a palette: "keyword" = "mauve" comes from Mocha, the color from Latte.
        XCTAssertEqual(child.style(for: "keyword")?.fg, NSColor(hexString: "#8839ef"))
        XCTAssertNotEqual(parent.style(for: "keyword")?.fg, child.style(for: "keyword")?.fg)
        XCTAssertEqual(child.style(for: "keyword.control.conditional")?.italic, true)
        XCTAssertNotNil(child.background)

        XCTAssertEqual(store.theme(named: "No such theme").name, ThemeStore.defaultLight)
    }

    func testMostSpecificScopeWins() {
        let theme = SyntaxTheme(name: "Test", styles: [
            "keyword": ThemeStyle(bold: true),
            "keyword.control": ThemeStyle(italic: true),
            "ui.background": ThemeStyle(bg: .black),
        ])
        XCTAssertEqual(theme.style(for: "keyword.control.import")?.italic, true)
        XCTAssertEqual(theme.style(for: "keyword.control.import")?.bold, false)
        XCTAssertEqual(theme.style(for: "keyword.operator")?.bold, true)
        XCTAssertNil(theme.style(for: "string.special"))
        XCTAssertEqual(theme.syntaxScopes, ["keyword", "keyword.control"])
        XCTAssertEqual(theme.background, .black)
    }

    func testHexColors() throws {
        XCTAssertEqual(NSColor(hexString: "#fff"), NSColor(hex: 0xFFFFFF))
        XCTAssertEqual(NSColor(hexString: "#1A2b3C"), NSColor(hex: 0x1A2B3C))
        let translucent = try XCTUnwrap(NSColor(hexString: "#ff000080"))
        XCTAssertEqual(translucent.redComponent, 1)
        XCTAssertEqual(translucent.greenComponent, 0)
        XCTAssertEqual(translucent.alphaComponent, 128.0 / 255, accuracy: 0.001)
        for invalid in ["ffffff", "#ff", "#fffff", "#gggggg", "#", ""] {
            XCTAssertNil(NSColor(hexString: invalid), invalid)
        }
    }

    func testThemePreferenceFallsBackToTheXcodeThemes() throws {
        let suite = "hoot-tests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ThemePrefs.name(dark: false, preferences: preferences), ThemeStore.defaultLight)
        XCTAssertEqual(ThemePrefs.name(dark: true, preferences: preferences), ThemeStore.defaultDark)
        preferences.set("dracula", forKey: ThemePrefs.darkKey)
        XCTAssertEqual(ThemePrefs.name(dark: true, preferences: preferences), "dracula")
        XCTAssertEqual(ThemePrefs.name(dark: false, preferences: preferences), ThemeStore.defaultLight)
    }
}
