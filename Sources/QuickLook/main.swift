import QuickLookUI
import SwiftUI

// The linker sets the extension's entry point to NSExtensionMain.
@objc(JustReviewPreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var loading: Task<PreviewDocument, Error>?

    override func loadView() {
        host.sizingOptions = []
        preferredContentSize = NSSize(width: 860, height: 680)
        host.setFrameSize(preferredContentSize)
        view = host
    }

    func preparePreviewOfFile(at url: URL) async throws {
        loading?.cancel()
        host.rootView = AnyView(EmptyView())
        let preferences = UserDefaults(suiteName: "house.elephant.justreview") ?? .standard
        let appearance = preferences.string(forKey: AppAppearance.key).flatMap(AppAppearance.init) ?? .system
        view.appearance = switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let name = ThemePrefs.name(dark: dark, preferences: preferences)
        let theme = ThemeStore.shared.theme(named: name)
        let tabWidth = preferences.integer(forKey: FontPrefs.tabWidth)
        let highlight = preferences.object(forKey: "syntaxHighlighting") as? Bool ?? true
        let style = MarkdownRenderer.Style(styler: ThemeStyler(theme: theme),
                                           tabWidth: tabWidth > 0 ? tabWidth : FontPrefs.defaultTabWidth,
                                           dark: dark, isStyled: highlight ? { theme.style(for: $0) != nil } : nil)
        let task = Task.detached(priority: .userInitiated) { try PreviewDocument.load(url, style: style) }
        loading = task
        let document = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard !task.isCancelled else { throw CancellationError() }
        loading = nil
        host.rootView = AnyView(Preview(document: document, theme: theme)
            .defaultAppStorage(preferences)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.openURL, OpenURLAction { _ in .discarded }))
    }
}
