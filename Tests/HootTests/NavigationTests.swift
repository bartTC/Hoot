import AppKit
import XCTest
@testable import Hoot

/// Moving between files and matches: back and forward, next and previous file, Find.
final class NavigationTests: XCTestCase {
    private let directory = NavigationTests.scratchDirectory()
    private var repo: TestRepository!
    private var root: URL { repo.root }

    override func setUpWithError() throws {
        repo = try TestRepository(in: directory)
        try repo.write("m.txt", "committed\n")
        try repo.commit("Initial")
        for name in ["a.txt", "b.txt", "z.txt"] { try repo.write(name, name + "\n") }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func openModel() async throws -> RepoModel {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        model.sidebarTab = .changes
        await model.open(.repository(root))
        try await waitUntil("the first change") { model.selection == "a.txt" }
        return model
    }

    private func file(_ path: String, on tab: SidebarTab = .changes) -> NavLocation {
        NavLocation(tab: tab, target: .file(path))
    }

    @MainActor
    func testBackAndForwardFollowTheShownFilesAndSkipMissingOnes() async throws {
        let model = try await openModel()
        try await waitUntil("the first place") { model.backForward == [file("a.txt")] }
        XCTAssertFalse(model.canGoBack || model.canGoForward)
        model.selection = "b.txt"
        try await waitUntil("the second place") { model.backForward.count == 2 }
        model.selection = "z.txt"
        try await waitUntil("the third place") { model.backForward.count == 3 }
        XCTAssertEqual(model.backForward, [file("a.txt"), file("b.txt"), file("z.txt")])
        XCTAssertTrue(model.canGoBack)
        XCTAssertFalse(model.canGoForward)

        model.goBack()
        XCTAssertEqual(model.selection, "b.txt")
        XCTAssertTrue(model.canGoForward)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.backForward.count, 3, "going back is not a new place")
        model.goForward()
        XCTAssertEqual(model.selection, "z.txt")
        XCTAssertFalse(model.canGoForward)

        // A file that is gone is stepped over.
        try repo.remove("b.txt")
        await model.refresh()
        XCTAssertEqual(model.selection, "z.txt")
        model.goBack()
        XCTAssertEqual(model.selection, "a.txt")
        XCTAssertFalse(model.canGoBack)

        // Showing something else from here drops the places ahead.
        model.showCommit(try XCTUnwrap(Git.headHash(in: root)))
        try await waitUntil("the commit's place") { model.backForward.count == 2 }
        XCTAssertEqual(model.backForward.last?.tab, .history, "tab and commit are one step")
        XCTAssertFalse(model.canGoForward)
        model.goBack()
        XCTAssertEqual(model.sidebarTab, .changes)
        XCTAssertEqual(model.selection, "a.txt")
    }

    @MainActor
    func testNextAndPreviousFileStepThroughTheChanges() async throws {
        let model = try await openModel()
        model.selectAdjacentFile(forward: true)
        XCTAssertEqual(model.selection, "b.txt")
        XCTAssertEqual(model.pendingChangeAnchor, .first)
        model.selectAdjacentFile(forward: true)
        XCTAssertEqual(model.selection, "z.txt")
        model.selectAdjacentFile(forward: false, landOn: .last)
        XCTAssertEqual(model.selection, "b.txt")
        XCTAssertEqual(model.pendingChangeAnchor, .last)

        model.selection = nil
        model.selectAdjacentFile(forward: true)
        XCTAssertEqual(model.selection, "a.txt")
        model.selection = nil
        model.selectAdjacentFile(forward: false)
        XCTAssertEqual(model.selection, "z.txt")

        // From an unchanged file on the Files tab: the nearest change in the order of the list.
        model.sidebarTab = .files
        try await waitUntil("the unchanged files") { model.unchanged.map(\.path) == ["m.txt"] }
        model.selection = "m.txt"
        model.selectAdjacentFile(forward: true)
        XCTAssertEqual(model.selection, "z.txt")
        model.selection = "m.txt"
        model.selectAdjacentFile(forward: false)
        XCTAssertEqual(model.selection, "b.txt")
    }

