import AppKit
import SwiftUI
import Syntax

// MARK: - Rendered Markdown

/// A Markdown file rendered for reading, as rows of the diff area: one row per block (heading,
/// paragraph, list item, table row, line of a code block). Each row knows the source lines it
/// was made from, so a note on a block is a note on those lines (`README.md:3-5`), the same
/// note the source view shows under its last line.
///
/// In a changed file the rows are the new version's blocks, the changed ones tinted like added
/// lines; the old version of a changed block stands above them, tinted like removed lines. Side
/// by side, the old version of a block stands to the left of the new one.
struct MarkdownDocument {
    /// The blocks one below the other (Stacked).
    let rows: [MarkdownRow]
    /// The blocks with the old version on the left and the new one on the right (Side by Side).
    let split: [MarkdownSplitRow]
    /// Rows where a run of changed blocks starts (⌥⌘↓/↑), stacked and side by side.
    let changeStarts: [Int]
    let splitChangeStarts: [Int]

    func changeStarts(layout: DiffMode) -> [Int] {
        layout == .split ? splitChangeStarts : changeStarts
    }

    /// The row with the block a line is in (or the one before it, for a line between blocks).
    func rowID(showing key: LineKey, layout: DiffMode) -> Int? {
        func shows(_ row: MarkdownRow?) -> Bool {
            row.map { $0.isOld == key.isOldSide && $0.noteLines.contains(key.line) } ?? false
        }
        switch layout {
        case .unified: return rows.first(where: shows)?.id
        case .split: return split.first { shows($0.left) || shows($0.right) }?.id
        }
    }
}

/// A row of the side-by-side view: a block of the old version, one of the new version, or
/// both. An unchanged block is the same on both sides.
struct MarkdownSplitRow: Identifiable {
    let id: Int
    let left: MarkdownRow?
    let right: MarkdownRow?
}

// MARK: - Folded text

/// A run of unchanged blocks of a changed file, far from every change: they are folded away,
/// and one row stands for them until a click on it shows them.
struct MarkdownFold: Equatable {
    /// The rows it stands for.
    let rows: Range<Int>
    /// Their source lines in the new version, from the first block's first to the last block's
    /// last one.
    let lines: ClosedRange<Int>
    /// The heading the text after the fold stands under, when that heading is folded away.
    let heading: String?

    /// Tells the fold from the file's other ones: its first line, which stays the same when the
    /// file changes further down.
    var key: Int { lines.lowerBound }

    /// Line zero in a file's unfolded lines means all of its folds are unfolded.
    static let allKey = 0
}

/// A row of a rendered Markdown file as the diff area shows it: a block, or a fold.
enum MarkdownItem<Row: Identifiable>: Identifiable where Row.ID == Int {
    case row(Row)
    case fold(MarkdownFold)

    /// A row's own id (rows are scrolled to by it); a fold's is below zero.
    var id: Int {
        switch self {
        case .row(let row): row.id
        case .fold(let fold): -fold.key
        }
    }

    var fold: MarkdownFold? {
        if case .fold(let fold) = self { fold } else { nil }
    }
}

extension MarkdownDocument {
    /// A fold stands for at least this many blocks: fewer take no more room than its row.
    static let smallestFold = 3

    /// The stacked rows, with the unchanged blocks that are far from every change folded away.
    ///
    /// - Parameters:
    ///   - context: how many unchanged blocks stay before and after each change (View →
    ///     Context Lines); `DiffContext.wholeFile` folds nothing.
    ///   - unfolded: source lines the reader has explicitly revealed.
    ///   - pinned: whether a note or its editor keeps this block visible.
    func items(context: Int, unfolded: IndexSet, pinned: (MarkdownRow) -> Bool) -> [MarkdownItem<MarkdownRow>] {
        Self.folded(rows, hasChanges: !changeStarts.isEmpty, context: context, unfolded: unfolded,
                    pinned: pinned) { ($0, $0.change == .context) }
    }

    /// The side-by-side rows, folded like the stacked ones.
    func splitItems(context: Int, unfolded: IndexSet,
                    pinned: (MarkdownRow) -> Bool) -> [MarkdownItem<MarkdownSplitRow>] {
        Self.folded(split, hasChanges: !splitChangeStarts.isEmpty, context: context, unfolded: unfolded,
                    pinned: pinned) {
            ($0.right ?? $0.left, $0.left?.change == .context && $0.right?.change == .context)
        }
    }

