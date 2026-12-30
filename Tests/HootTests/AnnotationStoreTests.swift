import AppKit
import XCTest
@testable import Hoot

final class AnnotationStoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let note = Annotation(path: "Example.swift", text: "Check this")

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    func testOpeningAndCancellingCreateNoStorage() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".swift")
        try Data("let value = 42".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let library = AnnotationLibrary(directory: directory)
        let model = RepoModel(annotationLibrary: library)
        await model.open(.file(file))
        model.beginEditing(NoteAnchor(path: file.lastPathComponent))
        model.editorDraft.text = "Never saved"
        model.cancelEditing()
        model.beginEditing(NoteAnchor(path: file.lastPathComponent))
        model.saveEditing()
        XCTAssertTrue(try library.store(for: file.deletingLastPathComponent()).annotations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    func testOneDatabaseRestoresAnchorsAndRemovesEmptyItems() throws {
        let project = URL(fileURLWithPath: "/example")
        let file = project.appending(path: note.path)
        let range = Annotation(path: note.path, key: LineKey(side: .added, line: 2), text: "🦉",
                               lineText: "first", endLine: 3, lineTexts: ["first", "second"], rangeSide: .added)
        do {
            let library = AnnotationLibrary(directory: directory)
            let store = try library.store(for: project)
            XCTAssertTrue(try library.store(for: project) === store)
            try store.replace(with: [note, range])
            XCTAssertTrue(try library.store(for: file).annotations.isEmpty)
            try library.store(for: file).replace(with: [note])
        }
        do {
            let library = AnnotationLibrary(directory: directory)
            let store = try library.store(for: project)
            XCTAssertEqual(store.annotations, [note, range])
            try store.replace(with: [])
            XCTAssertEqual(try library.store(for: file).annotations, [note])
        }
        let reopened = AnnotationLibrary(directory: directory)
        XCTAssertTrue(try reopened.store(for: project).annotations.isEmpty)
        XCTAssertEqual(try reopened.store(for: file).annotations, [note])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.contains("Annotations.store"))
        XCTAssertFalse(files.contains { $0 == "repositories" || $0.hasSuffix(".md") || $0.hasSuffix(".json") })
    }

    @MainActor
    func testCleanupStartsAboveLimitAndStopsAtEightyPercent() throws {
        let bytes = try PropertyListEncoder().encode([note]).count
        var now = Date(timeIntervalSince1970: 1_600_000_000)
        let library = AnnotationLibrary(byteLimit: 10 * bytes, now: { now })
        let urls = (0...10).map { URL(fileURLWithPath: "/project-\($0)") }
        let open = try library.store(for: urls[0])
        for url in urls.prefix(9) {
            try library.store(for: url).replace(with: [note])
            now.addTimeInterval(60)
        }
        now.addTimeInterval(2 * 366 * 86_400)
        try library.store(for: urls[9]).replace(with: [note])
        // The first closed item survives at exactly the limit. Reading it makes it recent.
        XCTAssertEqual(try library.store(for: urls[1]).annotations, [note])
        try library.store(for: urls[10]).replace(with: [note])
        for (index, url) in urls.enumerated() {
            let notes = try library.store(for: url).annotations
            XCTAssertEqual(notes, (2...4).contains(index) ? [] : [note], "project \(index)")
        }
        XCTAssertFalse(open.annotations.isEmpty)
    }

    @MainActor
    func testCleanupCountsPersistedNotesAfterRestart() throws {
        let bytes = try PropertyListEncoder().encode([note]).count
        let old = URL(fileURLWithPath: "/old")
        let current = URL(fileURLWithPath: "/current")
        do {
            let library = AnnotationLibrary(directory: directory, now: { .distantPast })
            try library.store(for: old).replace(with: [note])
        }
        do {
            let library = AnnotationLibrary(directory: directory, byteLimit: bytes + bytes / 2)
            try library.store(for: current).replace(with: [note])
        }
        let reopened = AnnotationLibrary(directory: directory)
        XCTAssertTrue(try reopened.store(for: old).annotations.isEmpty)
        XCTAssertEqual(try reopened.store(for: current).annotations, [note])
    }

    @MainActor
    func testFailedSaveLeavesNotesAvailableForCopyAndRetry() throws {
        // A regular file in place of the storage folder prevents database creation.
        try Data().write(to: directory)
        let project = URL(fileURLWithPath: "/example")
        let store = try AnnotationLibrary(directory: directory).store(for: project)
        XCTAssertThrowsError(try store.replace(with: [note]))
        XCTAssertEqual(store.annotations, [note])
        try FileManager.default.removeItem(at: directory)
        try store.replace(with: [note])
        XCTAssertEqual(try AnnotationLibrary(directory: directory).store(for: project).annotations, [note])
    }

    @MainActor
    func testCleanupNeverEvictsRecentItemsEvenWhenOverBudget() throws {
        var now = Date()
        let library = AnnotationLibrary(byteLimit: 1, now: { now })
        let first = URL(fileURLWithPath: "/first")
        try library.store(for: first).replace(with: [note])
        now.addTimeInterval(360 * 86_400)
        try library.store(for: URL(fileURLWithPath: "/second")).replace(with: [note])
        XCTAssertEqual(try library.store(for: first).annotations, [note])
    }

    @MainActor
    func testCopyUsesOneLivePrefixAcrossWindows() async throws {
        _ = NSApplication.shared
        let prefs = UserDefaults.standard
        let key = AnnotationCopy.prefixKey
        let old = prefs.object(forKey: key)
        defer { prefs.set(old, forKey: key) }
        let library = AnnotationLibrary()
        let models = [RepoModel(annotationLibrary: library), RepoModel(annotationLibrary: library)]
        for (i, model) in models.enumerated() {
            let folder = directory.appending(path: "project-\(i)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            await model.open(.folder(folder))
            model.annotations = [note]
        }
        prefs.set(" Review this.\n", forKey: key)
        for model in models { XCTAssertEqual(model.annotationsMarkdown, "Review this.\n\n## Example.swift\nCheck this\n") }
        prefs.set("", forKey: key)
        for model in models { XCTAssertEqual(model.annotationsMarkdown, "## Example.swift\nCheck this\n") }
    }
}
