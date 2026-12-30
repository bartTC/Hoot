import Foundation

/// Quick Look gets a single file, with no repository or working tree.
enum PreviewDocument {
    case markdown([MarkdownRow])
    case patch([UnifiedRow])
    case source(String, truncated: Bool)

    static func load(_ url: URL, style: MarkdownRenderer.Style) throws -> PreviewDocument {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = MarkdownRenderer.maxBytes
        let data = try file.read(upToCount: limit + 1) ?? Data()
        let text = String(decoding: data.prefix(limit), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
        try Task.checkCancellation()
        guard data.count <= limit else { return .source(text, truncated: true) }
        switch url.pathExtension.lowercased() {
        case "md", "markdown":
            if let rows = MarkdownRenderer.preview(text, style: style), !rows.isEmpty {
                return .markdown(rows)
            }
        case "diff", "patch":
            let lines = text.components(separatedBy: "\n")
            if lines.count <= 12_000 {
                return .patch(try DiffRenderer.patchRows(lines, tabWidth: style.tabWidth,
                                                        styler: style.styler, dark: style.dark))
            }
        default: break
        }
        return .source(text, truncated: false)
    }
}
