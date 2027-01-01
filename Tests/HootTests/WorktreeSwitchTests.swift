import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Hoot

final class WorktreeSwitchTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    private var main: URL { root.appendingPathComponent("main") }
    private var linked: URL { root.appendingPathComponent("linked") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for args in [["init", "-b", "main", "main"],
                     ["-C", "main", "-c", "user.name=Hoot", "-c", "user.email=hoot@example.com",
                      "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Initial"],
                     ["-C", "main", "worktree", "add", "-b", "feature", linked.path]] {
            let result = try Git.run(args, in: root, changing: true)
            XCTAssertEqual(result.status, 0, result.text)
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func model(_ tab: SidebarTab = .changes) -> RepoModel {
        _ = NSApplication.shared
        let model = RepoModel(annotationLibrary: AnnotationLibrary())
        model.sidebarTab = tab
        return model
    }

    @MainActor
    func testCleanOverviewNeverPublishesTheLoadingState() async throws {
        let model = model()
        model.setShowsAllChanges(true)
        await model.open(.repository(main))
        for _ in 0..<100 where model.allChanges == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.allChanges?.count, 0)
        model.sidebarVisibility = .detailOnly
        var subscriptions = Set<AnyCancellable>()
        var switching: [Bool] = []
        model.$isSwitchingRepository.sink { switching.append($0) }.store(in: &subscriptions)
        model.$branch.sink { XCTAssertFalse($0.isEmpty) }.store(in: &subscriptions)
        model.$worktrees.sink { XCTAssertEqual($0.count, 2) }.store(in: &subscriptions)
        model.$allChanges.sink { XCTAssertEqual($0?.count, 0) }.store(in: &subscriptions)
        await model.open(.repository(linked))
        XCTAssertEqual(model.branch, "feature")
        XCTAssertEqual(model.sidebarVisibility, .detailOnly)
        await model.open(.repository(main))
        XCTAssertEqual(model.branch, "main")
        XCTAssertEqual(switching, [false, true, false, true, false])
    }

    @MainActor
    func testSwitchInstallsMatchingContentEvenForIdenticalFilenames() async throws {
        let model = model()
        for dir in [main, linked] {
            try Data(dir.lastPathComponent.utf8).write(to: dir.appendingPathComponent("A.txt"))
        }
        await model.open(.repository(main))
        await model.open(.repository(linked))
        let first = LineKey(side: .added, line: 1)
        XCTAssertEqual(model.selection, "A.txt")
        XCTAssertEqual(model.rendered?.lineTexts[first], "linked")
        model.setShowsAllChanges(true)
        await model.open(.repository(main))
        XCTAssertEqual(model.allChanges?.first?.diff.lineTexts[first], "main")
        XCTAssertNil(model.rendered)
        XCTAssertEqual(model.annotationStore?.root.path, main.path)
    }

    @MainActor
    func testHistoryAndFilesAreReadyWhenSwitchCompletes() async throws {
        let history = model(.history)
        await history.open(.repository(main))
        await history.open(.repository(linked))
        XCTAssertTrue(history.historyLoaded)
        XCTAssertNotNil(history.selectedCommit)
        XCTAssertEqual(history.renderedCommit?.hash, history.selectedCommit)

        let files = model(.files)
        try Data().write(to: linked.appendingPathComponent("B.txt"))
        await files.open(.repository(main))
        await files.open(.repository(linked))
        XCTAssertEqual(files.changes.map(\.path), ["B.txt"])
        XCTAssertNil(files.selection)
    }

    @MainActor
    func testLargeOverviewSwitchPreparesTheSingleFileFallback() async throws {
        let model = model()
        model.setShowsAllChanges(true)
        await model.open(.repository(main))
        for index in 0...RepoModel.allChangesFileLimit {
            try Data("new".utf8).write(to: linked.appendingPathComponent("file-\(index).txt"))
        }
        await model.open(.repository(linked))
        XCTAssertTrue(model.tooManyChanges)
        XCTAssertNotNil(model.rendered)
        XCTAssertEqual(model.rendered?.changeID, model.selection)
        await model.open(.repository(main))
        XCTAssertFalse(model.tooManyChanges)
        XCTAssertEqual(model.allChanges?.count, 0)
    }

    @MainActor
    func testCancelledOrFailedSwitchKeepsCurrentCheckout() async throws {
        let model = model()
        await model.open(.repository(main))
        let task = Task { await model.open(.repository(linked)) }
        await Task.yield()
        task.cancel()
        await task.value
        XCTAssertEqual(model.root, main)
        XCTAssertFalse(model.isSwitchingRepository)
        XCTAssertNil(model.error)
        await model.open(.repository(root.appendingPathComponent("missing")))
        XCTAssertEqual(model.root, main)
        XCTAssertEqual(model.branch, "main")
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.isSwitchingRepository)
    }
}
