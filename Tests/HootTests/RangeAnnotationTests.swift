import AppKit
import XCTest
@testable import Hoot

/// Notes on several lines: marking the lines, tying the note to them, and following them
/// when the file changes.
final class RangeAnnotationTests: XCTestCase {
    private let directory = RangeAnnotationTests.scratchDirectory()
    private var repo: TestRepository!
    private var root: URL { repo.root }
    private let path = "f.txt"

    override func setUpWithError() throws {
        repo = try TestRepository(in: directory)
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
        try await waitUntil("the file's diff") { model.rendered?.changeID == path }
        return model
    }

    private func added(_ line: Int) -> LineKey { LineKey(side: .added, line: line) }
    private func removed(_ line: Int) -> LineKey { LineKey(side: .removed, line: line) }
    private func context(_ line: Int) -> LineKey { LineKey(side: .context, line: line) }

    // MARK: The note

    func testNewRangeNoteIsTiedToEveryLineAndKnowsItsSide() throws {
        let raw = "@@ -1,4 +1,4 @@\n one\n-two\n-three\n+TWO\n+extra\n four\n"
        let texts = DiffParser.lineTexts(DiffParser.parse(raw))
        func note(_ key: LineKey?, to endLine: Int? = nil) -> Annotation? {
            Annotation.new(at: NoteAnchor(path: path, key: key, endLine: endLine), in: texts)
        }

        let addedLines = try XCTUnwrap(note(added(2), to: 3))
        XCTAssertEqual(addedLines.lineText, "TWO")
        XCTAssertEqual(addedLines.lineTexts, ["TWO", "extra"])
        XCTAssertEqual(addedLines.rangeSide, .added)
        XCTAssertEqual(addedLines.location, "f.txt:2-3 (+)")

        let mixed = try XCTUnwrap(note(added(2), to: 4))
        XCTAssertEqual(mixed.lineTexts, ["TWO", "extra", "four"])
        XCTAssertEqual(mixed.rangeSide, .context)
        XCTAssertEqual(mixed.location, "f.txt:2-4")

        let removedLines = try XCTUnwrap(note(removed(2), to: 3))
        XCTAssertEqual(removedLines.lineTexts, ["two", "three"])
        XCTAssertEqual(removedLines.location, "f.txt:2-3 (-)")

        let single = try XCTUnwrap(note(context(1)))
        XCTAssertEqual(single.lineText, "one")
        XCTAssertNil(single.lineTexts)
        XCTAssertEqual(single.location, "f.txt:1")

        XCTAssertNil(note(added(2), to: 5), "line 5 isn't in the diff")
        XCTAssertNil(note(added(3), to: 2), "a range doesn't end before it starts")
        XCTAssertNil(note(added(9)))
        XCTAssertNil(Annotation.new(at: NoteAnchor(path: path, key: added(2), endLine: 3), in: nil))
        XCTAssertEqual(Annotation.new(at: NoteAnchor(path: path), in: nil)?.location, "f.txt")
    }

    func testRangeAnchorCoversItsLinesOnItsSideAndEndsAtTheLast() {
        let range = NoteAnchor(path: path, key: added(2), endLine: 4)
        XCTAssertEqual([1, 2, 3, 4, 5].map { range.covers(added($0)) }, [false, true, true, true, false])
        XCTAssertTrue(range.covers(context(3)), "unchanged lines are numbered like added ones")
        XCTAssertFalse(range.covers(removed(3)))
        XCTAssertEqual([2, 3, 4].map { range.ends(at: added($0)) }, [false, false, true])
        XCTAssertFalse(range.ends(at: removed(4)))

        let line = NoteAnchor(path: path, key: removed(2))
        XCTAssertTrue(line.covers(removed(2)) && line.ends(at: removed(2)))
        XCTAssertFalse(line.covers(added(2)) || line.covers(removed(3)))
        XCTAssertFalse(NoteAnchor(path: path).covers(added(1)))
    }

    // MARK: Following the code

