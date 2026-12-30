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
    /// Sets the window’s scene value.
    var adopt: (RepoTab) -> Void = { _ in }
}

/// Routes requests from hoot, Finder, the Dock, ⌘O and drag & drop.
@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    private var handles: [WindowHandle] = []
    /// The most recently active item for the annotation settings.
    private(set) var lastActiveItem: String?

    /// Annotation contexts in the order they were opened.
    var openItems: [String] {
        var seen = Set<String>()
        return handles.compactMap(\.path).filter { seen.insert($0).inserted }
    }

    func windowBecameKey(_ handle: WindowHandle) {
        if let path = handle.path { lastActiveItem = path }
    }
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
            empty.adopt(tab)
            lastActiveItem = target.url.path
            focus(empty)
        } else {
            openWindow?(value: tab)
        }
    }

    /// Shows another worktree of the window's repository in that window (the worktree menu). A
    /// worktree that already has a window gets it brought to the front instead.
    func switchWorktree(to path: String, from handle: WindowHandle) {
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
                lastActiveItem = root
            }
        }
    }

    /// Opens one file's diff in a window of its own (⌥-click, Open in New Window).
    func openFileWindow(in target: OpenTarget, file: String) {
        openWindow?(value: RepoTab.preview(in: target, file: file))
    }

    /// Called once a window shows a repository: the repository's main window gets its last
    /// size and position back (file windows open at the default size).
    func windowOpened(_ window: NSWindow, tab: RepoTab) {
        window.tabbingMode = .disallowed
        if !tab.standalone,
           !handles.contains(where: { $0.path == tab.target.url.path && $0.isMainWindow && $0.window != nil && $0.window !== window }) {
            restoreFrame(window, root: tab.target.url.path)
        }
    }

    // MARK: Window frames (remembered per repository)

    private static func frameKey(_ root: String) -> String { "windowFrame:" + root }

    /// Remembers the window's size and position for its repository. Only full repository
    /// windows count (not diff-only windows), and not in full screen.
    func saveFrame(of handle: WindowHandle) {
        guard let window = handle.window, let path = handle.path, handle.isMainWindow, window.isVisible,
              !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey(path))
    }

    private func restoreFrame(_ window: NSWindow, root: String) {
        guard let string = UserDefaults.standard.string(forKey: Self.frameKey(root)) else { return }
        let saved = NSRectFromString(string)
        guard saved.width >= 400, saved.height >= 300,
              let frame = Self.fitted(saved, to: NSScreen.screens.map(\.visibleFrame)) else { return }
        window.setFrame(frame, display: true)
    }

    /// A remembered frame, moved (and shrunk, if it's too large) to lie wholly on the screen
    /// most of it is on: the displays may have changed since, e.g. a laptop taken off its
    /// external display. nil when it's on no screen at all any more (the window then opens
    /// at the default place).
    static func fitted(_ frame: NSRect, to screens: [NSRect]) -> NSRect? {
        func overlap(_ screen: NSRect) -> CGFloat {
            let shared = screen.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }
        var fitted = frame
        fitted.size.width = min(frame.width, screen.width)
        fitted.size.height = min(frame.height, screen.height)
        fitted.origin.x = min(max(frame.minX, screen.minX), screen.maxX - fitted.width)
        // Keep the title bar where it was if it fits (the y axis points up).
        fitted.origin.y = min(max(frame.maxY - fitted.height, screen.minY), screen.maxY - fitted.height)
        return fitted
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
    private func saveFrame(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === handle.window else { return }
        WindowRouter.shared.saveFrame(of: handle)
    }

    @Binding var tab: RepoTab?
    @StateObject private var model = RepoModel()
    @StateObject private var handle = WindowHandle()
    @StateObject private var tabbedFor = Box<String?>(nil)   // repo the window was set up for
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(model: model, handle: handle)
            .frame(minWidth: tab?.standalone == true ? 420 : 800, minHeight: 500)
            .background(WindowReader { window in
                handle.window = window
                if let window, let tab, tabbedFor.value != tab.target.url.path {
                    tabbedFor.value = tab.target.url.path
                    WindowRouter.shared.windowOpened(window, tab: tab)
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
                    if tab != nil { tabbedFor.value = next.target.url.path }
                    handle.path = next.target.url.path
                    handle.isMainWindow = !next.standalone
                    if handle.window?.isKeyWindow == true { WindowRouter.shared.windowBecameKey(handle) }
                    tab = next
                }
                WindowRouter.shared.register(handle, openWindow: openWindow)
            }
            .onDisappear { WindowRouter.shared.unregister(handle) }
            // Remember the main window's size and position for its repository.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { saveFrame($0) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { saveFrame($0) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { saveFrame($0) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if let window = note.object as? NSWindow, window === handle.window {
                    WindowRouter.shared.windowBecameKey(handle)
                }
            }
            // Items opened from outside (hoot, Finder, Dock) are
            // delivered to an existing window instead of spawning one; SwiftUI only creates a
            // window when none exists. The router then focuses/reuses/opens the right window.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in WindowRouter.shared.open(url, preferring: handle) }
            .task(id: tab) {
                guard let tab else { return }
                RecentRepositories.shared.note(tab.target.url)
                await model.open(tab.target, select: tab.file)
            }
    }
}
