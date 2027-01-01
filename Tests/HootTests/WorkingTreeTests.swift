import AppKit
import XCTest
@testable import Hoot

/// Reverting and stashing are the only places where Hoot changes a repository.
final class WorkingTreeTests: XCTestCase {
    private let directory = WorkingTreeTests.scratchDirectory()
    private var repo: TestRepository!
    private var root: URL { repo.root }

    override func setUpWithError() throws {
        repo = try TestRepository(in: directory)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Stands in for the Trash, so that no test file ends up in the real one.
    private final class Trash {
        var names: [String] = []

        func take(_ url: URL) throws {
            names.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        }
    }

    private func assertGitError(_ expression: @autoclosure () throws -> Void, contains text: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertTrue(error.localizedDescription.contains(text), error.localizedDescription, file: file, line: line)
        }
    }

    // MARK: Revert

    func testRevertRestoresTrackedFilesAndTrashesNewOnes() throws {
        try repo.write("mod.txt", "old\n")
        try repo.write("del.txt", "bye\n")
        try repo.write("staged.txt", "staged old\n")
        try repo.write("ren-old.txt", "rename me\nsecond line\nthird line\n")
        try repo.commit("Initial")

        try repo.write("mod.txt", "new\n")
        try repo.remove("del.txt")
        try repo.write("staged.txt", "staged new\n")
        try repo.git("add", "--", "staged.txt")
        try repo.git("mv", "ren-old.txt", "ren-new.txt")
        try repo.write("new.txt", "untracked\n")
        try repo.write("added.txt", "added\n")
        try repo.git("add", "--", "added.txt")

        let changes = try Git.changes(in: root)
        XCTAssertEqual(changes.map { "\($0.status) \($0.path)" },
                       ["A added.txt", "D del.txt", "M mod.txt", "? new.txt", "R ren-new.txt", "M staged.txt"])
        XCTAssertEqual(changes.first { $0.status == "R" }?.oldPath, "ren-old.txt")

        let trash = Trash()
        try Git.revert(changes, in: root, trash: trash.take)

        XCTAssertEqual(repo.read("mod.txt"), "old\n")
        XCTAssertEqual(repo.read("del.txt"), "bye\n")
        XCTAssertEqual(repo.read("staged.txt"), "staged old\n")
        XCTAssertEqual(repo.read("ren-old.txt"), "rename me\nsecond line\nthird line\n")
        XCTAssertFalse(repo.exists("ren-new.txt"))
        // New files are not deleted by git: they go to the Trash.
        XCTAssertEqual(trash.names.sorted(), ["added.txt", "new.txt", "ren-new.txt"])
        XCTAssertEqual(try repo.git("status", "--porcelain"), "")
        XCTAssertTrue(try Git.changes(in: root).isEmpty)
    }

    func testRevertBeforeTheFirstCommitTrashesEveryFile() throws {
        try repo.write("staged.txt", "staged\n")
        try repo.git("add", "--", "staged.txt")
        try repo.write("loose.txt", "loose\n")
        let changes = try Git.changes(in: root)
        XCTAssertEqual(changes.map { "\($0.status) \($0.path)" }, ["? loose.txt", "A staged.txt"])

        let trash = Trash()
        try Git.revert(changes, in: root, trash: trash.take)

        XCTAssertEqual(trash.names.sorted(), ["loose.txt", "staged.txt"])
        XCTAssertEqual(try repo.git("ls-files"), "")
    }

    func testRevertTakesAStarInAFileNameLiterally() throws {
        try repo.write("a*.txt", "star\n")
        try repo.write("ab.txt", "plain\n")
        try repo.commit("Initial")
        try repo.write("a*.txt", "star changed\n")
        try repo.write("ab.txt", "plain changed\n")

        try Git.revert([FileChange(status: "M", path: "a*.txt", oldPath: nil)], in: root, trash: Trash().take)

        XCTAssertEqual(repo.read("a*.txt"), "star\n")
        XCTAssertEqual(repo.read("ab.txt"), "plain changed\n")
    }