    /// A saved note on the two added lines "alpha" and "beta" (lines 3 and 4).
    @MainActor
    private func modelWithRangeNote() async throws -> (RepoModel, Annotation) {
        try repo.write(path, "one\ntwo\nthree\n")
        try repo.commit("Initial")
        try repo.write(path, "one\ntwo\nalpha\nbeta\nthree\n")
        let model = try await openModel()
        var note = try XCTUnwrap(Annotation.new(at: NoteAnchor(path: path, key: added(3), endLine: 4),
                                                in: model.shownLineTexts(of: path)))
        note.text = "Check both"
        model.annotations = [note]
        return (model, note)
    }

    @MainActor
    private func validate(_ model: RepoModel) async throws {
        await model.validateAnnotations(changes: try Git.changes(in: root), root: root)
    }

    @MainActor
    func testRangeNoteStaysWhileItsLinesDoAndMovesWithThem() async throws {
        let (model, note) = try await modelWithRangeNote()
        try await validate(model)
        XCTAssertEqual(model.annotations, [note])

        try repo.write(path, "zero\nnew first\none\ntwo\nalpha\nbeta\nthree\n")
        try await validate(model)
        XCTAssertEqual(model.annotations.map(\.id), [note.id])
        XCTAssertEqual(model.annotations.first?.anchor, NoteAnchor(path: path, key: added(5), endLine: 6))
        XCTAssertEqual(model.annotations.first?.text, "Check both")
        XCTAssertEqual(model.annotations.first?.location, "f.txt:5-6 (+)")
    }

    @MainActor
    func testRangeNoteIsDroppedWhenOneOfItsLinesChanges() async throws {
        let (model, _) = try await modelWithRangeNote()
        try repo.write(path, "one\ntwo\nalpha\nBETA\nthree\n")
        try await validate(model)
        XCTAssertTrue(model.annotations.isEmpty)
    }

    @MainActor
    func testRangeNoteIsDroppedWhenItsLinesCouldBeInTwoPlaces() async throws {
        let (model, _) = try await modelWithRangeNote()
        try repo.write(path, "alpha\nbeta\none\ntwo\nmiddle\nalpha\nbeta\nthree\n")
        try await validate(model)
        XCTAssertTrue(model.annotations.isEmpty)
    }

    @MainActor
    func testRangeNoteOnUnchangedLinesOutlivesTheFilesChanges() async throws {
        try repo.write(path, "one\ntwo\nthree\n")
        try repo.commit("Initial")
        try repo.write(path, "one\ntwo\nthree\nfour\n")
        let model = try await openModel()
        let note = try XCTUnwrap(Annotation.new(at: NoteAnchor(path: path, key: context(1), endLine: 2),
                                                in: model.shownLineTexts(of: path)))
        model.annotations = [note]

        // Reverted: the file is no longer a change, its lines are read from disk.
        try repo.write(path, "one\ntwo\nthree\n")
        try await validate(model)
        XCTAssertEqual(model.annotations, [note])

        try repo.remove(path)
        await model.validateAnnotations(changes: [], root: root)
        XCTAssertTrue(model.annotations.isEmpty, "a missing file has none of the lines")
    }

    // MARK: Marking lines

    /// Lines 2 and 3 changed with a line added between them, and line 28 changed: two hunks.
    @MainActor
    private func modelWithTwoHunks() async throws -> RepoModel {
        try repo.write(path, (1...30).map { "line \($0)\n" }.joined())
        try repo.commit("Initial")
        try repo.write(path, (1...30).map {
            $0 == 2 ? "changed 2\ninserted\n" : $0 == 3 ? "changed 3\n" : $0 == 28 ? "changed 28\n" : "line \($0)\n"
        }.joined())
        return try await openModel()
    }

    @MainActor
    private func target(_ key: LineKey, in model: RepoModel, column: Int = 0,
                        file: StaticString = #filePath, line: UInt = #line) throws -> LineTarget {
        let row = try XCTUnwrap(model.rendered?.unified.first { $0.key == key }, "no row for \(key)", file: file, line: line)
        return LineTarget(path: path, key: key, rowID: row.id, column: column)
    }

