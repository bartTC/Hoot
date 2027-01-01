import Combine
import XCTest
@testable import Hoot

final class RexTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testAvailabilityRequiresBundledExecutable() throws {
        let app = root.appendingPathComponent("Rex.app")
        XCTAssertNil(Rex.bundled(in: app))
        let cli = app.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: cli)
        XCTAssertNil(Rex.bundled(in: app))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        XCTAssertEqual(Rex.bundled(in: app)?.executable, cli)
        try FileManager.default.removeItem(at: app)
        XCTAssertNil(Rex.bundled(in: app))
    }

    private func checkouts() throws -> (URL, URL, URL) {
        let main = root.appendingPathComponent("main")
        let linked = root.appendingPathComponent("linked tree")
        let other = root.appendingPathComponent("other")
        for args in [["init", "main"], ["init", "other"],
                     ["-C", "main", "-c", "user.name=Hoot", "-c", "user.email=hoot@example.com",
                      "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Initial"],
                     ["-C", "main", "worktree", "add", "--detach", linked.path]] {
            let result = try Git.run(args, in: root, changing: true)
            XCTAssertEqual(result.status, 0, result.text)
        }
        return (main, linked, other)
    }

    func testFollowNestedDirectoryLinkedWorktreeAndOtherRepository() throws {
        let (main, linked, other) = try checkouts()
        let nested = linked.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        func tab(_ path: String, _ siblings: [String] = [], label: String? = nil) -> Rex.Tab {
            Rex.Tab(id: "tab", label: label, cwd: path, siblings: siblings)
        }
        XCTAssertEqual(tab(nested.path).destination(from: main.path)?.path, linked.path)
        XCTAssertEqual(tab(other.path).destination(from: linked.path)?.path, other.path)
        XCTAssertNil(tab(nested.path).destination(from: linked.path))
        XCTAssertNil(tab(root.path).destination(from: linked.path))
        XCTAssertNil(tab("relative").destination(from: main.path))

        // Switching focus between a main and a linked pane keeps the linked checkout.
        XCTAssertEqual(tab(main.path, [nested.path]).destination(from: nil)?.path, linked.path)
        XCTAssertEqual(tab(nested.path, [main.path]).destination(from: nil)?.path, linked.path)
        XCTAssertNil(tab(main.path, [nested.path]).destination(from: linked.path))
        XCTAssertEqual(tab(main.path, [other.path]).destination(from: nil)?.path, main.path)
        XCTAssertEqual(tab(other.path, [nested.path]).destination(from: nil)?.path, other.path)
        XCTAssertEqual(tab(main.path, label: "Linked Tree").destination(from: nil)?.path, linked.path)
        XCTAssertEqual(tab(main.path, label: "Linked Tree").destination(from: nil, preferred: main.path)?.path, main.path)
        XCTAssertEqual(tab(other.path).destination(from: nil, preferred: linked.path)?.path, other.path)
    }

    func testTabLabelsIdentifyWorktreesOnlyWhenUnambiguous() {
        let offline = Worktree(path: "/project/.worktrees/offline-tests", branch: "offline-tests")
        let supply = Worktree(path: "/project/.worktrees/supply-download", branch: "supply-download")
        let trees = [offline, supply]
        XCTAssertEqual(Rex.Tab.match("Offline Tests", in: trees), offline)
        XCTAssertEqual(Rex.Tab.match("Supply Panel Restructure", in: trees), supply)
        XCTAssertNil(Rex.Tab.match("Icon Refactor", in: trees))
        XCTAssertNil(Rex.Tab.match(nil, in: trees))
        let more = trees + [Worktree(path: "/other", branch: "supply-cache")]
        XCTAssertNil(Rex.Tab.match("Supply Panel Restructure", in: more))
        XCTAssertEqual(Rex.Tab.match("Supply Download", in: more), supply)
        XCTAssertEqual(Rex.Tab.match("Supply Cache", in: more), more.last)
    }

    private func client(_ commands: String) throws -> Rex {
        let cli = root.appendingPathComponent("rex")
        let script = """
        #!/bin/sh
        shift 3 # --autostart=false --timeout 3s
        \(commands)
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        return Rex(executable: cli)
    }

    @MainActor
    func testMultipleSessionsRequireSelectionAndLostStreamDisconnects() async throws {
        let rex = try client("""
        case "$1" in
          ls) echo '{"sessions":[{"session_id":"one"},{"session_id":"two"}]}' ;;
          session) echo '{"active_window_id":"tab","windows":[{"window_id":"tab","focused_block_id":"pane"}]}' ;;
          do) exit 1 ;;
        esac
        """)
        let handle = WindowHandle()
        let connection = handle.rex
        let choose = expectation(description: "Offers both sessions")
        let subscription = connection.$choices.sink { if $0.count == 2 { choose.fulfill() } }
        defer { subscription.cancel() }
        connection.connect(to: rex, handle: handle)
        await fulfillment(of: [choose], timeout: 3)
        XCTAssertNil(connection.session)
        XCTAssertEqual(connection.choices.map(\.id), ["one", "two"])
        let second = try XCTUnwrap(connection.choices.last)
        let ended = expectation(description: "Connection lost")
        let errors = connection.$error.sink { if $0 != nil { ended.fulfill() } }
        defer { errors.cancel() }
        connection.connect(to: rex, session: second, handle: handle)
        await fulfillment(of: [ended], timeout: 3)
        XCTAssertNil(connection.session)
        XCTAssertFalse(connection.connecting)
        XCTAssertTrue(connection.choices.isEmpty)
    }

    @MainActor
    func testManualSelectionIsScopedToTheRexTab() async throws {
        let (main, linked, _) = try checkouts()
        let rex = try client(#"""
        echo '{"id":"one","cwd":"\#(main.path)"}'
        echo '{"id":"two","cwd":"\#(main.path)"}'
        echo '{"id":"one","cwd":"\#(main.path)"}'
        exec sleep 8
        """#)
        let handle = WindowHandle()
        defer { handle.rex.disconnect() }
        var shown: [String] = []
        let finished = expectation(description: "The first tab keeps its override after a round trip")
        handle.adopt = { [weak handle] tab in
            guard let handle else { return }
            handle.path = tab.target.url.path
            shown.append(tab.target.url.path)
            if shown.count == 1 {
                WindowRouter.shared.switchWorktree(to: linked.path, from: handle)
            } else if shown.count == 4 {
                finished.fulfill()
            }
        }
        let session = Rex.Session(id: "session", label: "Work", block: "pane")
        handle.rex.connect(to: rex, session: session, handle: handle)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(shown, [main.path, linked.path, main.path, linked.path])
        XCTAssertNotNil(handle.rex.session)
    }

    @MainActor
    func testFollowFromDashboardAndDisconnect() async throws {
        let repo = root.appendingPathComponent("New project")
        let result = try Git.run(["init", repo.path], in: root, changing: true)
        XCTAssertEqual(result.status, 0, result.text)
        let other = root.appendingPathComponent("Second project")
        let second = try Git.run(["init", other.path], in: root, changing: true)
        XCTAssertEqual(second.status, 0, second.text)
        let rex = try client(#"""
        case "$1" in
          ls) echo '{"sessions":[{"session_id":"empty"},{"session_id":"project","label":"Work"}]}' ;;
          session)
            if [ "$3" = empty ]; then echo '{}'; exit; fi
            echo '{"active_window_id":"b","windows":[{"window_id":"a","focused_block_id":"wrong"},{"window_id":"b","focused_block_id":"pane"}]}' ;;
          do)
            [ "$2 $3 $4 $5" = "-s project -b pane" ] || exit 1
            echo '{"id":"tab","cwd":"\#(root.path)"}'
            echo '{"id":"tab","cwd":"\#(repo.path)"}'
            echo '{"id":"tab","cwd":"\#(other.path)"}'
            exec sleep 5 ;;
        esac
        """#)
        let handle = WindowHandle()
        XCTAssertNil(handle.path)
        let changed = expectation(description: "Opened the first project and kept following")
        changed.expectedFulfillmentCount = 2
        handle.adopt = { [weak handle] tab in
            XCTAssertEqual(tab.target.url.path, handle?.path == nil ? repo.path : other.path)
            handle?.path = tab.target.url.path
            changed.fulfill()
        }
        handle.rex.connect(to: rex, handle: handle)
        await fulfillment(of: [changed], timeout: 3)
        XCTAssertEqual(handle.rex.session?.label, "Work")
        handle.rex.disconnect()
        XCTAssertNil(handle.rex.session)
        XCTAssertNil(handle.rex.error)
    }
}
