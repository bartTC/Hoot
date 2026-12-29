import AppKit
import SwiftUI

// MARK: - Notes on rendered blocks

extension RepoModel {
    /// What goes under a rendered block: the notes ending on one of `lines` (see
    /// `MarkdownRow.noteLines`), with the open editor in place of the note it edits, or after
    /// them for a new note.
    func noteItems(path: String, lines: ClosedRange<Int>, oldSide: Bool) -> [NoteItem] {
        func ends(_ anchor: NoteAnchor) -> Bool {
            guard anchor.path == path, let key = anchor.key, key.isOldSide == oldSide else { return false }
            return lines.contains(anchor.endLine ?? key.line)
        }
        let open = editing?.note
        var items = annotations.filter { ends($0.anchor) }.map { $0.id == open?.id ? NoteItem.editor : .note($0) }
        if let open, ends(open.anchor), !items.contains(.editor) { items.append(.editor) }
        return items
    }

    /// Whether one of the lines belongs to a note on several lines, or to the lines being
    /// annotated right now.
    func isInRange(path: String, lines: ClosedRange<Int>, oldSide: Bool) -> Bool {
        func covers(_ anchor: NoteAnchor) -> Bool {
            guard anchor.path == path, let key = anchor.key, let endLine = anchor.endLine,
                  key.isOldSide == oldSide else { return false }
            return key.line <= lines.upperBound && lines.lowerBound <= endLine
        }
        if let open = editing?.note.anchor, covers(open) { return true }
        return annotations.contains { covers($0.anchor) }
    }
}

// MARK: - Folded text

extension RepoModel {
    /// A rendered Markdown file's rows as the diff area shows them stacked: far from every
    /// change, the unchanged text is folded away (see `MarkdownDocument.items`).
    ///
    /// - Parameter commit: the commit the file is shown in (History); nil for the working
    ///   tree's file. A commit's file has folds of its own, and none of the notes.
    func markdownItems(_ document: MarkdownDocument, path: String, context: Int,
                       commit: String? = nil) -> [MarkdownItem<MarkdownRow>] {
        document.items(context: context, unfolded: unfoldedMarkdown[Self.foldsKey(path, commit)] ?? [],
                       pinned: hasNote(path: path, notes: commit == nil))
    }

    /// The same, side by side.
    func markdownSplitItems(_ document: MarkdownDocument, path: String, context: Int,
                            commit: String? = nil) -> [MarkdownItem<MarkdownSplitRow>] {
        document.splitItems(context: context, unfolded: unfoldedMarkdown[Self.foldsKey(path, commit)] ?? [],
                            pinned: hasNote(path: path, notes: commit == nil))
    }

    /// What `unfoldedMarkdown` knows a file by.
    private static func foldsKey(_ path: String, _ commit: String?) -> String {
        commit.map { "\($0):\(path)" } ?? path
    }

    /// Tells the blocks of a file that a note (or the open editor) is on or under: they are
    /// never folded away.
    private func hasNote(path: String, notes: Bool) -> (MarkdownRow) -> Bool {
        guard notes else { return { _ in false } }
        var anchors = annotations.map(\.anchor)
        if let open = editing?.note.anchor { anchors.append(open) }
        let spans = anchors.compactMap { anchor -> (oldSide: Bool, lines: ClosedRange<Int>)? in
            guard anchor.path == path, let key = anchor.key else { return nil }
            return (key.isOldSide, key.line...max(anchor.endLine ?? key.line, key.line))
        }
        guard !spans.isEmpty else { return { _ in false } }
        return { row in spans.contains { $0.oldSide == row.isOld && $0.lines.overlaps(row.noteLines) } }
    }

    func unfold(_ fold: MarkdownFold, path: String, commit: String? = nil) {
        unfoldedMarkdown[Self.foldsKey(path, commit), default: []].insert(fold.key)
    }

    /// Unfolds every fold of a file (⇧-click on one of them). The folds above unfold too, so
    /// the diff view scrolls the fold's first row to where the fold stood.
    ///
    /// - Parameter height: how far down the scroll view the fold stands (0...1).
    func unfoldAll(from fold: MarkdownFold, at height: CGFloat, path: String, commit: String? = nil) {
        rowToKeep = MarkdownRowPlace(path: path, row: fold.rows.lowerBound,
                                     anchor: UnitPoint(x: 0, y: min(max(height, 0), 1)))
        unfoldedMarkdown[Self.foldsKey(path, commit), default: []].insert(MarkdownFold.allKey)
    }