    /// - Parameter shown: a row's block (the new version's, where it has both) and whether the
    ///   row is unchanged.
    private static func folded<Row: Identifiable>(
        _ rows: [Row], hasChanges: Bool, context: Int, unfolded: IndexSet, pinned: (MarkdownRow) -> Bool,
        shown: (Row) -> (block: MarkdownRow?, unchanged: Bool)
    ) -> [MarkdownItem<Row>] where Row.ID == Int {
        // A file without changes (or all new, or deleted) is read as a whole.
        guard hasChanges, context != DiffContext.wholeFile, !unfolded.contains(MarkdownFold.allKey)
        else { return rows.map { .row($0) } }
        let context = max(context, 0)
        let blocks = rows.map { shown($0).block }

        // Only changes get surrounding context. An annotation keeps its own block visible.
        var distance = [Int](repeating: .max, count: rows.count)
        var nearest: Int?
        for (i, row) in rows.enumerated() {
            if !shown(row).unchanged { nearest = i }
            if let nearest { distance[i] = i - nearest }
        }
        nearest = nil
        for i in rows.indices.reversed() {
            if distance[i] == 0 { nearest = i }
            if let nearest { distance[i] = min(distance[i], nearest - i) }
        }

        func heading(_ index: Int) -> String? {
            guard let block = blocks[index], !block.isOld, case .text(let text, .heading) = block.content
            else { return nil }
            return String(text.characters)
        }

        var items: [MarkdownItem<Row>] = []
        // The last heading so far, and whether it is in a fold.
        var section: (text: String, folded: Bool)?
        var i = 0
        while i < rows.count {
            var end = i
            while end < rows.count, distance[end] > context, let block = blocks[end],
                  !unfolded.contains(block.lines.lowerBound), !pinned(block) { end += 1 }
            if end - i >= smallestFold, let first = blocks[i]?.lines, let last = blocks[end - 1]?.lines,
               first.lowerBound <= last.upperBound {
                if let text = (i..<end).reversed().lazy.compactMap(heading).first { section = (text, true) }
                items.append(.fold(MarkdownFold(rows: i..<end, lines: first.lowerBound...last.upperBound,
                                                heading: section?.folded == true ? section?.text : nil)))
                i = end
            } else {
                // Rows that stay, or a run too short to fold (or unfolded).
                for index in i..<max(end, i + 1) {
                    if let text = heading(index) { section = (text, false) }
                    items.append(.row(rows[index]))
                }
                i = max(end, i + 1)
            }
        }
        return items
    }
}

struct MarkdownRow: Identifiable {
    enum TextStyle: Hashable {
        case body
        case heading(Int)
        /// The term of a definition list.
        case term
    }

    /// What stands in front of a list item's first paragraph.
    enum Marker: Hashable {
        case bullet
        case number(Int)
        case task(done: Bool)
        /// A definition of a definition list: indented under its term, nothing in front of it.
        case definition
    }

    /// Whether the row is the first and the last one of its block (a code block's lines, a
    /// table's rows): the block's ground has its rounded corners and margins there.
    struct Edge: Equatable {
        var first = true
        var last = true
    }

    enum Content {
        case text(AttributedString, TextStyle)
        case properties(FrontMatter)
        /// One line of a code block (or of raw HTML, or of the front matter).
        case code(AttributedString, Edge)
        case tableRow([AttributedString], header: Bool, table: MarkdownTable, Edge)
        case rule
        /// A paragraph that is one picture; `source` is what the file says (a path or a URL).
        case image(source: String, alt: String)
    }

    let id: Int
    /// .added: a changed block of the new version; .removed: its old version; .context: unchanged.
    let change: RowKind
    /// A block of the old (HEAD) version; its lines are numbered there.
    let isOld: Bool
    /// The source lines the block was made from.
    let lines: ClosedRange<Int>
    /// Notes ending on one of these lines are shown under the row: its own lines and the ones
    /// after it that make no row (blank lines, code fences).
    var noteLines: ClosedRange<Int>
    /// The lines a note on the row is about (nil: it can't be annotated). A block of the old
    /// version can only be annotated on its removed lines.
    let key: LineKey?
    let endLine: Int?
    var content: Content
    /// The block's Markdown source (Copy Line).
    let source: String
    let quoteDepth: Int
    let listDepth: Int
    let marker: Marker?
    /// An unchanged block's first line in the old version: its number on the left side.
    var oldNumber: Int? = nil
}

/// A table's cells as plain text, to give every row the same column widths.
final class MarkdownTable: @unchecked Sendable {
    enum Alignment { case leading, center, trailing }

    let alignments: [Alignment]
    fileprivate(set) var cells: [[String]] = []
    private var cache: (key: String, widths: [CGFloat])?

    init(alignments: [Alignment]) { self.alignments = alignments }

    /// Column widths for the font the table is shown in: as wide as the widest cell, within
    /// limits (longer cells wrap).
    @MainActor
    func widths(font: NSFont, maxWidth: CGFloat) -> [CGFloat] {
        let key = "\(font.fontName)|\(font.pointSize)|\(maxWidth)"
        if let cache, cache.key == key { return cache.widths }
        var widths = [CGFloat](repeating: 0, count: alignments.count)
        for row in cells {
            for (i, cell) in row.enumerated() where i < widths.count {
                let width = (cell as NSString).size(withAttributes: [.font: font]).width
                widths[i] = max(widths[i], ceil(width))
            }
        }
        // Room for the cell's padding, and for inline code, which is wider than measured.
        widths = widths.map { min(max($0 * 1.08 + 18, 44), 380) }
        let total = widths.reduce(0, +)
        if total > maxWidth { widths = widths.map { $0 * maxWidth / total } }
        cache = (key, widths)
        return widths
    }
}

/// Observe the same reading preferences in Hoot and Quick Look, using each view's defaults store.
struct MarkdownColumn: DynamicProperty {
    @AppStorage(MarkdownRenderer.fullWidthKey) private var fullWidth = false
    @AppStorage(MarkdownRenderer.hideLineNumbersKey) private var hideLineNumbers = false
    @AppStorage(FontPrefs.markdownSize) private var size = FontPrefs.defaultMarkdownSize
    @AppStorage(FontPrefs.markdownWidthFactor) private var factor = FontPrefs.defaultMarkdownWidthFactor

    var limit: CGFloat {
        fullWidth ? .infinity : FontPrefs.readingWidth(size: size, factor: factor)
    }

    /// Only rendered blocks can opt out of the window's line-number column.
    func gutter(_ width: CGFloat) -> CGFloat { hideLineNumbers ? 0 : width }
}

