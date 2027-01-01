import AppKit
import SwiftUI

/// The inputs that can change the rows of one file without changing the page style.
struct CanvasFileState: Equatable {
    let path: String
    let render: UUID
    let collapsed: Bool
    let unfolded: IndexSet
    let notes: [Annotation]
    let editing: EditSession?
    var hasNotes: Bool { editing != nil || !notes.isEmpty }
}

/// Every position here is local to the file, including the indices captured
/// by SwiftUI height callbacks. Inserting a file above it changes none of them.
final class CanvasFileLayout {
    let state: CanvasFileState?
    var rows: [CanvasRow] = []
    var index = CanvasIndex()
    var overlays: [Int: NSHostingView<AnyView>] = [:]
    var minimumWidth: CGFloat = 0

    // Keep two Markdown widths for alternating sidebar states. Code only
    // needs the current cache because short lines can be shared across widths.
    var text: [FindSlot: CanvasText] = [:]
    private var previousText: [FindSlot: CanvasText] = [:]
    private let measure: CGFloat?
    private var previousMeasure: CGFloat?

    init(state: CanvasFileState? = nil, measure: CGFloat? = nil, previous: CanvasFileLayout? = nil) {
        self.state = state
        self.measure = measure
        guard let previous, previous.state?.render == state?.render else { return }
        if measure == previous.measure {
            text = previous.text
            previousText = previous.previousText
            previousMeasure = previous.previousMeasure
        } else {
            if measure == previous.previousMeasure { text = previous.previousText }
            previousText = previous.text
            previousMeasure = previous.measure
        }
    }

    func append(_ kind: CanvasRow.Kind, path: String, id: PageRowID? = nil, height: CGFloat) {
        rows.append(CanvasRow(path: path, id: id, kind: kind))
        index.append(height, id: id)
    }
}

/// A page is an ordered list of measured files, optionally preceded by a
/// commit message. Reordering it only changes the offsets of the files.
struct CanvasPageIndex: RandomAccessCollection {
    struct Section {
        let file: CanvasFileLayout
        let position: Int?
        let start: Int
        var top: CGFloat
        var bottom: CGFloat { top + file.index.height }
    }

    private(set) var sections: [Section] = []
    private var paths: [String: Int] = [:]
    private(set) var height: CGFloat = 0
    let startIndex = 0
    private(set) var endIndex = 0

    mutating func append(_ file: CanvasFileLayout, position: Int? = nil) {
        if let path = file.state?.path { paths[path] = sections.count }
        sections.append(Section(file: file, position: position, start: endIndex, top: height))
        height += file.index.height
        endIndex += file.rows.count
    }

    func section(for path: String) -> Section? {
        paths[path].map { sections[$0] }
    }

    func position(of id: PageRowID) -> Int? {
        guard let section = section(for: id.path), let local = section.file.index.positions[id] else { return nil }
        return section.start + local
    }

    private func firstSection(where matches: (Section) -> Bool) -> Int {
        var low = 0, high = sections.count
        while low < high {
            let mid = (low + high) / 2
            if matches(sections[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    func section(containing row: Int) -> Section {
        sections[firstSection { $0.start + $0.file.rows.count > row }]
    }

    subscript(row: Int) -> CanvasRow {
        let section = section(containing: row)
        return section.file.rows[row - section.start]
    }

    func edge(_ row: Int) -> CGFloat {
        if row == endIndex { return height }
        let section = section(containing: row)
        return section.top + section.file.index.edges[row - section.start]
    }

    func first(at y: CGFloat) -> Int {
        let i = firstSection { $0.bottom > y }
        guard i < sections.count else { return endIndex }
        let section = sections[i]
        return section.start + section.file.index.first(at: y - section.top)
    }

    func rows(in rect: CGRect) -> Range<Int> {
        let start = first(at: rect.minY)
        guard rect.height > 0, rect.maxY > 0 else { return start..<start }
        return start..<Swift.min(endIndex, first(at: rect.maxY.nextDown) + 1)
    }

    func visibleSections(in rect: CGRect) -> ArraySlice<Section> {
        let start = firstSection { $0.bottom > rect.minY }
        let end = firstSection { $0.top >= rect.maxY }
        return sections[start..<Swift.max(start, end)]
    }

    mutating func resize(_ file: CanvasFileLayout, row: Int, to newHeight: CGFloat) {
        let oldHeight = file.index.height
        file.index.resize(row, to: newHeight)
        let delta = file.index.height - oldHeight
        let section = file.state.flatMap { paths[$0.path] } ?? 0
        for i in (section + 1)..<sections.count { sections[i].top += delta }
        height += delta
    }
}