    func testRevertOnlyTouchesTheFilesAskedFor() throws {
        try repo.write("one.txt", "one\n")
        try repo.write("two.txt", "two\n")
        try repo.commit("Initial")
        try repo.write("one.txt", "one changed\n")
        try repo.write("two.txt", "two changed\n")
        try repo.write("three.txt", "three\n")
        let unchanged = FileChange(status: " ", path: "two.txt", oldPath: nil)

        let trash = Trash()
        try Git.revert([try XCTUnwrap(repo.changes()["one.txt"]), unchanged], in: root, trash: trash.take)

        XCTAssertEqual(repo.read("one.txt"), "one\n")
        XCTAssertEqual(repo.read("two.txt"), "two changed\n")
        XCTAssertEqual(repo.read("three.txt"), "three\n")
        XCTAssertTrue(trash.names.isEmpty)
    }

    func testRevertLeavesANestedRepositoryAlone() throws {
        try repo.write("tracked.txt", "tracked\n")
        try repo.commit("Initial")
        let inner = try TestRepository("inner", in: root)
        try inner.write("file.txt", "inner\n")
        try inner.commit("Inner")
        try repo.write("loose.txt", "loose\n")
        let changes = try Git.changes(in: root)
        XCTAssertEqual(changes.map(\.path).sorted(), ["inner/", "loose.txt"])

        let trash = Trash()
        assertGitError(try Git.revert(changes, in: root, trash: trash.take), contains: "repository of its own")

        XCTAssertEqual(inner.read("file.txt"), "inner\n")
        XCTAssertEqual(trash.names, ["loose.txt"])
    }

    func testRevertRefusesToReplaceAFolderOrAFileInTheWay() throws {
        try repo.write("thing", "a file\n")
        try repo.write("dir/file.txt", "in a folder\n")
        try repo.write("other.txt", "other\n")
        try repo.commit("Initial")
        try repo.write("other.txt", "other changed\n")
        let other = FileChange(status: "M", path: "other.txt", oldPath: nil)

        // git would delete a folder that took the file's place, with everything in it.
        try repo.remove("thing")
        try repo.write("thing/precious.txt", "not in git\n")
        let trash = Trash()
        assertGitError(try Git.revert([other, FileChange(status: "D", path: "thing", oldPath: nil)],
                                      in: root, trash: trash.take), contains: "is a folder now")
        XCTAssertEqual(repo.read("thing/precious.txt"), "not in git\n")
        XCTAssertEqual(repo.read("other.txt"), "other changed\n", "nothing is reverted when one file can't be")

        // The same for a file that took the place of the file's folder.
        try repo.remove("dir")
        try repo.write("dir", "mine\n")
        assertGitError(try Git.revert([other, FileChange(status: "D", path: "dir/file.txt", oldPath: nil)],
                                      in: root, trash: trash.take), contains: "is in the place of the folder")
        XCTAssertEqual(repo.read("dir"), "mine\n")
        XCTAssertEqual(repo.read("other.txt"), "other changed\n")
        XCTAssertTrue(trash.names.isEmpty)
    }

    func testRevertReportsAFileTheTrashRefuses() throws {
        try repo.write("tracked.txt", "tracked\n")
        try repo.commit("Initial")
        try repo.write("new.txt", "keep me\n")

        assertGitError(try Git.revert(try Git.changes(in: root), in: root,
                                      trash: { _ in throw CocoaError(.fileWriteNoPermission) }),
                       contains: "“new.txt” couldn’t be moved to the Trash")
        XCTAssertEqual(repo.read("new.txt"), "keep me\n")
    }

    // MARK: Stash

    private func stashes() throws -> [String] {
        try repo.git("stash", "list").split(separator: "\n").map(String.init)
    }

    func testStashTakesOnlyTheNamedFilesAndPopBringsThemBack() throws {
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        try repo.commit("Initial")
        try repo.write("a.txt", "a changed\n")
        try repo.write("b.txt", "b changed\n")
        try repo.write("c.txt", "untracked\n")
        let changes = try repo.changes()

        try Git.stash([try XCTUnwrap(changes["a.txt"]), try XCTUnwrap(changes["c.txt"])], message: "Half done", in: root)

        XCTAssertEqual(repo.read("a.txt"), "a\n")
        XCTAssertFalse(repo.exists("c.txt"))
        XCTAssertEqual(repo.read("b.txt"), "b changed\n")
        let list = try stashes()
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list.first?.hasSuffix("Half done") == true, list.joined())