enum MarkdownRenderer {
    static let key = "renderMarkdown"
    /// Larger files are shown as source.
    static let maxBytes = 400_000
    static let fullWidthKey = "fullWidthMarkdown"
    static let hideLineNumbersKey = "hideRenderedMarkdownLineNumbers"

    /// The app and Quick Look share the column choice, but have different margins.
    static func columnWidth(available: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(120, available), limit)
    }

    /// View → Render Markdown.
    static var isOn: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static func handles(_ path: String) -> Bool {
        SyntaxLanguage.detect(path: path) == .markdown
    }

    /// Appearance and syntax highlighting for rendered Markdown.
    struct Style {
        var styler: ThemeStyler?
        var tabWidth: Int
        var dark: Bool
        /// Nil: no syntax highlighting.
        var isStyled: ((String) -> Bool)?
    }

    /// Keep the theme's full text contrast for headings and strong emphasis.
    private struct Palette {
        let body: Color
        let link: AttributeContainer

        init(_ style: Style) {
            let theme = style.styler?.theme
            let background = theme?.background ?? NSColor(hex: style.dark ? 0x1E1E1E : 0xFFFFFF)
            let prose = theme?.text.map { background.over($0, alpha: 0.75) }
                ?? NSColor(hex: style.dark ? 0xC6C6C6 : 0x535353)
            let blue = NSColor(hex: background.luminance < 0.18 ? 0xACCBEB : 0x365E85)
            body = Color(nsColor: prose.readable(on: background))
            let ink = Color(nsColor: blue.readable(on: background))
            var attributes = AttributeContainer()
            attributes.foregroundColor = ink
            attributes.swiftUI.underlineStyle = Text.LineStyle(color: ink.opacity(0.54))
            link = attributes
        }
    }

    // MARK: Blocks of one version

    /// A block of one version of the file, before the versions are put together.
    fileprivate struct Block {
        var lines: ClosedRange<Int>
        /// Lines that belong to the block without being shown (code fences): a change there
        /// changes the block.
        var fences: [Int] = []
        var content: MarkdownRow.Content
        var source: String
        var quoteDepth = 0
        var listDepth = 0
        var marker: MarkdownRow.Marker?
    }

    private struct Piece {
        let text: String
        let intent: InlinePresentationIntent
        let link: URL?
        let image: URL?
        let column: Int?
    }

    private struct RunGroup {
        let key: Int
        let components: [PresentationIntent.IntentType]
        var pieces: [Piece] = []
        var first = Int.max
        var last = 0
        var hasLines: Bool { first <= last }
    }

    /// One document without a synthetic Git diff or a second set of side-by-side rows.
    static func preview(_ text: String, style: Style) -> [MarkdownRow]? {
        guard text.utf8.count <= maxBytes, let blocks = blocks(of: text, style: style) else { return nil }
        let contents = joinedEdges(blocks.map(\.content))
        return blocks.enumerated().map { index, block in
            MarkdownRow(id: index, change: .context, isOld: false, lines: block.lines,
                        noteLines: block.lines, key: nil, endLine: nil, content: contents[index],
                        source: block.source, quoteDepth: block.quoteDepth,
                        listDepth: block.listDepth, marker: block.marker)
        }
    }

    /// The file's blocks in order, or nil when it can't be parsed.
    fileprivate static func blocks(of raw: String, style: Style, firstChange: Int? = nil) -> [Block]? {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var source = text.components(separatedBy: "\n")
        if source.last == "" { source.removeLast() }
        guard !source.isEmpty else { return [] }
        let palette = Palette(style)

        func clamped(_ first: Int, _ last: Int) -> ClosedRange<Int> {
            let lower = min(max(first, 1), source.count)
            return lower...min(max(last, lower), source.count)
        }
        func sourceText(_ lines: ClosedRange<Int>) -> String {
            source[(lines.lowerBound - 1)...(lines.upperBound - 1)].joined(separator: "\n")
        }
        /// A line without its indentation and quote markers.
        func stripped(_ line: Int) -> Substring {
            source[line - 1].drop { $0 == " " || $0 == "\t" || $0 == ">" }
        }

        var blocks: [Block] = []

        /// One row per line of code: the lines can be annotated one by one, like in a diff.
        func addCode(_ code: [String], firstLine: Int, fences: [Int], language: SyntaxLanguage?,
                     quoteDepth: Int = 0, listDepth: Int = 0) {
            var tokens: [[TokenRun]]?
            if let language, let isStyled = style.isStyled {
                tokens = syntaxHighlighter.lineTokens(for: code.joined(separator: "\n"), language: language,
                                                      isStyled: isStyled)
            }
            for (i, line) in code.enumerated() {
                let text = DiffRenderer.attributed(
                    DiffLine(kind: .context, text: line.isEmpty ? " " : line, oldNo: nil, newNo: nil),
                    highlight: nil, tokens: line.isEmpty ? [] : (tokens?[safe: i] ?? []),
                    styler: style.styler, tabWidth: style.tabWidth)
                let number = firstLine + i
                blocks.append(Block(lines: number...number, fences: fences,
                                    content: .code(text, .init(first: i == 0, last: i == code.count - 1)),
                                    source: line, quoteDepth: quoteDepth, listDepth: listDepth))
            }
        }

        // A changed YAML header stays line-by-line so a deletion, including a comment,
        // remains visible and individually annotatable. Preserve the body's source positions.
        var body = text
        if source[0] == "---", source.count > 2,
           let close = source.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }), close > 1 {
            let header = source[1..<close]
            let yaml = header.joined(separator: "\n")
            let firstKey = header.first { !$0.isEmpty && !$0.hasPrefix("#") }
            let properties = FrontMatter(yaml, linkStyle: palette.link)
            if let properties, (firstChange ?? .max) > close + 1 {
                blocks.append(Block(lines: 2...close, fences: [1, close + 1],
                                    content: .properties(properties), source: yaml))
            } else if properties != nil || firstKey?.range(of: #"^[A-Za-z0-9_"'-]+\s*:"#, options: .regularExpression) != nil {
                addCode(Array(header), firstLine: 2, fences: [1, close + 1], language: .yaml)
            }
            if !blocks.isEmpty {
                body = ([String](repeating: "", count: close + 1) + source[(close + 1)...]).joined(separator: "\n")
            }
        }

        // Definition lists (Markdown Extra, Pandoc): a term, then its definitions on lines that
        // start with ": ". The parser doesn't know them, so each definition goes to it as a list
        // item ("- " for ": ", the same width, so the positions stay); the list items that start
        // on these lines are definitions.
        var definitions = Set<Int>()
        var parsedLines = body.components(separatedBy: "\n")
        var openFence: String?
        var before: Substring? // the last line with text, outside code blocks
        for (index, line) in parsedLines.enumerated() {
            let content = line.drop { $0 == " " }
            let indent = line.count - content.count
            if let fence = openFence {
                if indent < 4, content.hasPrefix(fence) { openFence = nil }
                continue
            }
            guard !content.isEmpty else { continue }
            if indent < 4, content.hasPrefix("```") || content.hasPrefix("~~~") {
                openFence = String(content.prefix(3))
            } else if indent < 4, content.hasPrefix(":"), let space = content.dropFirst().first, space == " " || space == "\t",
                      content.dropFirst().contains(where: { !$0.isWhitespace }),
                      let before, !"#|>`~".contains(before.first ?? "#"), !isRule(before) {
                definitions.insert(index + 1)
                parsedLines[index] = String(repeating: " ", count: indent) + "-" + content.dropFirst()
            }
            before = content
        }
        if !definitions.isEmpty { body = parsedLines.joined(separator: "\n") }

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.appliesSourcePositionAttributes = true
        options.failurePolicy = .returnPartiallyParsedIfPossible
        guard let parsed = try? AttributedString(markdown: body, options: options) else { return nil }

        // Runs of the same block (of the same table row) belong together.
        var groups: [RunGroup] = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            var key = -1 // no block around it (raw HTML): a group of its own
            var column: Int?
            if let leaf = components.first {
                key = leaf.identity
                if case .tableCell(let index) = leaf.kind, components.count > 1 {
                    key = components[1].identity
                    column = index
                }
            }
            if key == -1 || groups.last?.key != key { groups.append(RunGroup(key: key, components: components)) }
            let last = groups.count - 1
            groups[last].pieces.append(Piece(text: String(parsed[run.range].characters),
                                             intent: run.inlinePresentationIntent ?? [],
                                             link: run.link, image: run.imageURL, column: column))
            if let position = run.markdownSourcePosition {
                groups[last].first = min(groups[last].first, position.startLine)
                groups[last].last = max(groups[last].last, position.endLine)
            }
        }

        var markedItems = Set<Int>()
        var tables: [Int: MarkdownTable] = [:]
        var tableRows: [Int: Int] = [:] // table → index of its last row in blocks

        for group in groups {
            let components = group.components
            let quoteDepth = components.filter { if case .blockQuote = $0.kind { true } else { false } }.count
            var listDepth = 0
            var marker: MarkdownRow.Marker?
            for (i, component) in components.enumerated() {
                guard case .listItem(let ordinal) = component.kind else { continue }
                listDepth += 1
                // The innermost item's marker goes in front of the item's first block.
                guard listDepth == 1, markedItems.insert(component.identity).inserted else { continue }
                if i + 1 < components.count, case .orderedList = components[i + 1].kind {
                    marker = .number(ordinal)
                } else {
                    marker = .bullet
                }
            }

            guard let leaf = components.first else {
                // Raw HTML: shown as it's written, line by line.
                guard group.hasLines else { continue }
                let lines = clamped(group.first, group.last)
                var html = group.pieces.map(\.text).joined().components(separatedBy: "\n")
                while html.last?.isEmpty == true { html.removeLast() }
                if html.count == lines.count {
                    addCode(html, firstLine: lines.lowerBound, fences: [], language: .html)
                } else {
                    addCode([html.joined(separator: "\n")], firstLine: lines.lowerBound, fences: [], language: nil)
                    blocks[blocks.count - 1].lines = lines
                    blocks[blocks.count - 1].source = sourceText(lines)
                }
                continue
            }

            switch leaf.kind {
            case .codeBlock(let hint):
                guard group.hasLines else { continue }
                let lines = clamped(group.first, group.last)
                var code = group.pieces.map(\.text).joined().components(separatedBy: "\n")
                if code.last == "" { code.removeLast() }
                func isFence(_ line: Int) -> Bool {
                    stripped(line).hasPrefix("```") || stripped(line).hasPrefix("~~~")
                }
                let fenced = isFence(lines.lowerBound)
                let closed = fenced && lines.count > 1 && isFence(lines.upperBound)
                let first = lines.lowerBound + (fenced ? 1 : 0)
                let last = lines.upperBound - (closed ? 1 : 0)
                if !code.isEmpty, code.count == last - first + 1 {
                    let fences = fenced ? (closed ? [lines.lowerBound, lines.upperBound] : [lines.lowerBound]) : []
                    addCode(code, firstLine: first, fences: fences, language: hint.flatMap(language),
                            quoteDepth: quoteDepth, listDepth: listDepth)
                } else if !code.isEmpty {
                    // The lines can't be told apart (a fence next to a list marker, …): one row.
                    addCode([code.joined(separator: "\n")], firstLine: lines.lowerBound, fences: [], language: nil,
                            quoteDepth: quoteDepth, listDepth: listDepth)
                    blocks[blocks.count - 1].lines = lines
                    blocks[blocks.count - 1].source = sourceText(lines)
                }

            case .tableCell:
                guard group.hasLines, components.count > 2, case .table(let columns) = components[2].kind
                else { continue }
                let id = components[2].identity
                let table = tables[id] ?? MarkdownTable(alignments: columns.map { column -> MarkdownTable.Alignment in
                    switch column.alignment {
                    case .center: return .center
                    case .right: return .trailing
                    default: return .leading
                    }
                })
                tables[id] = table
                var isHeader = false
                if case .tableHeaderRow = components[1].kind { isHeader = true }
                var cells = [AttributedString](repeating: AttributedString(), count: columns.count)
                for piece in group.pieces {
                    guard let column = piece.column, cells.indices.contains(column) else { continue }
                    cells[column] += inline([piece], palette: palette, body: !isHeader).text
                }
                table.cells.append(cells.map { String($0.characters) })
                let lines = clamped(group.first, group.first)
                if let previous = tableRows[id], case .tableRow(let c, let h, let t, var edge) = blocks[previous].content {
                    edge.last = false
                    blocks[previous].content = .tableRow(c, header: h, table: t, edge)
                }
                let isFirst = tableRows[id] == nil
                tableRows[id] = blocks.count
                blocks.append(Block(lines: lines,
                                    content: .tableRow(cells, header: isHeader, table: table,
                                                       .init(first: isFirst, last: true)),
                                    source: sourceText(lines), quoteDepth: quoteDepth, listDepth: listDepth))

            case .thematicBreak:
                // It has no text, so no position: the first line after the block before it that
                // reads as a rule.
                let after = blocks.last?.lines.upperBound ?? 0
                guard after < source.count,
                      let line = ((after + 1)...source.count).first(where: { isRule(stripped($0)) }) else { continue }
                blocks.append(Block(lines: line...line, content: .rule, source: source[line - 1],
                                    quoteDepth: quoteDepth, listDepth: listDepth))

            default:
                guard group.hasLines else { continue }
                var lines = clamped(group.first, group.last)
                var styleOfText = MarkdownRow.TextStyle.body
                if case .header(let level) = leaf.kind {
                    styleOfText = .heading(level)
                    // A heading underlined with === or --- includes that line.
                    if !stripped(lines.lowerBound).hasPrefix("#"), lines.upperBound < source.count {
                        let under = stripped(lines.upperBound + 1).trimmingCharacters(in: .whitespaces)
                        if !under.isEmpty, under.allSatisfy({ $0 == "=" }) || under.allSatisfy({ $0 == "-" }) {
                            lines = lines.lowerBound...(lines.upperBound + 1)
                        }
                    }
                }
                let parts = inline(group.pieces, palette: palette, body: styleOfText == .body)
                var text = parts.text
                if marker == .bullet, definitions.contains(lines.lowerBound) {
                    marker = .definition
                } else if marker != nil {
                    // A task list item: "[ ]" or "[x]" in front of its text.
                    let start = String(text.characters.prefix(4)).lowercased()
                    if start == "[ ] " || start == "[x] " {
                        marker = .task(done: start == "[x] ")
                        text.removeSubrange(text.startIndex..<text.characters.index(text.startIndex, offsetBy: 4))
                    }
                }
                let content: MarkdownRow.Content
                if let image = parts.image, styleOfText == .body {
                    content = .image(source: image.source, alt: image.alt)
                } else {
                    content = .text(text, styleOfText)
                }
                blocks.append(Block(lines: lines, content: content, source: sourceText(lines),
                                    quoteDepth: quoteDepth, listDepth: listDepth, marker: marker))
            }
        }

        // In the file's order (the front matter's lines come first already).
        blocks = blocks.enumerated().sorted {
            $0.element.lines.lowerBound != $1.element.lines.lowerBound
                ? $0.element.lines.lowerBound < $1.element.lines.lowerBound : $0.offset < $1.offset
        }.map(\.element)

        // The paragraph in front of a definition (and of what belongs to earlier definitions of
        // the same term) is its term.
        for index in blocks.indices where blocks[index].marker == .definition {
            let definition = blocks[index]
            guard let term = blocks[..<index].lastIndex(where: { $0.listDepth < definition.listDepth }),
                  blocks[term].listDepth == definition.listDepth - 1, blocks[term].marker == nil,
                  blocks[term].quoteDepth == definition.quoteDepth,
                  case .text(let text, .body) = blocks[term].content else { continue }
            blocks[term].content = .text(text, .term)
        }
        return blocks
    }

    /// "---", "***" or "___" (three or more, spaces between them allowed).
    private static func isRule(_ line: Substring) -> Bool {
        let marks = line.filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// The grammar for a code block's language ("python", "py", "sh", …).
    private static func language(_ hint: String) -> SyntaxLanguage? {
        let name = String(hint.lowercased().prefix { $0.isLetter || $0.isNumber || "+-_#".contains($0) })
        let aliases: [String: SyntaxLanguage] = ["shell": .bash, "console": .bash, "golang": .go,
                                                 "python3": .python, "jsonc": .json]
        return SyntaxLanguage(rawValue: name) ?? aliases[name] ?? SyntaxLanguage.detect(path: "x.\(name)")
    }

    /// A block's text with its inline styles. `image` is set when the text is just one picture.
    private static func inline(_ pieces: [Piece], palette: Palette, body: Bool)
        -> (text: AttributedString, image: (source: String, alt: String)?) {
        var result = AttributedString()
        var images: [(source: String, alt: String)] = []
        var hasText = false
        for piece in pieces {
            if let url = piece.image {
                images.append((url.relativeString, piece.text))
                var alt = AttributedString(piece.text.isEmpty ? "[image]" : "[image: \(piece.text)]")
                alt.foregroundColor = .secondary
                result += alt
                continue
            }
            if !piece.text.allSatisfy(\.isWhitespace) { hasText = true }
            var part = AttributedString(piece.text)
            let styles = piece.intent.intersection([.emphasized, .stronglyEmphasized, .code, .strikethrough])
            if !styles.isEmpty { part.inlinePresentationIntent = styles }
            if piece.intent.contains(.code) { part.backgroundColor = Color.primary.opacity(0.08) }
            // Links look like links but aren't followed: a click marks the block.
            if piece.link != nil {
                part.mergeAttributes(palette.link)
            } else if body && !styles.contains(.stronglyEmphasized) {
                part.foregroundColor = palette.body
            }
            result += part
        }
        return (result, !hasText && images.count == 1 ? images[0] : nil)
    }

    // MARK: Old and new together

    /// A block of either version, placed in the diff.
    fileprivate struct Entry {
        var block: Block
        let isOld: Bool
        /// Where its first line stands in the diff.
        let place: Int
        let changed: Bool
    }

    /// Place Markdown blocks in the same order as the whole-file diff without hunk headers.
    ///
    /// The unified rows already carry both line numbers and the change kind. Reuse
    /// those coordinates so folds, search and annotations agree on the source line.
    static func document(diff: RenderedDiff, old: String?, new: String?, style: Style) -> MarkdownDocument? {
        guard (old?.utf8.count ?? 0) <= maxBytes, (new?.utf8.count ?? 0) <= maxBytes else { return nil }
        let diffLines = diff.unified
        let lineTexts = diff.lineTexts
        guard !diffLines.isEmpty else { return nil }

        // Where each line stands in the diff, and how many changed lines come before a place.
        var newPlace: [Int: Int] = [:], oldPlace: [Int: Int] = [:]
        var changedBefore = [0]
        for (i, line) in diffLines.enumerated() {
            if line.kind != .removed, let number = line.newNo { newPlace[number] = i }
            if line.kind != .added, let number = line.oldNo { oldPlace[number] = i }
            changedBefore.append(changedBefore[i] + (line.kind == .context ? 0 : 1))
        }
        let hasChanges = changedBefore[diffLines.count] > 0
        // A file that is all new (or all deleted) has nothing to tell apart: no tint.
        let oneSided = diff.added == diffLines.count || diff.removed == diffLines.count

        /// A block is changed when a line was added or removed between its first and last
        /// line, or on one of its fences.
        func placed(_ block: Block, isOld: Bool, after: Int) -> Entry {
            let places = isOld ? oldPlace : newPlace
            guard let first = places[block.lines.lowerBound], let last = places[block.lines.upperBound],
                  first <= last else { return Entry(block: block, isOld: isOld, place: after, changed: false) }
            let changed = changedBefore[last + 1] - changedBefore[first] > 0
                || block.fences.contains { fence in places[fence].map { diffLines[$0].kind != .context } ?? false }
            return Entry(block: block, isOld: isOld, place: first, changed: changed)
        }

        let firstChange = oneSided ? nil : diffLines.firstIndex { $0.kind != .context }.map { $0 + 1 }
        var entries: [Entry] = []
        if let new {
            guard let newBlocks = blocks(of: new, style: style, firstChange: firstChange) else { return nil }
            for block in newBlocks { entries.append(placed(block, isOld: false, after: entries.last?.place ?? 0)) }
        }
        if let old, hasChanges || new == nil {
            guard let oldBlocks = blocks(of: old, style: style, firstChange: firstChange) else { return nil }
            var last = 0
            for block in oldBlocks {
                let entry = placed(block, isOld: true, after: last)
                last = entry.place
                // A deleted file is shown as it was; otherwise only what changed.
                if entry.changed || new == nil { entries.append(entry) }
            }
        }
        // In the diff's order; where an old and a new block start on the same line, old first.
        entries = entries.enumerated().sorted { a, b in
            if a.element.place != b.element.place { return a.element.place < b.element.place }
            if a.element.isOld != b.element.isOld { return a.element.isOld }
            return a.offset < b.offset
        }.map(\.element)

        if !oneSided { entries = paired(entries, dark: style.dark) }
        // Each block's edges as they are in its own version, and as they are stacked.
        let ownContents = entries.map(\.block.content)
        let stackedContents = joinedEdges(ownContents)

        var rows: [MarkdownRow] = []
        for (index, entry) in entries.enumerated() {
            let block = entry.block
            var key: LineKey?
            var endLine: Int?
            if entry.isOld {
                // The first run of removed lines in the block.
                if let first = block.lines.first(where: { lineTexts[LineKey(side: .removed, line: $0)] != nil }) {
                    var last = first
                    while last < block.lines.upperBound, lineTexts[LineKey(side: .removed, line: last + 1)] != nil {
                        last += 1
                    }
                    key = LineKey(side: .removed, line: first)
                    endLine = last > first ? last : nil
                }
            } else if let first = lineTexts.key(line: block.lines.lowerBound, oldSide: false),
                      block.lines.allSatisfy({ lineTexts.text(line: $0, oldSide: false) != nil }) {
                key = first
                endLine = block.lines.count > 1 ? block.lines.upperBound : nil
            }
            let change: RowKind = !entry.changed || oneSided ? .context : (entry.isOld ? .removed : .added)
            var row = MarkdownRow(id: rows.count, change: change, isOld: entry.isOld, lines: block.lines,
                                  noteLines: block.lines, key: key, endLine: endLine,
                                  content: stackedContents[index], source: block.source,
                                  quoteDepth: block.quoteDepth, listDepth: block.listDepth, marker: block.marker)
            if !entry.isOld, let place = newPlace[block.lines.lowerBound], diffLines[place].kind == .context {
                row.oldNumber = diffLines[place].oldNo
            }
            rows.append(row)
        }

        // Each row also shows the notes on the lines up to the next row of its version.
        for isOld in [false, true] {
            let indices = rows.indices.filter { rows[$0].isOld == isOld }
            for (n, i) in indices.enumerated() {
                let lower = n == 0 ? min(1, rows[i].lines.lowerBound) : rows[i].lines.lowerBound
                var upper = Int.max
                if n + 1 < indices.count { upper = rows[indices[n + 1]].lines.lowerBound - 1 }
                rows[i].noteLines = lower...max(upper, lower)
            }
        }

        var starts: [Int] = []
        var inChange = false
        for row in rows {
            let changed = row.change != .context
            if changed && !inChange { starts.append(row.id) }
            inChange = changed
        }

        let split = sideBySide(rows, ownContents: ownContents, oneSided: oneSided)
        var splitStarts: [Int] = []
        inChange = false
        for row in split {
            let changed = [row.left, row.right].contains { $0.map { $0.change != .context } ?? false }
            if changed && !inChange { splitStarts.append(row.id) }
            inChange = changed
        }
        return MarkdownDocument(rows: rows, split: split, changeStarts: starts, splitChangeStarts: splitStarts)
    }

    /// The stacked rows side by side. An unchanged block stands on both sides; a run of old
    /// blocks stands beside the new blocks that follow it, one beside one, and whichever side
    /// has more goes on beside nothing. A file that is all new (or all deleted) has one side.
    ///
    /// - Parameter ownContents: each row's content with its edges as they are in its own
    ///   version: a side's rows are joined on their own (see `joinedEdges`).
    private static func sideBySide(_ rows: [MarkdownRow], ownContents: [MarkdownRow.Content],
                                   oneSided: Bool) -> [MarkdownSplitRow] {
        var pairs: [(left: Int?, right: Int?)] = []
        var i = 0
        while i < rows.count {
            if oneSided {
                pairs.append(rows[i].isOld ? (i, nil) : (nil, i))
                i += 1
            } else if rows[i].change == .context {
                pairs.append((i, i))
                i += 1
            } else {
                var olds: [Int] = [], news: [Int] = []
                while i < rows.count, rows[i].change == .removed { olds.append(i); i += 1 }
                while i < rows.count, rows[i].change == .added { news.append(i); i += 1 }
                for n in 0..<max(olds.count, news.count) { pairs.append((olds[safe: n], news[safe: n])) }
            }
        }

        func side(_ indices: [Int]) -> [Int: MarkdownRow.Content] {
            Dictionary(zip(indices, joinedEdges(indices.map { ownContents[$0] })), uniquingKeysWith: { a, _ in a })
        }
        var left = side(pairs.compactMap(\.left)), right = side(pairs.compactMap(\.right))
        // Two lines of a code block (rows of a table) beside each other end together: the margin
        // of an edge that only one of them has would be a gap in the other one's block.
        for pair in pairs {
            guard let l = pair.left, let r = pair.right, l != r, let a = left[l], let b = right[r] else { continue }
            switch (a, b) {
            case (.code(let x, let edgeX), .code(let y, let edgeY)):
                let edge = MarkdownRow.Edge(first: edgeX.first && edgeY.first, last: edgeX.last && edgeY.last)
                left[l] = .code(x, edge)
                right[r] = .code(y, edge)
            case (.tableRow(let x, let headerX, let tableX, let edgeX), .tableRow(let y, let headerY, let tableY, let edgeY)):
                let edge = MarkdownRow.Edge(first: edgeX.first && edgeY.first, last: edgeX.last && edgeY.last)
                left[l] = .tableRow(x, header: headerX, table: tableX, edge)
                right[r] = .tableRow(y, header: headerY, table: tableY, edge)
            default:
                break
            }
        }
        func row(_ index: Int?, _ contents: [Int: MarkdownRow.Content]) -> MarkdownRow? {
            guard let index else { return nil }
            var row = rows[index]
            if let content = contents[index] { row.content = content }
            return row
        }
        return pairs.enumerated().map { n, pair in
            MarkdownSplitRow(id: n, left: row(pair.left, left), right: row(pair.right, right))
        }
    }

    /// Looks at each run of old blocks followed by new ones. An old block that reads exactly
    /// like one of the new ones (its lines were only re-wrapped) is left out. When as many old
    /// as new blocks are left, they are taken as pairs, and the part that changed is
    /// highlighted in both.
    private static func paired(_ entries: [Entry], dark: Bool) -> [Entry] {
        var entries = entries
        var drop = Set<Int>()
        var i = 0
        while i < entries.count {
            guard entries[i].isOld, entries[i].changed else { i += 1; continue }
            var j = i
            while j < entries.count, entries[j].isOld, entries[j].changed { j += 1 }
            var k = j
            while k < entries.count, !entries[k].isOld, entries[k].changed { k += 1 }

            // Old blocks that are among the new ones as they are, in the same order.
            var olds: [Int] = []
            var matched = Set<Int>()
            // Index each run once. A rewritten list used to scan all new items for
            // every old one. Pop from the end to keep the earliest in-order match.
            var positions: [Appearance: [Int]] = [:]
            for new in (j..<k).reversed() {
                if let key = Appearance(entries[new].block) {
                    positions[key, default: []].append(new)
                }
            }
            var from = j
            for old in i..<j {
                guard let key = Appearance(entries[old].block) else { olds.append(old); continue }
                while let first = positions[key]?.last, first < from {
                    positions[key]?.removeLast()
                }
                if let match = positions[key]?.popLast() {
                    drop.insert(old)
                    matched.insert(match)
                    from = match + 1
                } else {
                    olds.append(old)
                }
            }
            let news = (j..<k).filter { !matched.contains($0) }
            if olds.count == news.count {
                for (old, new) in zip(olds, news) {
                    switch (entries[old].block.content, entries[new].block.content) {
                    case (.text(let a, let styleA), .text(let b, let styleB)):
                        if let (x, y) = highlighted(a, b, dark: dark) {
                            entries[old].block.content = .text(x, styleA)
                            entries[new].block.content = .text(y, styleB)
                        }
                    case (.code(let a, let edgeA), .code(let b, let edgeB)):
                        if let (x, y) = highlighted(a, b, dark: dark) {
                            entries[old].block.content = .code(x, edgeA)
                            entries[new].block.content = .code(y, edgeB)
                        }
                    default:
                        break
                    }
                }
            }
            i = k
        }
        return entries.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    /// Only the visible parts of a block matter when matching it across versions.
    /// Ignore source positions, code fences and the table's other rows.
    private struct Appearance: Hashable {
        enum Content: Hashable {
            case text(AttributedString, MarkdownRow.TextStyle)
            case code(AttributedString)
            case tableRow([AttributedString], Bool)
            case rule
            case image(String, String)
        }

        let marker: MarkdownRow.Marker?
        let listDepth: Int
        let quoteDepth: Int
        let content: Content

        init?(_ block: Block) {
            marker = block.marker
            listDepth = block.listDepth
            quoteDepth = block.quoteDepth
            switch block.content {
            case .text(let text, let style): content = .text(text, style)
            case .code(let text, _): content = .code(text)
            case .tableRow(let cells, let header, _, _): content = .tableRow(cells, header)
            case .rule: content = .rule
            case .image(let source, let alt): content = .image(source, alt)
            case .properties: return nil
            }
        }
    }

    /// The two texts with the part between their common start and end highlighted, or nil when
    /// they have next to nothing in common.
    private static func highlighted(_ old: AttributedString, _ new: AttributedString,
                                    dark: Bool) -> (AttributedString, AttributedString)? {
        let (a, b) = DiffRenderer.changedRanges(String(old.characters), String(new.characters))
        guard let a, let b else { return nil }
        func mark(_ text: AttributedString, _ range: Range<Int>, _ kind: RowKind) -> AttributedString {
            guard !range.isEmpty, let color = DiffStyle.highlightBackground(kind, dark: dark) else { return text }
            var text = text
            let start = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let span = start..<text.characters.index(start, offsetBy: range.count)
            text[span].backgroundColor = Color(nsColor: color)
            // A link or syntax color can lose contrast on the stronger word-level tint.
            for run in text[span].runs {
                guard let ink = run.swiftUI.foregroundColor else { continue }
                let foreground = NSColor(ink)
                let readable = foreground.readable(on: color)
                if readable != foreground { text[run.range].foregroundColor = Color(nsColor: readable) }
            }
            return text
        }
        return (mark(old, a, .removed), mark(new, b, .added))
    }

    /// Lines of a code block (rows of a table) that follow each other are one block on screen,
    /// also where an old line stands between the new ones: only its outer rows are edges.
    private static func joinedEdges(_ contents: [MarkdownRow.Content]) -> [MarkdownRow.Content] {
        func edge(_ content: MarkdownRow.Content) -> (edge: MarkdownRow.Edge, isCode: Bool)? {
            switch content {
            case .code(_, let edge): return (edge, true)
            case .tableRow(_, _, _, let edge): return (edge, false)
            default: return nil
            }
        }
        let edges = contents.map(edge)
        var contents = contents
        for i in contents.indices {
            guard let current = edges[i] else { continue }
            var own = current.edge
            if own.first, i > 0, let before = edges[i - 1], before.isCode == current.isCode, !before.edge.last {
                own.first = false
            }
            if own.last, i + 1 < contents.count, let after = edges[i + 1], after.isCode == current.isCode,
               !after.edge.first {
                own.last = false
            }
            switch contents[i] {
            case .code(let text, _):
                contents[i] = .code(text, own)
            case .tableRow(let cells, let header, let table, _):
                contents[i] = .tableRow(cells, header: header, table: table, own)
            default:
                break
            }
        }
        return contents
    }
}
