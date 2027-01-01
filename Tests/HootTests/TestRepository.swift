import XCTest
@testable import Hoot

/// A scratch Git repository for tests that need real commits and a working tree.
struct TestRepository {
    let root: URL

    init(_ name: String = "repo", in parent: URL) throws {
        root = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "--quiet", "-b", "main")
        // Commits and stashes must not depend on this machine's Git identity or signing setup.
        // Written by hand: every git command a test starts takes about a tenth of a second.
        let config = root.appendingPathComponent(".git/config")
        let settings = "[user]\n\tname = Hoot\n\temail = hoot@example.com\n[commit]\n\tgpgsign = false\n"
        try Data((try String(contentsOf: config, encoding: .utf8) + settings).utf8).write(to: config)
    }

    /// The commit HEAD is at, read from the repository's files (nil before the first commit).
    var head: String? {
        let git = root.appendingPathComponent(".git")
        guard let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard head.hasPrefix("ref: ") else { return head }
        return (try? String(contentsOf: git.appendingPathComponent(String(head.dropFirst(5))), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs git in the repository, fails the test when git does, and returns what it printed.
    @discardableResult
    func git(_ args: String..., file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let result = try Git.run(args, in: root, changing: true)
        XCTAssertEqual(result.status, 0, result.text, file: file, line: line)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func write(_ path: String, _ text: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func read(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    func remove(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }

    /// Commits everything in the working tree and returns the commit's hash.
    @discardableResult
    func commit(_ subject: String, body: String? = nil) throws -> String {
        try git("add", "-A")
        if let body {
            try git("commit", "--quiet", "--allow-empty", "-m", subject, "-m", body)
        } else {
            try git("commit", "--quiet", "--allow-empty", "-m", subject)
        }
        return try XCTUnwrap(head)
    }

    /// The changes Hoot lists, by path.
    func changes() throws -> [String: FileChange] {
        Dictionary(uniqueKeysWithValues: try Git.changes(in: root).map { ($0.path, $0) })
    }
}

struct WaitTimeout: Error {}

extension XCTestCase {
    /// A fresh folder for a test's repositories.
    static func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    }

    /// Waits for something the model loads in the background, and says what never came.
    @MainActor
    func waitUntil(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what)", file: file, line: line)
                throw WaitTimeout()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
