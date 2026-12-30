import SwiftUI
import Syntax

/// Keys and values use the same search slots as Markdown table cells.
struct FrontMatter {
    struct Field {
        let key: Int
        let depth: Int
        let values: Range<Int>
        let kind: Kind
        enum Kind { case text, boolean(Bool), list, group }
    }
    let fields: [Field]
    let cells: [AttributedString]

    init?(_ yaml: String) {
        guard let properties = YAMLProperty.parse(yaml) else { return nil }
        var fields: [Field] = []
        var cells: [AttributedString] = []
        for property in properties {
            let key = cells.count
            cells.append(AttributedString(property.key))
            let kind: Field.Kind
            switch property.value {
            case .text(let value):
                kind = .text
                let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                let text = try? AttributedString(markdown: value, options: options)
                cells.append(text ?? AttributedString(value))
            case .boolean(let flag):
                kind = .boolean(flag)
                cells.append(AttributedString(String(flag)))
            case .list(let items):
                kind = .list
                cells += items.map { AttributedString($0) }
            case .group:
                kind = .group
            }
            fields.append(Field(key: key, depth: property.depth, values: (key + 1)..<cells.count, kind: kind))
        }
        self.fields = fields
        self.cells = cells
    }
}

extension EnvironmentValues {
    @Entry var revealProperty: UUID?
}

struct FrontMatterView<Label: View>: View {
    let properties: FrontMatter
    let width: CGFloat
    let size: CGFloat
    @ViewBuilder let label: (AttributedString, Int) -> Label
    @Environment(\.revealProperty) private var reveal
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: size * 0.9) {
                ForEach(properties.fields, id: \.key) { field in
                    property(field)
                }
            }
            .padding(.top, size)
            .padding(.bottom, 4)
        } label: {
            Text("Properties").fontWeight(.semibold)
        }
        .padding(.vertical, size)
        .frame(maxWidth: width, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        .padding(.bottom, 6)
        .onChange(of: reveal, initial: true) { if reveal != nil { expanded = true } }
    }

    private func property(_ field: FrontMatter.Field) -> some View {
        let compact = width < size * 26
        let indent = min(CGFloat(field.depth) * size * 1.3, width * 0.15)
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: size))
        return layout {
            label(properties.cells[field.key], field.key)
                .opacity(0.82)
                .padding(.leading, indent)
                .frame(width: compact ? nil : min(width * 0.32, size * 11), alignment: .leading)
            value(field)
                .padding(.leading, compact ? indent : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func value(_ field: FrontMatter.Field) -> some View {
        switch field.kind {
        case .list where !field.values.isEmpty:
            PropertyChips {
                ForEach(field.values, id: \.self) { cell in
                    label(properties.cells[cell], cell)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.11), in: Capsule())
                }
            }
        case .group:
            EmptyView()
        default:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if case .boolean(let flag) = field.kind {
                    Image(systemName: flag ? "checkmark.square.fill" : "square")
                        .foregroundStyle(flag ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                }
                if let cell = field.values.first, !properties.cells[cell].characters.isEmpty {
                    label(properties.cells[cell], cell)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Keep each tag together and wrap at the value column's edge.
private struct PropertyChips: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width, subviews, at: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(bounds.width, subviews, at: bounds.origin)
    }

    private func arrange(_ width: CGFloat?, _ subviews: Subviews, at origin: CGPoint?) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if let width, x > 0, x + size.width > width {
                x = 0
                y = bottom + 6
            }
            if let origin {
                view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: ProposedViewSize(size))
            }
            right = max(right, x + size.width)
            bottom = max(bottom, y + size.height)
            x += size.width + 6
        }
        return CGSize(width: width ?? right, height: bottom)
    }
}
