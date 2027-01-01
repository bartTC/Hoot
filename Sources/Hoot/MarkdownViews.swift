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

extension MarkdownFold {
    /// Each doubling of the hidden source lines adds 60 ms, up to 540 ms.
    var openingDuration: TimeInterval {
        let doublings = log2(Double(max(3, lines.count)) / 3)
        return min(0.54, 0.18 + 0.06 * doublings)
    }

    /// Animate a bounded preview. Spread its blocks evenly over at most ten faces
    /// so a long passage doesn't open as dozens of narrow pleats.
    var paperPanels: [Range<Int>] {
        let preview = rows.prefix(64)
        let count = min(10, preview.count)
        return (0..<count).map { i in
            let start = preview.lowerBound + i * preview.count / count
            let end = preview.lowerBound + (i + 1) * preview.count / count
            return start..<end
        }
    }
}

/// The row that stands for folded-away text (see `MarkdownFold`): how many lines it is, and
/// the heading the text after it stands under. A click unfolds the text, a ⇧-click all folded
/// text of the file.
struct MarkdownFoldView: View {
    @ObservedObject var model: RepoModel
    /// Updated while scrolling without invalidating the fold label.
    private struct Position: Equatable {
        var fraction: CGFloat = 0
        var height: CGFloat = 0
        var viewport: CGSize?
    }
    @StateObject private var place = Unpublished(Position())
    @AppStorage(FontPrefs.markdownFamily) private var family = ""
    @AppStorage(FontPrefs.markdownSize) private var textSize = FontPrefs.defaultMarkdownSize
    let path: String
    /// The commit the file is shown in (History); nil for the working tree's file.
    var commit: String? = nil
    let fold: MarkdownFold
    let gutter: CGFloat
    let document: MarkdownDocument
    let layout: DiffMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var opening = false
    @State private var progress: CGFloat = 0

    private var label: String {
        let lines = "\(fold.lines.count) unchanged lines"
        return fold.heading.map { "\(lines)  ·  \($0)" } ?? lines
    }

    var body: some View {
        if opening {
            PaperFold(progress: progress, panels: fold.paperPanels) { i in
                switch layout {
                case .unified:
                    MarkdownRowView(model: model, path: path, row: document.rows[i], gutter: gutter)
                case .split:
                    MarkdownSplitRowView(model: model, path: path, row: document.split[i], gutter: gutter)
                }
            }
            // Bound the temporary drawing surface even when a block itself is very tall.
            .frame(maxWidth: place.value.viewport?.width, minHeight: place.value.height,
                   maxHeight: place.value.viewport.map { max($0.height, place.value.height) },
                   alignment: .topLeading)
            .clipped()
            .drawingGroup()
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.diffAnnotatable, false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.easeInOut(duration: fold.openingDuration), completionCriteria: .removed) {
                    progress = 1
                } completion: {
                    model.unfold(fold, path: path, commit: commit)
                }
            }
        } else {
            button
        }
    }

    private var button: some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                model.unfoldAll(from: fold, at: place.value.fraction, path: path, commit: commit)
            } else if reduceMotion {
                model.unfold(fold, path: path, commit: commit)
            } else {
                opening = true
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
            .padding(.leading, gutter + MarkdownCell.markerWidth + 14)
            .padding(.trailing, 16)
            // The room above and below is part of what can be clicked.
            .padding(.vertical, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(MarkdownReadingColumn())
        .onHover { hovered = $0 }
        .pointerStyle(.link)
        .onGeometryChange(for: Position.self) { proxy in
            let viewport = proxy.bounds(of: .scrollView)?.size
            return Position(fraction: proxy.frame(in: .scrollView).midY / max(1, viewport?.height ?? 0),
                            height: proxy.size.height, viewport: viewport)
        } action: { place.value = $0 }
        .help("Show the unchanged text (⇧-click: all of the file's)")
        .accessibilityLabel("Show \(fold.lines.count) unchanged lines")
    }
}

/// Drive the layout, tilt and lighting from one timeline. In particular, text must
/// not animate towards its final position separately from the faces it is drawn on.
private struct PaperFold<Row: View>: View, Animatable {
    var progress: CGFloat
    let panels: [Range<Int>]
    @ViewBuilder let row: (Int) -> Row

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        PaperLayout(progress: progress) {
            ForEach(panels.indices, id: \.self) { i in
                let rising = i.isMultiple(of: 2)
                VStack(spacing: 0) {
                    ForEach(panels[i], id: \.self, content: row)
                }
                .overlay {
                    LinearGradient(colors: rising ? [.black.opacity(0.20), .white.opacity(0.08)]
                                                  : [.black.opacity(0.04), .black.opacity(0.26)],
                                   startPoint: .top, endPoint: .bottom)
                        .opacity(1 - progress)
                }
                .modifier(PaperFace(progress: progress, rising: rising))
            }
        }
        .transaction { $0.animation = nil }
    }
}

/// Keep each block at its final wrapping width and height. Only the space between
/// successive creases changes as the paper opens.
private struct PaperLayout: Layout {
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.reduce(0) { $0 + $1.height } * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let full = ProposedViewSize(width: bounds.width, height: nil)
        var y = bounds.minY
        for view in subviews {
            view.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: full)
            y += view.sizeThatFits(full).height * progress
        }
    }
}