    /// On a diff view's scroll view: after a file's folds were all unfolded, the row that
    /// stays in place is scrolled to (see `unfoldAll`).
    func keepRowInPlace(_ scroll: @escaping (MarkdownRowPlace) -> Void) {
        guard let place = rowToKeep else { return }
        rowToKeep = nil
        // Once the rows are there.
        DispatchQueue.main.async { scroll(place) }
    }

    /// Unfolds the fold a row is in, if it is in one (Find goes to a match there).
    func unfoldMarkdown(row: Int, of document: MarkdownDocument, path: String, layout: DiffMode,
                        context: Int, commit: String? = nil) {
        let folds = layout == .split
            ? markdownSplitItems(document, path: path, context: context, commit: commit).compactMap(\.fold)
            : markdownItems(document, path: path, context: context, commit: commit).compactMap(\.fold)
        if let fold = folds.first(where: { $0.rows.contains(row) }) { unfold(fold, path: path, commit: commit) }
    }
}

/// A row of a file and where it is to stand in the scroll view.
struct MarkdownRowPlace {
    let path: String
    let row: Int
    let anchor: UnitPoint
}

/// The row that stands for folded-away text (see `MarkdownFold`): how many lines it is, and
/// the heading the text after it stands under. A click unfolds the text, a ⇧-click all folded
/// text of the file.
struct MarkdownFoldView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffBlameWidth) private var blameWidth
    /// How far down the scroll view the row is (0: at its top, 1: at its bottom). Not state:
    /// it changes with every scroll, and nothing is drawn from it.
    @StateObject private var place = Unpublished<CGFloat>(0)
    @AppStorage(FontPrefs.markdownFamily) private var family = ""
    @AppStorage(FontPrefs.markdownSize) private var textSize = FontPrefs.defaultMarkdownSize
    let path: String
    /// The commit the file is shown in (History); nil for the working tree's file.
    var commit: String? = nil
    let fold: MarkdownFold
    let gutter: CGFloat
    @State private var hovered = false

    private var label: String {
        let lines = "\(fold.lines.count) unchanged lines"
        return fold.heading.map { "\(lines)  ·  \($0)" } ?? lines
    }

    var body: some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                model.unfoldAll(from: fold, at: place.value, path: path, commit: commit)
            } else {
                withAnimation(.easeOut(duration: 0.2)) { model.unfold(fold, path: path, commit: commit) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: textSize * 0.8, weight: .semibold))
                Text(label)
                    .font(Font(FontPrefs.markdownFont(family: family, size: (textSize * 0.9).rounded()) as CTFont))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(hovered ? .primary : .secondary)
            // Where the blocks' text starts: after the line number and the marker.
            .padding(.leading, (blameWidth ?? 0) + gutter + 4 + MarkdownCell.markerWidth + 14)
            .padding(.trailing, 16)
            // The room above and below is part of what can be clicked.
            .padding(.vertical, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointerStyle(.link)
        .onGeometryChange(for: CGFloat.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView), viewport.height > 0 else { return 0 }
            return proxy.frame(in: .scrollView).midY / viewport.height
        } action: { place.value = $0 }
        .help("Show the unchanged text (⇧-click: all of the file's)")
        .accessibilityLabel("Show \(fold.lines.count) unchanged lines")
    }
}

/// A value a view keeps without being drawn again when it changes.
private final class Unpublished<T>: ObservableObject {
    var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Rows

extension EnvironmentValues {
    /// How wide the content of a rendered Markdown block may be (see
    /// `MarkdownRenderer.contentWidth`).
    var markdownWidth: CGFloat {
        get { self[MarkdownWidthKey.self] }
        set { self[MarkdownWidthKey.self] = newValue }
    }
}

private struct MarkdownWidthKey: EnvironmentKey {
    static let defaultValue = MarkdownRenderer.maxWidth
}

extension MarkdownRenderer {
    /// Width for a block's content in a diff area of a width: what the line number, the marker
    /// and the margins leave of it (of half of it, side by side), and no more than `maxWidth`.
    static func contentWidth(in width: CGFloat, gutter: CGFloat, layout: DiffMode, blame: CGFloat?) -> CGFloat {
        let area = width - (blame ?? 0)
        let side = layout == .split ? (area - 1) / 2 : area
        return min(maxWidth, max(side - (gutter + 4 + MarkdownCell.markerWidth) - MarkdownCell.margins, 120))
    }
}

/// One block of a rendered Markdown file (see `MarkdownDocument`), stacked: the number of its
/// first source line, then the block, then the notes on it.
struct MarkdownRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffBlameWidth) private var blameWidth
    let path: String
    let row: MarkdownRow
    let gutter: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            MarkdownCell(model: model, path: path, row: row, rowID: row.id, column: 0,
                         number: row.lines.lowerBound, gutter: gutter)
            ForEach(annotatable ? model.noteItems(path: path, lines: row.noteLines, oldSide: row.isOld) : []) {
                MarkdownNoteItem(model: model, item: $0, gutter: gutter)
            }
        }
        // Where other files have a blame column (the page of all changes), keep in line with them.
        .besideBlameColumn(blameWidth)
    }
}

