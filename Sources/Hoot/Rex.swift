import SwiftUI

/// Local Rex client. No CLI process runs until the user enables Follow Rex.
struct Rex: Equatable {
    let executable: URL

    // Resolve the app itself, since Rex's server cache can survive uninstalling Rex.
    @MainActor static func installed() -> Rex? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex")
        else { return nil }
        return bundled(in: app)
    }

    static func bundled(in app: URL) -> Rex? {
        let cli = app.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return nil }
        return Rex(executable: cli)
    }

    struct Session: Identifiable {
        let id: String
        let label: String
        let block: String
    }

    private func start(_ arguments: [String]) throws -> (Process, FileHandle) {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--autostart=false", "--timeout", "3s"] + arguments
        // Never inherit a shell's remote server or pane as the target of a window.
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("REX_") }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        return (process, pipe.fileHandleForReading)
    }

    private func query<T: Decodable>(_ arguments: [String]) throws -> T {
        let (process, output) = try start(arguments + ["--json"])
        let data = output.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// A client may be attached to several sessions at once, including empty ones.
    func sessions() throws -> [Session] {
        struct Listing: Decodable {
            struct Entry: Decodable { let session_id: String; let label: String? }
            let sessions: [Entry]?
        }
        struct View: Decodable {
            struct Window: Decodable { let window_id: String; let focused_block_id: String? }
            let active_window_id: String?
            let windows: [Window]?
        }
        let listing: Listing = try query(["ls"])
        return (listing.sessions ?? []).compactMap { entry in
            guard let view: View = try? query(["session", "inspect", entry.session_id]),
                  let block = view.windows?.first(where: { $0.window_id == view.active_window_id })?.focused_block_id
            else { return nil }
            return Session(id: entry.session_id, label: entry.label ?? entry.session_id, block: block)
        }
    }

    func follow(_ session: Session) throws -> (Process, FileHandle) {
        try start(["do", "-s", session.id, "-b", session.block, "--fail-fast", "-e", Self.listener])
    }

    /// Two agents can start in the same checkout and work on separate branches from there.
    struct Tab: Decodable {
        let id: String
        let label: String?
        let cwd: String?
        let siblings: [String]?

        func destination(from current: String?, preferred: String? = nil) -> URL? {
            guard let cwd, let focused = Self.root(cwd) else { return nil }
            // Git can return /private/var where Foundation uses /var for the same checkout.
            let trees = Git.worktrees(in: focused).map {
                Worktree(path: Self.canonical($0.path), branch: $0.branch)
            }
            var selected = focused.path
            if let saved = preferred.map(Self.canonical), trees.contains(where: { $0.path == saved }) {
                selected = saved
            } else if trees.count > 1, trees.first?.path == focused.path {
                // A split in another repository must never redirect this tab. Ask Git for
                // the root so nested worktrees and subdirectories are handled correctly.
                let others = Set((siblings ?? []).filter { $0 != cwd }.compactMap { Self.root($0)?.path })
                let linked = Array(trees.dropFirst())
                let visible = linked.filter { others.contains($0.path) }
                let candidates = visible.isEmpty ? linked : visible
                let match = visible.count == 1 ? visible.first : Self.match(label, in: candidates)
                if let match { selected = match.path }
            }
            return selected == current.map(Self.canonical) ? nil : URL(fileURLWithPath: selected)
        }

        private static func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }

        private static func root(_ path: String) -> URL? {
            guard path.hasPrefix("/") else { return nil }
            return try? Git.toplevel(for: URL(fileURLWithPath: path)).resolvingSymlinksInPath()
        }

        /// A tab label is a hint only. Prefer the whole folder or branch name, and never
        /// break ties by Git's worktree order.
        static func match(_ label: String?, in trees: [Worktree]) -> Worktree? {
            func words(_ name: String) -> [Substring] {
                name.lowercased().split { !$0.isLetter && !$0.isNumber }
            }
            let title = words(label ?? "")
            guard let first = title.first else { return nil }
            let exact = trees.filter { words($0.name) == title || words($0.branch) == title }
            if !exact.isEmpty { return exact.count == 1 ? exact[0] : nil }
            guard title.count > 1, first.count >= 5 else { return nil }
            let matches = trees.filter { words($0.name).first == first || words($0.branch).first == first }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    // Send only the active tab's identity and terminal directories. Comparing the complete
    // snapshot also catches switching between tabs with the same foreground directory.
    private static let listener = """
    local watching, previous = {}
    local function update()
      local view, err = rex.session.view{}
      if not view then error(err) end
      watching = {}
      for _, window in ipairs(view.windows or {}) do
        if window.window_id == view.active_window_id then
          local tab = {id=window.window_id, label=window.label}
          for _, layer in ipairs(window.layers or {}) do
            for _, block in ipairs(layer.blocks or {}) do
              local id = block.block_id
              local focused = id == window.focused_block_id
              if block.creator_name == "com.superlogical.terminal" and (focused or layer.kind == "tiled") then
                watching[id] = true
                local p = rex.block.call("com.superlogical.terminal", "process", {block_id=id})
                local cwd = p and p.foreground and p.foreground.cwd
                if focused then
                  tab.cwd = cwd
                elseif cwd then
                  tab.siblings = tab.siblings or {}
                  table.insert(tab.siblings, cwd)
                end
              end
            end
          end
          local line = rex.json.encode(tab)
          if line ~= previous then print(line); previous = line end
          return
        end
      end
    end
    local function changed(ctx)
      if watching[ctx.block_id] then update() end
    end
    rex.on("session_view_changed", update)
    rex.on("active_window_changed", update)
    rex.on("window_label_changed", update)
    rex.on("terminal.pwd_changed", changed)
    rex.on("terminal.process_changed", changed)
    update()
    """
}

@MainActor
final class RexConnection: ObservableObject {
    @Published private(set) var session: Rex.Session?
    @Published private(set) var connecting = false
    @Published var choices: [Rex.Session] = []
    @Published var error: String?
    private var activeTab: String?
    private var selections: [String: String] = [:]
    private var task: Task<Void, Never>?
    private var listener: Process?

    func disconnect() {
        task?.cancel()
        task = nil
        if let listener, listener.isRunning { listener.terminate() }
        listener = nil
        activeTab = nil
        selections = [:]
        session = nil
        connecting = false
        choices = []
        error = nil
    }

    func connect(to rex: Rex, session selected: Rex.Session? = nil, handle: WindowHandle) {
        disconnect()
        connecting = true
        task = Task { [weak handle] in
            do {
                let sessions: [Rex.Session]
                if let selected { sessions = [selected] }
                else { sessions = try await Task.detached { try rex.sessions() }.value }
                guard !Task.isCancelled else { return }
                connecting = false
                guard let first = sessions.first else {
                    error = "Open a terminal in Rex on this Mac, then try again."
                    return
                }
                guard sessions.count == 1 else { choices = sessions; return }
                let (process, output) = try rex.follow(first)
                listener = process
                session = first
                for try await line in output.bytes.lines {
                    guard !Task.isCancelled, handle != nil else { break }
                    let path = handle?.path // nil while the dashboard waits for its first repository
                    guard let tab = try? JSONDecoder().decode(Rex.Tab.self, from: Data(line.utf8)) else { continue }
                    activeTab = tab.id
                    let preferred = selections[tab.id]
                    let target = await Task.detached { tab.destination(from: path, preferred: preferred) }.value
                    guard !Task.isCancelled, let handle, handle.path == path,
                          selections[tab.id] == preferred, let target else { continue }
                    // Update this window in place. Routing through the menu could activate
                    // a different window and take keyboard focus away from the terminal.
                    handle.adopt(RepoTab(target: .repository(target)))
                }
            } catch {
                guard !Task.isCancelled else { return }
                disconnect()
                self.error = "Couldn’t connect to Rex. Check that Rex is running and try again."
                return
            }
            guard !Task.isCancelled else { return }
            disconnect()
            error = "The Rex session disconnected. Connect again to resume following it."
        }
    }

    /// Manual worktree selections override the tab label until disconnection.
    func remember(_ path: String) -> Bool {
        guard let activeTab else { return false }
        selections[activeTab] = path
        return true
    }
}

struct RexButton: View {
    let rex: Rex
    @ObservedObject var connection: RexConnection
    let handle: WindowHandle
    var dashboard = false

    // AppKit uses the template's natural size in a segmented toolbar control.
    private static let logo: Image = {
        let url = Bundle.main.url(forResource: "Rex", withExtension: "svg")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/Rex.svg")
        guard let image = NSImage(contentsOf: url) else { return Image(systemName: "terminal") }
        image.size = NSSize(width: 17, height: 17)
        image.isTemplate = true
        return Image(nsImage: image)
    }()

    private var active: Bool { connection.session != nil }

    private var dashboardTitle: String {
        if connection.connecting { return "Connecting…" }
        return active ? "Disconnect from Rex" : "Connect to Rex"
    }

    private func toggle() {
        if active { connection.disconnect() }
        else { connection.connect(to: rex, handle: handle) }
    }

    @ViewBuilder private var control: some View {
        if dashboard {
            VStack(spacing: 8) {
                Button(action: toggle) {
                    Label { Text(dashboardTitle) } icon: { Self.logo }
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .controlSize(.regular)
                if active {
                    Text("Switch to a Git repository in Rex to open it here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Toggle(isOn: Binding(get: { active }, set: { if $0 != active { toggle() } })) {
                Label { Text("Follow Rex") } icon: { Self.logo }
            }
            .toggleStyle(.button)
        }
    }

    var body: some View {
        control
            .disabled(connection.connecting)
            .help(connection.session.map { "Disconnect from Rex (\($0.label))" }
                  ?? "Follow the active Rex terminal’s Git repository or worktree")
            .confirmationDialog("Follow a Rex Session", isPresented: Binding(
                get: { !connection.choices.isEmpty }, set: { if !$0 { connection.choices = [] } }
            )) {
                ForEach(connection.choices) { session in
                    Button(session.label) { connection.connect(to: rex, session: session, handle: handle) }
                }
            }
            .alert("Rex", isPresented: Binding(
                get: { connection.error != nil }, set: { if !$0 { connection.error = nil } }
            )) { Button("OK") { connection.error = nil } } message: { Text(connection.error ?? "") }
    }
}
