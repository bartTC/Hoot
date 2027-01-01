import AppKit
import XCTest
@testable import Hoot

/// Reading commits, their files and the blame of a file.
final class GitHistoryTests: XCTestCase {
    private let directory = GitHistoryTests.scratchDirectory()
    private var repo: TestRepository!
    private var root: URL { repo.root }

    override func setUpWithError() throws {
        repo = try TestRepository(in: directory)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Parsing git's output

    func testNameStatusCarriesOldPathsOfRenamesAndCopies() {
        let changes = Git.parseNameStatus("M\0a.txt\0R100\0old name.txt\0new.txt\0C75\0src.txt\0copy.txt\0A\0b.txt\0")
        XCTAssertEqual(changes.map(\.status), ["M", "R", "C", "A"])
        XCTAssertEqual(changes.map(\.path), ["a.txt", "new.txt", "copy.txt", "b.txt"])
        XCTAssertEqual(changes.map(\.oldPath), [nil, "old name.txt", "src.txt", nil])
        XCTAssertEqual(Git.parseNameStatus("M\0a.txt\0D").map(\.path), ["a.txt"], "a cut-off entry is left out")
        XCTAssertTrue(Git.parseNameStatus("").isEmpty)
    }

    func testSplitPatchCutsAtFileHeadersOnly() {
        let first = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n diff --git is text here\n-old\n+new"
        let second = "diff --git a/b.txt b/b.txt\nnew file mode 100644\n--- /dev/null\n+++ b/b.txt\n@@ -0,0 +1 @@\n+diff --git too"
        XCTAssertEqual(Git.splitPatch(first + "\n" + second), [first, second])
        XCTAssertEqual(Git.splitPatch(first), [first])
        XCTAssertEqual(Git.splitPatch("diff --cc merged.txt\n@@@ -1 -1 +1 @@@").count, 1)
        XCTAssertTrue(Git.splitPatch("").isEmpty)
        XCTAssertTrue(Git.splitPatch("commit message only\n").isEmpty)
    }

    func testBlameParsingReusesACommitsDetailsForItsLaterLines() {
        let first = String(repeating: "a", count: 40), second = String(repeating: "b", count: 40)
        let text = [
            "\(first) 1 1 2", "author Ada", "author-mail <ada@example.com>", "author-time 1700000000",
            "summary First commit", "filename f.txt", "\tone",
            "\(first) 2 2", "\ttwo",
            "\(second) 1 3 1", "author Grace Hopper", "author-time 1800000000",
            "summary Add a third line", "filename f.txt", "\t\tthird, after a tab",
        ].joined(separator: "\n") + "\n"
        let ada = BlameLine(commit: first, author: "Ada", date: Date(timeIntervalSince1970: 1_700_000_000),
                            summary: "First commit")
        let grace = BlameLine(commit: second, author: "Grace Hopper", date: Date(timeIntervalSince1970: 1_800_000_000),
                              summary: "Add a third line")
        XCTAssertEqual(Git.parseBlame(text), [1: ada, 2: ada, 3: grace])
        XCTAssertTrue(Git.parseBlame("").isEmpty)
    }

    // MARK: Reading a repository

    func testCommitDetailsPairEachFileWithItsOwnPatch() throws {
        try repo.write("a.txt", "one\ntwo\n")
        try repo.write("b.md", "# Title\n\nSome text that stays the same.\n")
        let first = try repo.commit("First")
        try repo.write("a.txt", "one\n2\n")
        try repo.git("mv", "b.md", "c.md")
        try repo.write("d.txt", "new\n")
        let second = try repo.commit("Second subject", body: "Body line one.\n\nBody line two.")

        let details = try Git.commitDetails(second, in: root)
        XCTAssertEqual(details.hash, second)
        XCTAssertEqual(details.parents, [first])
        XCTAssertEqual(details.author, "Hoot")
        XCTAssertEqual(details.email, "hoot@example.com")
        XCTAssertEqual(details.subject, "Second subject")
        XCTAssertEqual(details.body, "Body line one.\n\nBody line two.")
        XCTAssertEqual(details.date.timeIntervalSinceNow, 0, accuracy: 120)
        XCTAssertEqual(details.files.map { "\($0.change.status) \($0.change.path)" }, ["M a.txt", "R c.md", "A d.txt"])
        XCTAssertEqual(details.files.map(\.change.oldPath), [nil, "b.md", nil])
        guard details.files.count == 3 else { return }
        for file in details.files {
            XCTAssertTrue(file.patch.hasPrefix("diff --git "), file.change.path)
            XCTAssertTrue(file.patch.contains("b/" + file.change.path), file.change.path)
        }
        XCTAssertTrue(details.files[0].patch.contains("-two\n+2"))
        XCTAssertFalse(details.files[0].patch.contains("d.txt"))
        XCTAssertTrue(details.files[1].patch.contains("rename from b.md"))
        XCTAssertTrue(details.files[2].patch.contains("+new"))

        // The root commit has no parent: every file is added.
        let rootCommit = try Git.commitDetails(first, in: root)
        XCTAssertTrue(rootCommit.parents.isEmpty)
        XCTAssertEqual(rootCommit.body, "")
        XCTAssertEqual(rootCommit.files.map { "\($0.change.status) \($0.change.path)" }, ["A a.txt", "A b.md"])
        XCTAssertTrue(rootCommit.files.first?.patch.contains("+one\n+two") == true)

        XCTAssertThrowsError(try Git.commitDetails(String(repeating: "0", count: 40), in: root))
    }

    func testOneFilesPatchAndContentAtACommit() throws {
        try repo.write("a.txt", (1...9).map { "line \($0)\n" }.joined())
        try repo.write("b.md", "# Title\n\nSome text that stays the same.\n")
        let first = try repo.commit("First")
        try repo.write("a.txt", (1...9).map { $0 == 5 ? "changed\n" : "line \($0)\n" }.joined())
        try repo.git("mv", "b.md", "c.md")
        let second = try repo.commit("Second")
        let files = try Git.commitDetails(second, in: root).files.map(\.change)
        let modified = try XCTUnwrap(files.first { $0.path == "a.txt" })
        let renamed = try XCTUnwrap(files.first { $0.path == "c.md" })

        let narrow = try XCTUnwrap(Git.commitPatch(of: modified, in: second, root: root, context: 0))
        XCTAssertTrue(narrow.contains("-line 5\n+changed"))
        XCTAssertFalse(narrow.contains("\n line 4"), "no unchanged lines around the change")
        let whole = try XCTUnwrap(Git.commitPatch(of: modified, in: second, root: root, context: DiffContext.wholeFile))
        XCTAssertTrue(whole.contains(" line 1\n") && whole.contains(" line 9"))
        let rename = try XCTUnwrap(Git.commitPatch(of: renamed, in: second, root: root, context: 3))
        XCTAssertTrue(rename.contains("rename from b.md") && rename.contains("rename to c.md"), rename)

        XCTAssertEqual(Git.show("b.md", at: first, in: root), "# Title\n\nSome text that stays the same.\n")
        XCTAssertNil(Git.show("b.md", in: root), "renamed away in HEAD")
        XCTAssertEqual(Git.showData("c.md", in: root), Data("# Title\n\nSome text that stays the same.\n".utf8))
    }

    func testMergeCommitShowsWhatItBroughtIntoTheFirstParent() throws {
        try repo.write("base.txt", "base\n")
        try repo.commit("Base")
        try repo.git("checkout", "--quiet", "-b", "side")
        try repo.write("side.txt", "side\n")
        let side = try repo.commit("Side")
        try repo.git("checkout", "--quiet", "main")
        try repo.write("main.txt", "main\n")
        let main = try repo.commit("Main")
        try repo.git("merge", "--quiet", "--no-ff", "-m", "Merge side", "side")

        let merge = try Git.commitDetails(try XCTUnwrap(repo.head), in: root)
        XCTAssertEqual(merge.parents, [main, side])
        XCTAssertEqual(merge.files.map { "\($0.change.status) \($0.change.path)" }, ["A side.txt"])
        XCTAssertTrue(merge.files.first?.patch.contains("+side") == true)
    }

    func testLogListsNewestFirstWithRefsAndBranchNamesADetachedHead() throws {
        XCTAssertTrue(try Git.log(in: root, limit: 10).isEmpty)
        XCTAssertNil(Git.headHash(in: root))
        XCTAssertEqual(Git.branch(in: root), "main")

        try repo.write("a.txt", "1\n")
        let first = try repo.commit("First")
        try repo.git("tag", "v1")
        try repo.write("a.txt", "2\n")
        try repo.commit("Second, with a comma")
        try repo.write("a.txt", "3\n")
        let third = try repo.commit("Third")

        let log = try Git.log(in: root, limit: 10)
        XCTAssertEqual(log.map(\.subject), ["Third", "Second, with a comma", "First"])
        XCTAssertEqual(log.first?.id, third)
        XCTAssertEqual(log.first?.refs, ["HEAD -> main"])
        XCTAssertEqual(log.last?.refs, ["tag: v1"])
        XCTAssertEqual(log.map(\.author), ["Hoot", "Hoot", "Hoot"])
        XCTAssertTrue(log.allSatisfy { $0.id.hasPrefix($0.shortHash) && $0.shortHash.count < 40 })
        XCTAssertEqual(try Git.log(in: root, limit: 2).map(\.subject), ["Third", "Second, with a comma"])
        XCTAssertEqual(Git.headHash(in: root), third)

        try repo.git("checkout", "--quiet", "--detach", first)
        XCTAssertEqual(Git.branch(in: root), "detached at " + (try repo.git("rev-parse", "--short", "HEAD")))
    }

    func testBlameNamesTheCommitOfEachLine() throws {
        try repo.write("f.txt", "one\ntwo\n")
        let first = try repo.commit("First")
        try repo.write("f.txt", "one\ntwo\nthree\n")
        let second = try repo.commit("Second")

        let blame = Git.blame("f.txt", at: second, in: root)
        XCTAssertEqual(blame.keys.sorted(), [1, 2, 3])
        XCTAssertEqual([1, 2, 3].map { blame[$0]?.commit }, [first, first, second])
        XCTAssertEqual([1, 2, 3].map { blame[$0]?.summary }, ["First", "First", "Second"])
        XCTAssertEqual(blame[3]?.author, "Hoot")
        XCTAssertTrue(Git.blame("missing.txt", at: second, in: root).isEmpty)
    }

    // MARK: In a window

    @MainActor
    func testHistoryShowsTheSelectedCommitsFiles() async throws {
        _ = NSApplication.shared
        try repo.write("a.txt", "one\n")
        let first = try repo.commit("First")
        try repo.write("a.txt", "one\ntwo\n")
        try repo.write("b.txt", "bee\n")
        let second = try repo.commit("Second")
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        model.sidebarTab = .history
        await model.open(.repository(root))
        await model.loadHistory() // the History list asks for it when it appears

        try await waitUntil("the newest commit's page") { model.renderedCommit?.hash == second }
        XCTAssertEqual(model.commits.map(\.subject), ["Second", "First"])
        XCTAssertEqual(model.selectedCommit, second)
        let newest = try XCTUnwrap(model.renderedCommit)
        XCTAssertEqual(newest.files.map(\.id), ["a.txt", "b.txt"])
        XCTAssertEqual(newest.files.first?.diff.lineTexts, [LineKey(side: .context, line: 1): "one",
                                                            LineKey(side: .added, line: 2): "two"])
        XCTAssertEqual(newest.files.last?.diff.lineTexts, [LineKey(side: .added, line: 1): "bee"])

        model.selectedCommit = first
        try await waitUntil("the first commit's page") { model.renderedCommit?.hash == first }
        XCTAssertEqual(model.renderedCommit?.files.map(\.id), ["a.txt"])
        XCTAssertEqual(model.renderedCommit?.files.first?.diff.lineTexts, [LineKey(side: .added, line: 1): "one"])
        XCTAssertNil(model.commitError)
    }

    @MainActor
    func testBlameColumnGroupsLinesByCommitAndSkipsAddedLines() async throws {
        _ = NSApplication.shared
        let before = UserDefaults.standard.object(forKey: RepoModel.showBlameKey)
        UserDefaults.standard.set(true, forKey: RepoModel.showBlameKey)
        defer { UserDefaults.standard.set(before, forKey: RepoModel.showBlameKey) }
        try repo.write("f.txt", "one\ntwo\n")
        let first = try repo.commit("First")
        try repo.write("f.txt", "one\ntwo\nthree\n")
        let second = try repo.commit("Second")
        try repo.write("f.txt", "one\ntwo\nthree\nnot committed\n")
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        model.sidebarTab = .changes
        await model.open(.repository(root))

        try await waitUntil("the blame column") { model.blameRows != nil }
        let lines = try XCTUnwrap(model.rendered).unified.filter { $0.key != nil }
        let blame = try XCTUnwrap(model.blameRows)
        XCTAssertEqual(lines.map(\.kind), [.context, .context, .context, .added])
        let cells = lines.map { blame.unified[$0.id] }
        XCTAssertEqual(cells.map { $0?.line.commit }, [first, first, second, nil])
        XCTAssertEqual(cells.map { $0?.startsRun }, [true, false, true, nil])
        XCTAssertEqual(cells.map { $0?.followsRun }, [false, false, true, nil])
        XCTAssertEqual(cells[0]?.run, cells[1]?.run)
        XCTAssertNotEqual(cells[1]?.run, cells[2]?.run)
        XCTAssertEqual(blame.split.count, 3)
    }
}