        try repo.git("stash", "pop", "--quiet")
        XCTAssertEqual(repo.read("a.txt"), "a changed\n")
        XCTAssertEqual(repo.read("c.txt"), "untracked\n")
        XCTAssertEqual(repo.read("b.txt"), "b changed\n")
    }

    func testStashWithoutChangesMakesNoneAndWithoutAMessageUsesGitsOwn() throws {
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        try repo.commit("Initial")
        // Without a file to name, git would stash every change in the repository.
        try repo.write("b.txt", "b changed\n")
        try Git.stash([FileChange(status: " ", path: "a.txt", oldPath: nil)], message: "Nothing", in: root)
        XCTAssertTrue(try stashes().isEmpty)
        XCTAssertEqual(repo.read("b.txt"), "b changed\n")

        try repo.write("a.txt", "a changed\n")
        try Git.stash(try Git.changes(in: root), message: "", in: root)
        let list = try stashes()
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list.first?.contains("WIP on main") == true, list.joined())
        XCTAssertEqual(repo.read("a.txt"), "a\n")
    }

    func testStashTakesStagedDeletionsAndRenames() throws {
        try repo.write("del.txt", "bye\n")
        try repo.write("old.txt", "rename me\nsecond line\nthird line\n")
        try repo.commit("Initial")
        try repo.git("rm", "--quiet", "--", "del.txt")
        try repo.git("mv", "old.txt", "new.txt")
        let changes = try Git.changes(in: root)
        XCTAssertEqual(changes.map { "\($0.status) \($0.path)" }, ["D del.txt", "R new.txt"])

        try Git.stash(changes, message: "", in: root)

        XCTAssertEqual(try stashes().count, 1)
        XCTAssertEqual(try repo.git("status", "--porcelain"), "")
        XCTAssertEqual(repo.read("del.txt"), "bye\n")
        XCTAssertTrue(repo.exists("old.txt"))
        XCTAssertFalse(repo.exists("new.txt"))

        try repo.git("stash", "pop", "--quiet")
        XCTAssertFalse(repo.exists("del.txt"))
        XCTAssertFalse(repo.exists("old.txt"))
        XCTAssertEqual(repo.read("new.txt"), "rename me\nsecond line\nthird line\n")
    }

    func testStashRefusesAFileDeletedForGitButStillOnDisk() throws {
        try repo.write("kept.txt", "still here\n")
        try repo.write("a.txt", "a\n")
        try repo.commit("Initial")
        try repo.git("rm", "--cached", "--quiet", "--", "kept.txt")
        try repo.write("a.txt", "a changed\n")
        let changes = try Git.changes(in: root)
        // Listed once, as the deletion, not also as an untracked file.
        XCTAssertEqual(changes.map { "\($0.status) \($0.path)" }, ["M a.txt", "D kept.txt"])

        assertGitError(try Git.stash(changes, message: "", in: root), contains: "still there on disk")

        XCTAssertTrue(try stashes().isEmpty)
        XCTAssertEqual(repo.read("a.txt"), "a changed\n")
        XCTAssertEqual(repo.read("kept.txt"), "still here\n")
    }

    // MARK: In a window

    @MainActor
    func testFileListFollowsARevertAndAStash() async throws {
        _ = NSApplication.shared
        try repo.write("a.txt", "a\n")
        try repo.commit("Initial")
        try repo.write("a.txt", "a changed\n")
        try repo.write("new.txt", "new\n")
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        model.sidebarTab = .changes
        await model.open(.repository(root))
        try await waitUntil("the changed files") { model.changes.map(\.path) == ["a.txt", "new.txt"] }
        try await waitUntil("the first change's diff") { model.rendered?.changeID == "a.txt" }

        try Git.revert(model.changes.filter { $0.path == "a.txt" }, in: root, trash: Trash().take)
        await model.refresh()
        XCTAssertEqual(model.changes.map(\.path), ["new.txt"])
        XCTAssertEqual(model.selection, "new.txt", "the Changes tab shows a change, not the reverted file")

        try Git.stash(model.changes, message: "", in: root)
        await model.refresh()
        XCTAssertTrue(model.changes.isEmpty)
        XCTAssertNil(model.selection)
        XCTAssertNil(model.error)
    }
}
