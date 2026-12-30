import Foundation
import Syntax

/// Renders one file or a page of files with a consistent snapshot of the window's settings.
///
/// Capture preferences on the main actor. Each background job owns its styler and
/// can reuse its scope cache across files without sharing mutable state with other jobs.
struct DiffRendering {
    let context = DiffContext.current
    private let tabWidth: Int
    private let syntaxEnabled: Bool
    private let renderMarkdown: Bool
    private let dark: Bool
    private let styler: ThemeStyler
    private let styledScopes: Set<String>

    @MainActor init() {
        tabWidth = FontPrefs.currentTabWidth
        syntaxEnabled = UserDefaults.standard.object(forKey: "syntaxHighlighting") as? Bool ?? true
        renderMarkdown = MarkdownRenderer.isOn
        dark = ThemePrefs.systemIsDark
        let lightTheme = ThemeStore.shared.theme(named: ThemePrefs.name(dark: false))
        let darkTheme = ThemeStore.shared.theme(named: ThemePrefs.name(dark: true))
        styler = ThemeStyler(theme: dark ? darkTheme : lightTheme)
        // Cached tokens must be usable in either appearance.
        styledScopes = lightTheme.syntaxScopes.union(darkTheme.syntaxScopes)
    }

    private func wantsMarkdown(_ change: FileChange) -> Bool {
        renderMarkdown && MarkdownRenderer.handles(change.path)
    }

    /// Markdown blocks can start outside a hunk, so they need both complete versions.
    func context(for change: FileChange) -> Int {
        wantsMarkdown(change) ? DiffContext.wholeFile : context
    }

    func canReuse(_ diff: RenderedDiff, for change: FileChange, raw: String) -> Bool {
        // A short patch can be identical with three lines of context and with the
        // whole file selected. Only the former needs a hunk header.
        if let first = diff.unified.first, !change.isUnchanged, !wantsMarkdown(change) {
            let hasHeader = first.hunk != nil
            let needsHeader = context != DiffContext.wholeFile
            guard hasHeader == needsHeader else { return false }
        }
        return diff.changeID == change.id && diff.rawText == raw &&
            diff.tabWidth == tabWidth && diff.syntaxEnabled == syntaxEnabled &&
            diff.themeName == styler.theme.name && diff.dark == dark &&
            diff.markdownRequested == wantsMarkdown(change)
    }

    /// Use the same file snapshot for source, highlighting and Markdown in a document window.
    /// The overview can request a smaller patch if a large Markdown file falls back to source.
    func workingTree(_ change: FileChange, raw: String, in root: URL, contents: FileContents? = nil,
                     sourceFallback: (() -> String)? = nil) -> RenderedDiff {
        func old() -> String? {
            guard change.hasBase, !change.isUnchanged else { return nil }
            return Git.show(change.oldPath ?? change.path, in: root)
        }
        func new() -> String? {
            if let contents { return contents.text }
            guard change.status != "D" else { return nil }
            return FileManager.default.contents(atPath: root.appendingPathComponent(change.path).path)
                .map { String(decoding: $0, as: UTF8.self) }
        }

        let requested = wantsMarkdown(change)
        if requested, let diff = markdown(raw, change: change, old: old, new: new) { return diff }
        if syntaxEnabled, let patch = contents?.renderedPatch(raw: raw, change: change, tabWidth: tabWidth,
                                                              styler: styler, dark: dark) {
            return patch
        }
        var patch = raw
        var headers = !change.isUnchanged && context(for: change) != DiffContext.wholeFile
        if requested, context != DiffContext.wholeFile, let sourceFallback {
            patch = sourceFallback()
            headers = true
        }
        var diff = source(patch, change: change, headers: headers, highlight: syntaxEnabled, old: old, new: new)
        diff.markdownRequested = requested
        return diff
    }

    /// Skip per-file Git reads for large commits. The initial patch already contains the source.
    func committed(_ change: FileChange, patch: String, in commit: CommitDetails, root: URL,
                   plain: Bool) -> RenderedDiff {
        func old() -> String? {
            guard change.status != "A", let parent = commit.parents.first else { return nil }
            return Git.show(change.oldPath ?? change.path, at: parent, in: root)
        }
        func new() -> String? {
            change.status == "D" ? nil : Git.show(change.path, at: commit.hash, in: root)
        }
        if !plain, wantsMarkdown(change) {
            let whole = context == DiffContext.wholeFile ? patch :
                Git.commitPatch(of: change, in: commit.hash, root: root, context: DiffContext.wholeFile)
            if let whole, let diff = markdown(whole, change: change, old: old, new: new) { return diff }
        }
        return source(patch, change: change, headers: context != DiffContext.wholeFile,
                      highlight: syntaxEnabled && !plain, old: old, new: new)
    }

    private func source(_ raw: String, change: FileChange, headers: Bool, highlight: Bool,
                        old: () -> String?, new: () -> String?) -> RenderedDiff {
        let tokens = highlight ? syntax(path: change.path, old: old, new: new) : .none
        return DiffRenderer.render(raw, changeID: change.id, tabWidth: tabWidth, showHunkHeaders: headers,
                                   syntax: tokens, syntaxEnabled: highlight, styler: styler, dark: dark)
    }

    private func markdown(_ raw: String, change: FileChange,
                          old: () -> String?, new: () -> String?) -> RenderedDiff? {
        var diff = DiffRenderer.render(raw, changeID: change.id, tabWidth: tabWidth,
                                       showHunkHeaders: false, syntaxEnabled: syntaxEnabled,
                                       styler: styler, dark: dark)
        diff.markdownRequested = true
        if diff.isBinary || diff.unified.isEmpty { return diff }
        let style = MarkdownRenderer.Style(styler: styler, tabWidth: tabWidth, dark: dark,
                                           isStyled: syntaxEnabled ? isStyled : nil)
        diff.markdown = MarkdownRenderer.document(diff: diff, old: old(), new: new(), style: style)
        return diff.markdown == nil ? nil : diff
    }

    /// A parent style such as "keyword" also covers "keyword.control".
    private func isStyled(_ scope: String) -> Bool {
        var key = Substring(scope)
        while true {
            if styledScopes.contains(String(key)) { return true }
            guard let dot = key.lastIndex(of: ".") else { return false }
            key = key[..<dot]
        }
    }

    /// Tokenize whole files so a hunk inside a multiline string or comment inherits its style.
    /// Defer reading either version until a highlighter is available for this language.
    private func syntax(path: String, old: () -> String?, new: () -> String?) -> DiffRenderer.Syntax {
        guard let language = SyntaxLanguage.detect(path: path) else { return .none }
        var result = DiffRenderer.Syntax()
        if let new = new() {
            result.new = syntaxHighlighter.lineTokens(for: new, language: language, isStyled: isStyled)
        }
        if let old = old() {
            result.old = syntaxHighlighter.lineTokens(for: old, language: language, isStyled: isStyled)
        }
        return result
    }
}
