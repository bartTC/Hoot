import Foundation
import SwiftData

/// A document or repository has a row only while it has notes. Its notes are always
/// opened, validated and copied together, so keep their order and anchors in one payload.
@Model
private final class StoredAnnotations {
    @Attribute(.unique) var path: String
    var lastUsed: Date
    var payload: Data
    var byteCount: Int

    init(path: String, payload: Data, now: Date) {
        self.path = path
        self.payload = payload
        byteCount = payload.count
        lastUsed = now
    }
}

/// One local database for the app. A document and its detached windows share the
/// same live store. Closing the last window releases the in-memory copy.
@MainActor
final class AnnotationLibrary {
    static let shared = AnnotationLibrary(directory: URL.applicationSupportDirectory.appending(path: "Hoot"))

    private let stores = NSMapTable<NSString, AnnotationStore>.strongToWeakObjects()
    private let url: URL?
    private let byteLimit: Int
    private let now: () -> Date
    private var context: ModelContext?
    private var totalBytes: Int?

    /// Omit the directory for an isolated, in-memory library.
    init(directory: URL? = nil, byteLimit: Int = 100_000_000, now: @escaping () -> Date = Date.init) {
        url = directory?.appending(path: "Annotations.store")
        self.byteLimit = byteLimit
        self.now = now
    }

    func store(for root: URL) throws -> AnnotationStore {
        let path = root.path
        if let store = stores.object(forKey: path as NSString) { return store }
        var notes: [Annotation] = []
        // Even opening a SwiftData container would create files on a fresh install.
        if context != nil || url.map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
            let db = try database()
            if let row = try record(for: path, in: db) {
                notes = try PropertyListDecoder().decode([Annotation].self, from: row.payload)
                row.lastUsed = now()
                try commit(db)
            }
        }
        let store = AnnotationStore(root: root, annotations: notes, library: self)
        stores.setObject(store, forKey: path as NSString)
        return store
    }

    private func database() throws -> ModelContext {
        if let context { return context }
        let config: ModelConfiguration
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            config = ModelConfiguration(url: url, cloudKitDatabase: .none)
        } else {
            config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        let container = try ModelContainer(for: StoredAnnotations.self, configurations: config)
        let db = ModelContext(container)
        db.autosaveEnabled = false
        context = db
        return db
    }

    private func record(for path: String, in db: ModelContext) throws -> StoredAnnotations? {
        var query = FetchDescriptor<StoredAnnotations>(predicate: #Predicate { $0.path == path })
        query.fetchLimit = 1
        return try db.fetch(query).first
    }

    fileprivate func save(_ notes: [Annotation], for path: String) throws {
        if notes.isEmpty && context == nil { return }
        let db = try database()
        let row = try record(for: path, in: db)
        let oldBytes = row?.byteCount ?? 0
        var bytes = try totalBytes ?? storedBytes(in: db)
        if notes.isEmpty {
            if let row { db.delete(row) }
            bytes -= oldBytes
        } else {
            let data = try PropertyListEncoder().encode(notes)
            if let row {
                row.payload = data
                row.byteCount = data.count
                row.lastUsed = now()
            } else {
                db.insert(StoredAnnotations(path: path, payload: data, now: now()))
            }
            bytes += data.count - oldBytes
        }
        try commit(db)
        totalBytes = bytes
        // Maintenance must never turn a successful save into a failed edit.
        if bytes > byteLimit {
            do { try prune(in: db, bytes: bytes) }
            catch { NSLog("Could not prune old annotations: %@", error.localizedDescription) }
        }
    }

    private func commit(_ db: ModelContext) throws {
        do {
            try db.save()
        } catch {
            db.rollback()
            throw error
        }
    }

    /// Count the encoded notes, excluding SQLite journals and reusable empty pages.
    private func storedBytes(in db: ModelContext) throws -> Int {
        var query = FetchDescriptor<StoredAnnotations>()
        query.propertiesToFetch = [\.byteCount]
        return try db.fetch(query).reduce(0) { $0 + $1.byteCount }
    }

    /// Only closed items unused for a year are eligible, even if that leaves us over budget.
    private func prune(in db: ModelContext, bytes: Int) throws {
        guard let cutoff = Calendar.current.date(byAdding: .year, value: -1, to: now()) else { return }
        var query = FetchDescriptor<StoredAnnotations>(predicate: #Predicate { $0.lastUsed < cutoff },
                                                       sortBy: [SortDescriptor(\.lastUsed)])
        query.propertiesToFetch = [\.path, \.byteCount, \.lastUsed]
        var remaining = bytes
        for row in try db.fetch(query) {
            if remaining <= byteLimit * 4 / 5 { break }
            guard stores.object(forKey: row.path as NSString) == nil else { continue }
            remaining -= row.byteCount
            db.delete(row)
        }
        try commit(db)
        totalBytes = remaining
    }
}

@MainActor
final class AnnotationStore: ObservableObject {
    let root: URL
    private let library: AnnotationLibrary
    @Published private(set) var annotations: [Annotation]

    fileprivate init(root: URL, annotations: [Annotation], library: AnnotationLibrary) {
        self.root = root
        self.annotations = annotations
        self.library = library
    }

    func replace(with notes: [Annotation]) throws {
        // Keep edits available to copy even when the disk is full.
        annotations = notes
        try library.save(notes, for: root.path)
    }
}

/// A single prefix for Copy in every window. Markdown is produced only on demand.
enum AnnotationCopy {
    static let prefixKey = "annotationCopyPrefix"

    static func markdown(for annotations: [Annotation], prefix: String) -> String {
        guard !annotations.isEmpty else { return "" }
        let notes = annotations.map(\.markdown).joined(separator: "\n\n") + "\n"
        let text = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? notes : text + "\n\n" + notes
    }
}