    // MARK: Find

    private let owls = DiffRenderer.render("@@ -1,3 +1,4 @@\n An owl\n-A red owl\n+A green OWL\n+No bird\n last owl\n",
                                           changeID: "f.txt", tabWidth: 4, showHunkHeaders: false)

    @MainActor
    private func find(_ query: String, layout: DiffMode = .unified) -> FindState {
        let find = FindState()
        find.setContent([FindFile(id: "f.txt", diff: owls, layout: layout)])
        find.query = query
        XCTAssertTrue(find.matches.isEmpty, "nothing is looked for while the bar is closed")
        find.show()
        return find
    }

    @MainActor
    func testFindStepsThroughMatchesAndWrapsAround() {
        let find = find("owl")
        XCTAssertEqual(find.matches.map(\.slot.row), [0, 1, 2, 4])
        XCTAssertEqual(find.matches.map(\.range), [3..<6, 6..<9, 8..<11, 5..<8])
        XCTAssertNil(find.current)
        XCTAssertEqual(find.status, "4 matches")

        find.step(forward: true)
        XCTAssertEqual(find.current, 0)
        XCTAssertEqual(find.status, "1 of 4")
        XCTAssertEqual(find.reveal?.match, find.matches[0])
        for _ in 0..<3 { find.step(forward: true) }
        XCTAssertEqual(find.current, 3)
        find.step(forward: true)
        XCTAssertEqual(find.current, 0, "after the last match comes the first")
        find.step(forward: false)
        XCTAssertEqual(find.current, 3, "and before the first the last")
        XCTAssertEqual(find.reveal?.match, find.matches[3])

        // The same content rendered again: the match jumped to stays the current one.
        find.setContent([FindFile(id: "f.txt", diff: owls, layout: .unified)])
        XCTAssertEqual(find.current, 3)

        let backwards = self.find("owl")
        backwards.step(forward: false)
        XCTAssertEqual(backwards.current, 3, "the first step backwards goes to the last match")
    }

    @MainActor
    func testFindStatusTypingAndClosing() {
        let find = find("green")
        XCTAssertEqual(find.status, "1 match")

        // Typing goes to the first match at once.
        find.query = "owl"
        XCTAssertEqual(find.current, 0)
        XCTAssertEqual(find.status, "1 of 4")
        find.query = "zebra"
        XCTAssertTrue(find.matches.isEmpty)
        XCTAssertNil(find.current)
        XCTAssertEqual(find.status, "Not found")
        find.query = ""
        XCTAssertEqual(find.status, "")

        find.query = "bird"
        find.close()
        XCTAssertFalse(find.isShown)
        XCTAssertTrue(find.matches.isEmpty, "matches are only highlighted while the bar is open")
        XCTAssertEqual(find.query, "bird")
        find.step(forward: true)
        XCTAssertTrue(find.isShown, "Find Next opens the bar with what was looked for last")
        XCTAssertEqual(find.currentMatch?.slot.row, 3)
    }

    @MainActor
    func testFindInSideBySideLooksThroughEachHalfAndUnchangedLinesOnce() {
        let find = find("owl", layout: .split)
        XCTAssertEqual(find.matches.map(\.slot.column), [0, 1, 2, 0])
        XCTAssertEqual(find.matches.map(\.slot.row), [0, 1, 1, 3])
        XCTAssertEqual(self.find("bird", layout: .split).matches.map(\.slot.column), [2])
    }

    @MainActor
    func testFindStopsCollectingAtTheLimit() {
        let raw = "@@ -0,0 +1,5001 @@\n" + String(repeating: "+aa\n", count: 5001)
        let diff = DiffRenderer.render(raw, changeID: "big.txt", tabWidth: 4, showHunkHeaders: false)
        let find = FindState()
        find.setContent([FindFile(id: "big.txt", diff: diff, layout: .unified)])
        find.query = "a"
        find.show()
        XCTAssertEqual(find.matches.count, FindState.matchLimit)
        XCTAssertTrue(find.hitLimit)
        XCTAssertTrue(find.status.hasSuffix("+ matches"), find.status)
    }
}
