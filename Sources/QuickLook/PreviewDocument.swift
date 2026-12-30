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
                return .patch(try patchRows(lines, style: style))
            }
        default: break
        }
        return .source(text, truncated: false)
    }

    /// Keep mail headers, filenames, mode changes and binary markers verbatim. Only pass
    /// individual hunks to the app renderer, which expects a diff of a single file.
    private static func patchRows(_ lines: [String], style: MarkdownRenderer.Style) throws -> [UnifiedRow] {
        var rows: [UnifiedRow] = []
        func metadata(_ line: String) {
            rows.append(UnifiedRow(id: rows.count, header: line, key: nil, kind: .context,
                                   oldNo: nil, newNo: nil, text: AttributedString(line)))
        }

        let header = #/^@@ -([0-9]{1,10})(?:,([0-9]+))? \+([0-9]{1,10})(?:,([0-9]+))? @@/#
        var index = 0
        while index < lines.count {
            try Task.checkCancellation()
            let start = index
            index += 1
            guard let match = lines[start].prefixMatch(of: header),
                  var old = Int(match.2 ?? "1"), var new = Int(match.4 ?? "1") else {
                metadata(lines[start])
                continue
            }
            // The counts distinguish a removed "-- …" line from the next "--- file" header.
            while index < lines.count, old > 0 || new > 0 {
                let first = lines[index].first
                if first == " ", old > 0, new > 0 { old -= 1; new -= 1 }
                else if first == "-", old > 0 { old -= 1 }
                else if first == "+", new > 0 { new -= 1 }
                else if first != "\\" { break }
                index += 1
            }
            metadata(lines[start])
            let raw = lines[start..<index].joined(separator: "\n")
            var rendered = DiffRenderer.render(raw, changeID: "", tabWidth: style.tabWidth,
                                               showHunkHeaders: false, styler: style.styler,
                                               dark: style.dark).unified.makeIterator()
            for line in lines[(start + 1)..<index] {
                if !line.hasPrefix("\\"), let row = rendered.next() {
                    rows.append(row)
                } else {
                    metadata(line)
                }
            }
        }
        return rows
    }
}