    @MainActor
    func testDraggingMarksARangeInEitherDirection() async throws {
        let model = try await modelWithTwoHunks()
        let first = try target(added(2), in: model), second = try target(added(3), in: model)
        let fifth = try target(context(5), in: model)

        model.lineMouseDown(first)
        XCTAssertEqual(model.mark, LineMark(anchor: first, end: first))
        XCTAssertEqual(model.markedCode, "changed 2")

        model.extendMark(from: first, to: second)
        XCTAssertEqual(model.markedTarget?.anchor, NoteAnchor(path: path, key: added(2), endLine: 3))
        XCTAssertEqual(model.markedCode, "changed 2\ninserted")
        XCTAssertTrue(model.isMarked(second))
        XCTAssertFalse(model.isMarked(fifth))

        // Added and unchanged lines are both lines of the new file: one range.
        model.extendMark(from: first, to: fifth)
        XCTAssertEqual(model.markedCode, "changed 2\ninserted\nchanged 3\nline 4")

        // Dragging upwards: the range still starts at the upper line and is shown under the lower one.
        model.extendMark(from: fifth, to: first)
        XCTAssertEqual(model.markedTarget?.anchor, NoteAnchor(path: path, key: added(2), endLine: 5))
        XCTAssertEqual(model.markedTarget?.rowID, fifth.rowID)
    }

    @MainActor
    func testLinesThatCannotShareANoteAreNotMarkedTogether() async throws {
        let model = try await modelWithTwoHunks()
        let first = try target(added(2), in: model)
        let old = try target(removed(3), in: model)
        let farAway = try target(added(29), in: model)
        XCTAssertEqual(model.rendered?.lineTexts[added(29)], "changed 28")
        XCTAssertNil(model.rendered?.lineTexts[context(15)], "the lines between the hunks aren't shown")

        XCTAssertNil(model.rangeTarget(from: first, to: old), "old and new lines")
        XCTAssertNil(model.rangeTarget(from: first, to: farAway), "lines in between that aren't shown")
        XCTAssertNil(model.rangeTarget(from: first, to: try target(added(3), in: model, column: 2)), "two columns")
        XCTAssertNil(model.rangeTarget(from: first, to: first), "one line is no range")
        XCTAssertNil(model.rangeTarget(from: nil, to: first))

        model.extendMark(from: first, to: old)
        XCTAssertEqual(model.mark, LineMark(anchor: first, end: first), "only the line the drag started on")
    }

    @MainActor
    func testAnnotatingMarkedLinesSavesOneNoteUnderTheLastLine() async throws {
        let model = try await modelWithTwoHunks()
        let first = try target(added(2), in: model), second = try target(added(3), in: model)
        model.lineMouseDown(first)
        model.extendMark(from: first, to: second)

        model.annotate(at: second)
        XCTAssertEqual(model.editing?.note.anchor, NoteAnchor(path: path, key: added(2), endLine: 3))
        XCTAssertTrue(model.isInRange(path: path, key: added(3)), "the range being annotated")
        XCTAssertFalse(model.isInRange(path: path, key: context(4)))
        model.editorDraft.text = "Both lines"
        model.saveEditing()

        let note = try XCTUnwrap(model.annotations.first)
        XCTAssertEqual(model.annotations.count, 1)
        XCTAssertEqual(note.location, "f.txt:2-3 (+)")
        XCTAssertEqual(note.lineTexts, ["changed 2", "inserted"])
        XCTAssertEqual(model.annotationsMarkdown, "## f.txt:2-3 (+)\nBoth lines\n")
        XCTAssertTrue(model.isInRange(path: path, key: added(2)))
        XCTAssertEqual(model.notesEnding(path: path, key: added(3)), [note])
        XCTAssertTrue(model.notesEnding(path: path, key: added(2)).isEmpty)

        // A line outside the marked ones is annotated alone.
        let fifth = try target(context(5), in: model)
        model.lineMouseDown(first)
        model.extendMark(from: first, to: second)
        model.annotate(at: fifth)
        XCTAssertEqual(model.editing?.note.anchor, NoteAnchor(path: path, key: context(5)))
        XCTAssertEqual(model.mark, LineMark(anchor: fifth, end: fifth))
        model.cancelEditing()
    }

    @MainActor
    func testSecondClickOnALineOpensItsEditor() async throws {
        let model = try await modelWithTwoHunks()
        let line = try target(added(3), in: model)
        model.lineMouseDown(line)
        XCTAssertNil(model.editing)
        model.lineMouseDown(line)
        XCTAssertEqual(model.editing?.note.anchor, NoteAnchor(path: path, key: added(3)))
        XCTAssertEqual(model.editing?.note.lineText, "inserted")
        model.cancelEditing()
    }
}
