import SwiftUI

struct Preview: View {
    let document: PreviewDocument
    let theme: SyntaxTheme

    @AppStorage("showLineNumbers") private var numbers = true
    @AppStorage(MarkdownRenderer.fullWidthKey) private var fullWidthMarkdown = false
    @AppStorage("wrapLines") private var wrap = true
    @AppStorage(FontPrefs.diffFamily) private var family = ""
    @AppStorage(FontPrefs.diffSize) private var size = FontPrefs.defaultDiffSize
    @AppStorage(FontPrefs.lineHeight) private var height = FontPrefs.defaultLineHeight

    private var font: NSFont { FontPrefs.diffFont(family: family, size: size) }
    private var padding: CGFloat { (height - 1) * size / 2 }

    var body: some View {
        GeometryReader { frame in
            switch document {
            case .markdown(let rows):
                markdown(rows, width: frame.size.width)
            case .patch(let rows):
                patch(rows, width: frame.size.width)
            case .source(let text, let truncated):
                ScrollView {
                    if truncated { Text("Preview truncated").foregroundStyle(.secondary) }
                    Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            }
        }
        .font(Font(font as CTFont))
        .foregroundStyle(Color(nsColor: theme.text ?? .labelColor))
        .background(Color(nsColor: theme.background ?? .textBackgroundColor))
        .textSelection(.enabled)
    }

    private func gutter(_ maxLine: Int) -> CGFloat {
        numbers ? CGFloat(String(maxLine).count) * FontPrefs.digitWidth(font) + 16 : 0
    }

    @ViewBuilder private func number(_ value: Int?, width: CGFloat) -> some View {
        if numbers {
            Text(verbatim: value.map(String.init) ?? "")
                .foregroundStyle(Color(nsColor: theme.lineNumber ?? .secondaryLabelColor))
                .padding(.trailing, 8).frame(width: width, alignment: .trailing)
        }
    }

    private func markdown(_ rows: [MarkdownRow], width: CGFloat) -> some View {
        let column = gutter(rows.last?.lines.upperBound ?? 1)
        let measure = MarkdownRenderer.columnWidth(available: width - column - 48, fullWidth: fullWidthMarkdown)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        number(row.lines.lowerBound, width: column)
                        MarkdownBlock(row: row, width: measure, linePadding: padding) { text, _ in
                            Text(text)
                        } picture: { source, alt in
                            Label(alt.isEmpty ? source : alt, systemImage: "photo").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            // Constrain the text column, then fill the viewport so the scroller stays at its edge.
            .frame(width: measure + column, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private func patch(_ rows: [UnifiedRow], width: CGFloat) -> some View {
        let column = gutter(rows.reduce(1) { max($0, $1.oldNo ?? 0, $1.newNo ?? 0) })
        // LazyVStack measures only visible rows. Reserve the longest line even when it is offscreen.
        let scroller = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let digit = FontPrefs.digitWidth(font)
        let longest = wrap ? 0 : rows.reduce(CGFloat.zero) { maximum, row in
            let margins = row.header == nil ? 2 * column + 36 : 24
            return max(maximum, CGFloat(row.text.characters.count) * digit + margins)
        }
        let sideways = !wrap && longest > width - scroller
        return ScrollView(sideways ? [.vertical, .horizontal] : .vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    if let header = row.header {
                        let file = header.hasPrefix("diff ") || header.hasPrefix("--- ") || header.hasPrefix("+++ ")
                        Text(verbatim: header)
                            .fontWeight(file ? .semibold : .regular)
                            .foregroundStyle(file ? .primary : .secondary)
                            .padding(.horizontal, 12).padding(.vertical, file ? 4 : 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(header.hasPrefix("@@") ? DiffStyle.hunkBG : DiffStyle.fillerBG)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            HStack(spacing: 0) {
                                number(row.oldNo, width: column)
                                number(row.newNo, width: column)
                                Text(DiffStyle.marker(row.kind)).frame(width: 20)
                                    .foregroundStyle(DiffStyle.gutterText(row.kind) ?? .secondary)
                            }.background(DiffStyle.gutterBackground(row.kind))
                            Text(row.text).fixedSize(horizontal: !wrap, vertical: true)
                                .padding(.horizontal, 8).lineSpacing(2 * padding)
                        }
                        .padding(.vertical, padding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DiffStyle.background(row.kind))
                    }
                }
            }
            .frame(width: sideways ? longest : nil, alignment: .leading)
        }
    }
}
