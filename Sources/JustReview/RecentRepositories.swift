import AppKit
import SwiftUI

/// The files and folders opened recently (File → Open Recent). The system keeps the list, like any
/// app's recent documents, so they're also in the Dock icon's menu and the number kept follows
/// System Settings.
@MainActor
final class RecentRepositories: ObservableObject {
    static let shared = RecentRepositories()

    /// Newest first; items that are gone are left out.
    @Published private(set) var urls: [URL] = []

    private init() {
        reload()
    }

    /// The system list can change while the app is running, e.g. from the Dock.
    func reload() {
        let current = NSDocumentController.shared.recentDocumentURLs.filter(Self.exists)
        if urls != current { urls = current }
    }

    /// A file or folder was opened in a window: it moves to the top of the list.
    func note(_ root: URL) {
        let root = root.standardizedFileURL
        NSDocumentController.shared.noteNewRecentDocumentURL(root)
        // The system's list is updated a moment later; keep ours in step by hand.
        let limit = max(NSDocumentController.shared.maximumRecentDocumentCount, 1)
        urls = Array(([root] + urls.filter { $0.standardizedFileURL != root }).filter(Self.exists).prefix(limit))
    }

    func clear() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        urls = []
    }

    private static func exists(_ url: URL) -> Bool {
        url.isFileURL && FileManager.default.fileExists(atPath: url.path)
    }
}

/// "Open Recent": the recently opened items, newest first, and Clear Menu.
struct RecentRepositoriesMenu: View {
    @ObservedObject private var recents = RecentRepositories.shared
    /// The window the menu was used in; an empty one takes the item.
    let handle: WindowHandle?

    var body: some View {
        Menu("Open Recent") {
            if recents.urls.isEmpty {
                Text("No Recent Items")
            } else {
                ForEach(recents.urls, id: \.self) { url in
                    Button(title(url)) { WindowRouter.shared.open(url, preferring: handle) }
                }
                Divider()
                Button("Clear Menu") { recents.clear() }
            }
        }
    }

    /// The whole path ("~/Workspace/project"): worktrees and checkouts often share a folder name.
    private func title(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
