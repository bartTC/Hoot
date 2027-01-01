import AppKit
import SwiftUI

/// A file opened from a sidebar keeps that window's context (diff and annotations).
struct RepoTab: Codable, Hashable {
    let target: OpenTarget
    var file: String?
    var id = UUID()
    var standalone: Bool { file != nil || target.isFile }

    /// Siblings of a directly opened file each have their own notes and recent item.
    static func preview(in target: OpenTarget, file: String) -> RepoTab {
        if target.isFile {
            return RepoTab(target: .file(target.url.deletingLastPathComponent().appendingPathComponent(file)))
        }
        return RepoTab(target: target, file: file)
    }
}

/// One per window: what it shows and how to reach it.
@MainActor
final class WindowHandle: ObservableObject {
    /// Path of the opened item (nil for an empty window).
    var path: String?
    /// A folder or repository window keeps its identity even with the sidebar hidden.
    @Published var isMainWindow = true
    weak var window: NSWindow?
    let rex = RexConnection()
    @Published private(set) var installedRex = Rex.installed()

    func updateRex() {
        let installed = Rex.installed()
        guard installed != installedRex else { return }
        rex.disconnect()
        installedRex = installed
    }

    /// Sets the window’s scene value.
    var adopt: (RepoTab) -> Void = { _ in }
}

/// Routes requests from hoot, Finder, the Dock, ⌘O and drag & drop.
@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    private var handles: [WindowHandle] = []
    private var openWindow: OpenWindowAction?
    private var pending: [(URL, WindowHandle?)] = []

    // MARK: Window registration

    func register(_ handle: WindowHandle, openWindow: OpenWindowAction) {
        if !handles.contains(where: { $0 === handle }) { handles.append(handle) }
        self.openWindow = openWindow
        // Requests that arrived before any window existed (cold launch via `hoot`).
        let queued = pending
        pending = []
        for (url, preferred) in queued { open(url, preferring: preferred ?? handle) }
    }

    func unregister(_ handle: WindowHandle) {
        handle.rex.disconnect()
        handle.adopt = { _ in }
        handles.removeAll { $0 === handle }
    }

    // MARK: Requests

    /// - Parameter preferring: the window the request came from; it is reused if it is empty.
    func open(_ url: URL, preferring: WindowHandle? = nil) {
        guard openWindow != nil else {
            pending.append((url, preferring))
            return
        }
        Task {
            do {
                let target = try await Task.detached { try OpenTarget.resolve(url) }.value
                route(target, preferring: preferring)
            } catch {
                Self.alert("Can’t open “\(url.lastPathComponent)”", error.localizedDescription)
            }
        }
    }

    func chooseItem(preferring: WindowHandle? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            open(url, preferring: preferring)
        }
    }

    private func route(_ target: OpenTarget, preferring: WindowHandle?) {
        // A separate diff window must not intercept a request to open the full repository.
        if let existing = handles.first(where: { $0.path == target.url.path && ($0.isMainWindow || target.isFile) }) {
            focus(existing)
            return
        }
        let tab = RepoTab(target: target)
        if let empty = (preferring?.path == nil ? preferring : nil) ?? handles.first(where: { $0.path == nil }) {
            // A manual open replaces a dashboard that may be waiting for a Git directory.
            empty.rex.disconnect()
            empty.adopt(tab)
            focus(empty)
        } else {
            openWindow?(value: tab)
        }
    }

    /// Shows another worktree of the window's repository in that window (the worktree menu). A
    /// worktree that already has a window gets it brought to the front instead.
    func switchWorktree(to path: String, from handle: WindowHandle) {
        if handle.rex.remember(path) {
            // Keep the linked window in place even if another window shows this checkout.
            if path != handle.path {
                handle.adopt(RepoTab(target: .repository(URL(fileURLWithPath: path))))
            }
            return
        }
        handle.rex.disconnect()
        Task {
            let root: String
            do {
                root = try await Task.detached { try Git.toplevel(for: URL(fileURLWithPath: path)) }.value.path
            } catch {
                Self.alert("Can’t open worktree", error.localizedDescription)
                return
            }
            guard root != handle.path else { return }
            if let existing = handles.first(where: { $0 !== handle && $0.path == root && $0.isMainWindow }) {
                focus(existing)
            } else {
                handle.adopt(RepoTab(target: .repository(URL(fileURLWithPath: root))))
            }
        }
    }

    /// Opens one file's diff in a window of its own (⌥-click, Open in New Window).
    func openFileWindow(in target: OpenTarget, file: String) {
        openWindow?(value: RepoTab.preview(in: target, file: file))
    }

    private func focus(_ handle: WindowHandle) {
        guard let window = handle.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }
}

/// Reports the NSWindow hosting a SwiftUI view.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(view.window) }
    }
}

/// A document window: owns its model and keeps the router informed.
struct RepoWindow: View {
    @Binding var tab: RepoTab?
    @StateObject private var model = RepoModel()
    @StateObject private var handle = WindowHandle()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(model: model, handle: handle)
            // Narrow enough to stand beside an editor in full screen; the toolbar's buttons
            // move into its overflow menu as the window narrows.
            .frame(minWidth: 420, minHeight: 500)
            .background(WindowReader { window in
                handle.window = window
                if let window, tab != nil, window.tabbingMode != .disallowed {
                    window.tabbingMode = .disallowed
                }
            })
            .focusedSceneObject(model)
            .focusedSceneObject(handle)
            .backForwardGestures(model: model, handle: handle)
            .annotationEditorEvents(model: model, handle: handle)
            .onAppear {
                handle.path = tab?.target.url.path
                handle.isMainWindow = !(tab?.standalone ?? false)
                handle.adopt = { next in
                    handle.path = next.target.url.path
                    handle.isMainWindow = !next.standalone
                    tab = next
                }
                WindowRouter.shared.register(handle, openWindow: openWindow)
            }
            .onDisappear { WindowRouter.shared.unregister(handle) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                handle.rex.disconnect()
            }
            // Items opened from outside (hoot, Finder, Dock) are
            // delivered to an existing window instead of spawning one; SwiftUI only creates a
            // window when none exists. The router then focuses/reuses/opens the right window.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in WindowRouter.shared.open(url, preferring: handle) }
            .task(id: tab) {
                guard let tab else { return }
                await model.open(tab.target, select: tab.file)
                guard !Task.isCancelled else { return }
                // Failed switches leave the previous repository on screen.
                handle.path = model.target?.url.path
                if model.target == tab.target { RecentRepositories.shared.note(tab.target.url) }
            }
    }
}
