import Foundation

/// A document is keyed by the exact item opened, even when it lives in a repository.
enum OpenTarget: Codable, Hashable {
    case repository(URL)
    case folder(URL)
    case file(URL)

    var url: URL {
        switch self {
        case .repository(let url), .folder(let url), .file(let url): return url
        }
    }

    var isRepository: Bool {
        if case .repository = self { return true }
        return false
    }

    var isFile: Bool {
        if case .file = self { return true }
        return false
    }

    static func resolve(_ input: URL) throws -> OpenTarget {
        guard input.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isReadableKey])
        guard info.isReadable != false else { throw CocoaError(.fileReadNoPermission) }
        if info.isDirectory == true {
            // A linked worktree has a .git file rather than a directory. Only probe Git
            // at a possible root, never turn an explicitly opened subfolder into its parent.
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path),
               let top = try? Git.toplevel(for: url), top.resolvingSymlinksInPath().path == url.path {
                return .repository(top)
            }
            return .folder(url)
        }
        guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        return .file(url)
    }
}

/// One read of a document, shared by the renderer and the syntax highlighter. The
/// all-context hunk gives search and annotations the same line numbers as in Files.
struct FileContents {
    let text: String?
    let modified: Date?

    init(_ url: URL) throws {
        let url = url.resolvingSymlinksInPath()
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
        guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        modified = info.contentModificationDate
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.prefix(8000).contains(0) || data.starts(with: "%PDF-".utf8) {
            text = nil
        } else {
            // Swift treats CRLF as a single Character. Normalize before numbering the lines
            // so the Markdown blocks, the source and annotations use identical offsets.
            let decoded = String(decoding: data, as: UTF8.self)
            text = data.contains(13) ? decoded.replacingOccurrences(of: "\r\n", with: "\n") : decoded
        }
    }

    private var lines: [String]? {
        guard let text else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Keep original lines, including metadata and +/- prefixes, for Copy Lines and notes.
    func renderedPatch(raw: String, change: FileChange, tabWidth: Int, styler: ThemeStyler, dark: Bool) -> RenderedDiff? {
        guard ["diff", "patch"].contains((change.path as NSString).pathExtension.lowercased()),
              let lines, let rows = try? DiffRenderer.patchRows(lines, tabWidth: tabWidth, styler: styler, dark: dark)
        else { return nil }
        let lineTexts = Dictionary(uniqueKeysWithValues: lines.enumerated().map {
            (LineKey(side: .context, line: $0.offset + 1), $0.element)
        })
        return RenderedDiff(changeID: change.id, rawText: raw, unified: rows, split: [],
                            tabWidth: tabWidth, syntaxEnabled: true, themeName: styler.theme.name,
                            maxLineNumber: lines.count, maxColumns: rows.map { $0.text.characters.count }.max() ?? 0,
                            added: 0, removed: 0, isBinary: false, notes: [], lineTexts: lineTexts)
    }

    var raw: String {
        guard let lines else { return "Binary files differ\n" }
        guard !lines.isEmpty else { return "" }
        return "@@ -1,\(lines.count) +1,\(lines.count) @@\n" + lines.map { " " + $0 }.joined(separator: "\n")
    }
}