/// Alternating trapezoids share their near and far edges. The shadow fades as
/// the folds flatten, leaving the original text at its natural size.
struct PaperFace: GeometryEffect {
    var progress: CGFloat
    let rising: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let depth = (1 - progress) * 0.035
        let top = rising ? depth : 0
        let bottom = rising ? 0 : depth
        let slope = (bottom - top) / max(size.height, 1)
        var transform = CATransform3DIdentity
        transform.m21 = size.width / 2 * slope
        transform.m22 = max(0.001, progress) * (1 + bottom)
        transform.m24 = slope
        transform.m41 = size.width / 2 * top
        transform.m44 = 1 + top
        return ProjectionTransform(transform)
    }
}

/// A value a view keeps without being drawn again when it changes.
private final class Unpublished<T>: ObservableObject {
    var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Rows

extension EnvironmentValues {
    @Entry var markdownWidth: CGFloat = FontPrefs.defaultMarkdownSize * FontPrefs.defaultMarkdownWidthFactor
    @Entry var markdownRowWidth: CGFloat = .infinity
}

extension View {
    /// Center the whole row, including its line numbers and both sides of a split diff.
    func markdownLayout(in width: CGFloat, gutter: CGFloat, layout: DiffMode, blame: CGFloat?,
                        limit: CGFloat) -> some View {
        let measure = MarkdownRenderer.contentWidth(in: width, gutter: gutter, layout: layout,
                                                    blame: blame, limit: limit)
        let side = measure + gutter + MarkdownCell.markerWidth + MarkdownCell.margins
        let row = layout == .split ? 2 * side + 1 : side
        return modifier(MarkdownSettings()).environment(\.markdownWidth, measure)
            .environment(\.markdownRowWidth, limit.isFinite ? row : .infinity)
    }
}

private struct MarkdownReadingColumn: ViewModifier {
    @Environment(\.markdownRowWidth) private var rowWidth
    @Environment(\.diffBlameWidth) private var blameWidth
    @Environment(\.diffViewportWidth) private var viewportWidth

    func body(content: Content) -> some View {
        // A long, unwrapped code line in another file can make the page wider than the viewport.
        let available = rowWidth.isFinite ? viewportWidth.map { max(0, $0 - (blameWidth ?? 0)) } : nil
        content
            .frame(maxWidth: rowWidth, alignment: .leading)
            .frame(maxWidth: available ?? .infinity)
            .frame(maxWidth: .infinity, alignment: .leading)
            .besideBlameColumn(blameWidth)
    }
}

extension MarkdownRenderer {
    /// Fit the column to one side of the diff, excluding its gutter, marker and margins.
    static func contentWidth(in width: CGFloat, gutter: CGFloat, layout: DiffMode, blame: CGFloat?,
                             limit: CGFloat) -> CGFloat {
        let area = width - (blame ?? 0)
        let side = layout == .split ? (area - 1) / 2 : area
        let available = side - gutter - MarkdownCell.markerWidth - MarkdownCell.margins
        return columnWidth(available: available, limit: limit)
    }
}

/// One block of a rendered Markdown file (see `MarkdownDocument`), stacked: the number of its
/// first source line, then the block, then the notes on it.
struct MarkdownRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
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
        .modifier(MarkdownReadingColumn())
    }
}

/// A row of a rendered Markdown file side by side: the old version's block on the left, the
/// new one's on the right, like the two halves of a line of a diff.
struct MarkdownSplitRowView: View {
    @ObservedObject var model: RepoModel
    @Environment(\.diffAnnotatable) private var annotatable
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
        .modifier(MarkdownReadingColumn())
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
            AnnotationNoteView(annotation: note, indent: gutter + MarkdownCell.markerWidth + 8,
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
    var body: some View {
        let numberTint = DiffStyle.gutterText(row.change)
        let block = HStack(alignment: row.gutterAlignment, spacing: 0) {
            LineNumber(number: number, width: gutter, tint: numberTint)
            Text(DiffStyle.marker(row.change))
                .foregroundStyle(numberTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .frame(width: Self.markerWidth)
            MarkdownBlock(row: row, width: width, linePadding: linePadding) { text, cell in
                FindableText(find: model.find, text: text, slot: findSlot(cell: cell))
            } picture: { source, alt in
                MarkdownImage(root: model.root, path: path, source: source, alt: alt, maxWidth: width)
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .background(GutterBackground(kind: row.change, width: gutter + Self.markerWidth))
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
}

private extension MarkdownRow {
    /// The line number stands on the block's first line of text.
    var gutterAlignment: VerticalAlignment {
        switch content {
        case .text, .code, .tableRow, .properties: .firstTextBaseline
        case .rule: .center
        case .image: .top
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

/// The same block and baseline as MarkdownCell, without Find, gestures or notes.
struct MarkdownMeasure: View {
    @Environment(\.markdownWidth) private var width
    @Environment(\.diffLinePadding) private var linePadding
    let row: MarkdownRow
    let gutter: CGFloat
    var body: some View {
        HStack(alignment: row.gutterAlignment, spacing: 0) {
            Text(DiffStyle.marker(row.change)).frame(width: gutter + MarkdownCell.markerWidth)
            MarkdownBlock(row: row, width: width, linePadding: linePadding) { text, cell in
                Text(text)
            } picture: { _, _ in EmptyView() }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(MarkdownReadingColumn())
    }
}
