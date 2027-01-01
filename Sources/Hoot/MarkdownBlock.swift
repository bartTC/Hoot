import SwiftUI

struct MarkdownFonts: Equatable {
    var family = ""
    var textSize = FontPrefs.defaultMarkdownSize
    var lineHeight = FontPrefs.defaultMarkdownLineHeight
    var codeFamily = ""

    /// Size of a block's text: headings are larger than the text size set in Settings.
    func size(_ style: MarkdownRow.TextStyle) -> Double {
        switch style {
        case .heading(1): (textSize * 1.6).rounded()
        case .heading(2): (textSize * 1.35).rounded()
        case .heading(3): (textSize * 1.15).rounded()
        case .body, .term, .heading: textSize
        }
    }

    func face(_ style: MarkdownRow.TextStyle) -> NSFont {
        let weight: NSFont.Weight = switch style {
        case .body: .regular
        case .heading(1), .heading(2): .bold
        case .heading, .term: .semibold
        }
        return FontPrefs.markdownFont(family: family, size: size(style), weight: weight)
    }

    func spaceAbove(_ style: MarkdownRow.TextStyle, listDepth: Int) -> CGFloat {
        switch style {
        case .body: listDepth > 0 ? 2 : 5
        case .term: listDepth > 0 ? 4 : 8
        case .heading(1): 14
        case .heading(2): (textSize * 2).rounded()
        case .heading: (textSize * 1.45).rounded()
        }
    }
}

extension EnvironmentValues {
    @Entry var markdownFonts = MarkdownFonts()
}

struct MarkdownSettings: ViewModifier {
    @AppStorage(FontPrefs.markdownFamily) private var family = ""
    @AppStorage(FontPrefs.markdownSize) private var textSize = FontPrefs.defaultMarkdownSize
    @AppStorage(FontPrefs.markdownLineHeight) private var lineHeight = FontPrefs.defaultMarkdownLineHeight
    @AppStorage(FontPrefs.diffFamily) private var codeFamily = ""

    func body(content: Content) -> some View {
        content.environment(\.markdownFonts, MarkdownFonts(family: family, textSize: textSize,
                                                            lineHeight: lineHeight, codeFamily: codeFamily))
    }
}

/// The app adds Find matches and local images. Quick Look only receives the document itself.
struct MarkdownBlock<Label: View, Picture: View>: View {
    let row: MarkdownRow
    let width: CGFloat
    let linePadding: CGFloat
    @ViewBuilder let label: (AttributedString, Int) -> Label
    @ViewBuilder let picture: (String, String) -> Picture
    @Environment(\.markdownFonts) private var fonts
    private var family: String { fonts.family }
    private var textSize: Double { fonts.textSize }
    private var lineHeight: Double { fonts.lineHeight }
    private var codeFamily: String { fonts.codeFamily }

    /// How far a list level is indented; its bullet or number stands in that space.
    private static var listIndent: CGFloat { 24 }
    private static var quoteIndent: CGFloat { 16 }

    /// Space the line height adds to a line of text: between the lines of a block, and half of
    /// it above and below the block (like the diff's line height).
    private var leading: CGFloat { (lineHeight - 1) * textSize }

    var body: some View {
        content
            .padding(.leading, CGFloat(row.quoteDepth) * Self.quoteIndent)
            .overlay(alignment: .leading) { quoteBars }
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
                label(withCodeFont(text, textSize: fonts.size(style)), 0)
                    .font(font(style))
                    .lineSpacing(leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: width, alignment: .leading)
            .padding(.top, fonts.spaceAbove(style, listDepth: row.listDepth) + leading / 2)
            .padding(.bottom, (row.listDepth > 0 ? 2 : 5) + leading / 2)

        case .properties(let properties):
            FrontMatterView(properties: properties, width: width, size: textSize) { text, cell in
                label(withCodeFont(text, textSize: textSize), cell)
            }
            .font(font(.body))
            .lineSpacing(leading)

        case .code(let text, let edge):
            let ground = UnevenRoundedRectangle(
                topLeadingRadius: edge.first ? 6 : 0, bottomLeadingRadius: edge.last ? 6 : 0,
                bottomTrailingRadius: edge.last ? 6 : 0, topTrailingRadius: edge.first ? 6 : 0)
            label(text, 0)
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
                    label(withCodeFont(cell, textSize: textSize), index)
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
            picture(source, alt)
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

    private func font(_ style: MarkdownRow.TextStyle) -> Font {
        Font(fonts.face(style) as CTFont)
    }

    /// The text with its inline code set in the diff font (which the text's own font, a text
    /// font, would otherwise replace with the system's monospaced one).
    private func withCodeFont(_ text: AttributedString, textSize: Double) -> AttributedString {
        var result = text
        lazy var font = Font(FontPrefs.markdownCodeFont(family: codeFamily, textSize: textSize) as CTFont)
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = font
        }
        return result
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