/// A row of a rendered Markdown file side by side: the old version's block on the left, the
/// new one's on the right, like the two halves of a line of a diff.
struct MarkdownSplitRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffBlameWidth) private var blameWidth
    let path: String
    let row: MarkdownSplitRow
    let gutter: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                side(row.left, column: 1)
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                side(row.right, column: 2)
            }
            .fixedSize(horizontal: false, vertical: true) // both halves take the taller height

            if annotatable { notes }
        }
        .besideBlameColumn(blameWidth)
    }

    @ViewBuilder
    private func side(_ block: MarkdownRow?, column: Int) -> some View {
        if let block {
            // An unchanged block is on both sides: on the left under its number in the old version.
            let number = column == 1 && !block.isOld ? block.oldNumber : block.lines.lowerBound
            MarkdownCell(model: model, path: path, row: block, rowID: row.id, column: column,
                         number: number, gutter: gutter, fillsHeight: true)
        } else {
            DiffStyle.fillerBG
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Notes (and the open editor) sit under the half they belong to; an unchanged block's
    /// span both.
    @ViewBuilder
    private var notes: some View {
        let left = row.left.map(items) ?? []
        let right = row.right.map(items) ?? []
        if !left.isEmpty, left == right {
            ForEach(left) { MarkdownNoteItem(model: model, item: $0, gutter: gutter) }
        } else if !left.isEmpty || !right.isEmpty {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) { ForEach(left) { MarkdownNoteItem(model: model, item: $0, gutter: gutter) } }
                    .frame(maxWidth: .infinity)
                VStack(spacing: 0) { ForEach(right) { MarkdownNoteItem(model: model, item: $0, gutter: gutter) } }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func items(_ block: MarkdownRow) -> [NoteItem] {
        model.noteItems(path: path, lines: block.noteLines, oldSide: block.isOld)
    }
}

/// A note under a block, or the editor it is written in.
private struct MarkdownNoteItem: View {
    @ObservedObject var model: RepoModel
    let item: NoteItem
    let gutter: CGFloat

    var body: some View {
        switch item {
        case .editor:
            InlineAnnotationEditor(model: model, indent: lineNumberInset)
        case .note(let note):
            AnnotationNoteView(annotation: note, indent: gutter + 4 + MarkdownCell.markerWidth + 8,
                               onEdit: { model.beginEditing(note.anchor) },
                               onDelete: { model.removeAnnotation(note) })
        }
    }
}

/// A block with its line number, as one row or one half of a row. It is marked and annotated
/// like a line of a diff; the note is on the block's source lines.
private struct MarkdownCell: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
    @Environment(\.diffLinePadding) private var linePadding
    @Environment(\.markdownWidth) private var width
    @AppStorage(FontPrefs.markdownFamily) private var family = ""
    @AppStorage(FontPrefs.markdownSize) private var textSize = FontPrefs.defaultMarkdownSize
    @AppStorage(FontPrefs.markdownLineHeight) private var lineHeight = FontPrefs.defaultMarkdownLineHeight
    @AppStorage(FontPrefs.diffFamily) private var codeFamily = ""
    let path: String
    let row: MarkdownRow
    /// The row of the diff area the block is in, and its half there (0: the whole row).
    let rowID: Int
    let column: Int
    /// The line number shown in front of the block.
    let number: Int?
    let gutter: CGFloat
    /// One half of a row: as tall as the row, which the other half may make taller.
    var fillsHeight = false

    /// Width of the +/− column after the line number.
    static let markerWidth: CGFloat = 16
    /// Space left and right of the block's content.
    static let margins: CGFloat = 14 + 16
    /// How far a list level is indented; its bullet or number stands in that space.
    private static let listIndent: CGFloat = 24
    private static let quoteIndent: CGFloat = 16

    /// Space the line height adds to a line of text: between the lines of a block, and half of
    /// it above and below the block (like the diff's line height).
    private var leading: CGFloat { (lineHeight - 1) * textSize }

    var body: some View {
        let numberTint = DiffStyle.gutterText(row.change)
        let block = HStack(alignment: alignment, spacing: 0) {
            LineNumber(number: number, width: gutter, tint: numberTint)
            Text(DiffStyle.marker(row.change))
                .foregroundStyle(numberTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .frame(width: Self.markerWidth)
            content
                .padding(.leading, CGFloat(row.quoteDepth) * Self.quoteIndent)
                .overlay(alignment: .leading) { quoteBars }
                .padding(.leading, 14)
                .padding(.trailing, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .background(GutterBackground(kind: row.change, width: gutter + 4 + Self.markerWidth))
        .overlay(alignment: .leading) {
            RangeMarker(visible: annotatable && model.isInRange(path: path, lines: row.lines, oldSide: row.isOld))
        }
        if let key = row.key {
            block.modifier(AnnotatableLine(
                model: model,
                target: LineTarget(path: path, key: key, rowID: rowID, column: column, endLine: row.endLine),
                text: AttributedString(row.source)))
        } else {
            block
        }
    }

    /// Where Find has the block's text (an unchanged block is the same in both halves).
    private func findSlot(cell: Int = 0) -> FindSlot {
        .side(column, of: rowID, in: path, unchanged: row.change == .context, cell: cell)
    }

    /// The line number stands on the block's first line of text.
    private var alignment: VerticalAlignment {
        switch row.content {
        case .text, .code, .tableRow: .firstTextBaseline
        case .rule: .center
        case .image: .top
        }
    }

    /// A bar down the left edge for each level of quotation.
    @ViewBuilder
    private var quoteBars: some View {
        if row.quoteDepth > 0 {
            HStack(spacing: Self.quoteIndent - 3) {
                ForEach(0..<row.quoteDepth, id: \.self) { _ in
                    Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 3)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        let indent = CGFloat(row.listDepth) * Self.listIndent
        switch row.content {
        case .text(let text, let style):
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if row.listDepth > 0 {
                    marker
                        .frame(minWidth: Self.listIndent - 7, alignment: .trailing)
                        .padding(.trailing, 7)
                        .padding(.leading, indent - Self.listIndent)
                }
                FindableText(find: model.find, text: withCodeFont(text, textSize: size(style)), slot: findSlot())
                    .font(font(style))
                    .lineSpacing(leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: width, alignment: .leading)
            .padding(.top, spaceAbove(style) + leading / 2)
            .padding(.bottom, (row.listDepth > 0 ? 2 : 5) + leading / 2)

        case .code(let text, let edge):
            let ground = UnevenRoundedRectangle(
                topLeadingRadius: edge.first ? 6 : 0, bottomLeadingRadius: edge.last ? 6 : 0,
                bottomTrailingRadius: edge.last ? 6 : 0, topTrailingRadius: edge.first ? 6 : 0)
            FindableText(find: model.find, text: text, slot: findSlot())
                .font(Font(FontPrefs.markdownCodeFont(family: codeFamily, textSize: textSize) as CTFont))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, linePadding)
                .padding(.horizontal, 10)
                .padding(.top, edge.first ? 6 : 0)
                .padding(.bottom, edge.last ? 6 : 0)
                .frame(maxWidth: width, alignment: .leading)
                .background(ground.fill(Color.primary.opacity(0.06)))
                .padding(.top, edge.first ? 5 : 0)
                .padding(.bottom, edge.last ? 5 : 0)
                .padding(.leading, indent)

        case .tableRow(let cells, let header, let table, let edge):
            let headerFont = FontPrefs.markdownFont(family: family, size: textSize, weight: .semibold)
            let quote = CGFloat(row.quoteDepth) * Self.quoteIndent
            let widths = table.widths(font: headerFont, maxWidth: max(width - indent - quote, 120))
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                    FindableText(find: model.find, text: withCodeFont(cell, textSize: textSize),
                                 slot: findSlot(cell: index))
                        .font(header ? Font(headerFont as CTFont) : font(.body))
                        .lineSpacing(leading)
                        .multilineTextAlignment(textAlignment(table, index))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(width: widths[safe: index] ?? 80, alignment: cellAlignment(table, index))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(Color.primary.opacity(header ? 0.06 : 0))
                        .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                }
            }
            .fixedSize(horizontal: false, vertical: true) // every cell as tall as the tallest
            .padding(.top, edge.first ? 5 : 0)
            .padding(.bottom, edge.last ? 5 : 0)
            .padding(.leading, indent)

        case .rule:
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .frame(maxWidth: width)
                .padding(.vertical, 10)
                .padding(.leading, indent)

        case .image(let source, let alt):
            MarkdownImage(root: model.root, path: path, source: source, alt: alt, maxWidth: width)
                .font(font(.body))
                .padding(.vertical, 6)
                .padding(.leading, indent)
        }
    }

    /// The bullet, number or checkbox of a list item; nothing for its further paragraphs.
    @ViewBuilder
    private var marker: some View {
        switch row.marker {
        case .bullet:
            Text("•").font(font(.body))
        case .number(let number):
            Text("\(number).").font(font(.body)).monospacedDigit()
        case .task(let done):
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(.system(size: textSize * 0.95))
                .foregroundStyle(done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .accessibilityLabel(done ? "Done" : "Open")
        case .definition, nil:
            Text(" ").font(font(.body))
        }
    }

    /// Size of a block's text: headings are larger than the text size set in Settings.
    private func size(_ style: MarkdownRow.TextStyle) -> Double {
        switch style {
        case .heading(1): (textSize * 1.6).rounded()
        case .heading(2): (textSize * 1.35).rounded()
        case .heading(3): (textSize * 1.15).rounded()
        case .body, .term, .heading: textSize
        }
    }

    private func font(_ style: MarkdownRow.TextStyle) -> Font {
        let weight: NSFont.Weight = switch style {
        case .body: .regular
        case .heading(1), .heading(2): .bold
        case .heading, .term: .semibold
        }
        return Font(FontPrefs.markdownFont(family: family, size: size(style), weight: weight) as CTFont)
    }

    /// The text with its inline code set in the diff font (which the text's own font, a text
    /// font, would otherwise replace with the system's monospaced one).
    private func withCodeFont(_ text: AttributedString, textSize: Double) -> AttributedString {
        var result = text
        let font = Font(FontPrefs.markdownCodeFont(family: codeFamily, textSize: textSize) as CTFont)
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = font
        }
        return result
    }

    private func spaceAbove(_ style: MarkdownRow.TextStyle) -> CGFloat {
        switch style {
        case .body: row.listDepth > 0 ? 2 : 5
        case .term: row.listDepth > 0 ? 4 : 8
        case .heading(1), .heading(2): 14
        case .heading: 10
        }
    }

    private func cellAlignment(_ table: MarkdownTable, _ column: Int) -> Alignment {
        switch table.alignments[safe: column] {
        case .center: .top
        case .trailing: .topTrailing
        default: .topLeading
        }
    }

    private func textAlignment(_ table: MarkdownTable, _ column: Int) -> TextAlignment {
        switch table.alignments[safe: column] {
        case .center: .center
        case .trailing: .trailing
        default: .leading
        }
    }
}

/// A picture in a Markdown file. Files of the repository are shown; pictures from elsewhere
/// (a URL) aren't fetched: their description and address stand in for them.
private struct MarkdownImage: View {
    let root: URL?
    /// The Markdown file, which relative paths start from.
    let path: String
    let source: String
    let alt: String
    let maxWidth: CGFloat

    /// Tallest a picture is drawn.
    private static let maxHeight: CGFloat = 360

    @StateObject private var image = Box<NSImage?>(nil)

    var body: some View {
        Group {
            if let image = image.value {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, maxWidth),
                           maxHeight: min(image.size.height, Self.maxHeight), alignment: .leading)
                    .accessibilityLabel(alt)
            } else {
                Label(alt.isEmpty ? source : "\(alt) (\(source))", systemImage: "photo")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .task(id: "\(root?.path ?? "")|\(path)|\(source)") {
            let url = Self.file(source, from: path, in: root)
            image.value = await Task.detached { url.flatMap { NSImage(contentsOf: $0) } }.value
        }
    }

    /// The file a picture's path names, when it is one inside the repository.
    static func file(_ source: String, from path: String, in root: URL?) -> URL? {
        guard let root, !source.isEmpty, URL(string: source)?.scheme == nil else { return nil }
        let plain = source.prefix { $0 != "?" && $0 != "#" }
        let relative = plain.removingPercentEncoding ?? String(plain)
        let base = relative.hasPrefix("/") ? root : root.appendingPathComponent(path).deletingLastPathComponent()
        let url = base.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else { return nil }
        return url
    }
}
