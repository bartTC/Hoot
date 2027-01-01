import AppKit
import SwiftUI

// MARK: - What is searched

/// A text of the diff area that Find (⌘F) looks through: a line of a diff, a block of a
/// rendered Markdown file, or a cell of one of its tables.
struct FindSlot: Hashable {
    let file: String
    /// The row of the diff area, as the layout shown numbers its rows.
    let row: Int
    /// 1, 2: the left and the right half of side by side. 0: the whole row, or a text that is
    /// the same on both halves (an unchanged line), which is searched once.
    let column: Int
    /// The cell of a row of a rendered table.
    var cell = 0

    /// The slot of a text in one half of a row; an unchanged text is the same in both halves.
    static func side(_ column: Int, of row: Int, in file: String, unchanged: Bool, cell: Int = 0) -> FindSlot {
        FindSlot(file: file, row: row, column: unchanged ? 0 : column, cell: cell)
    }
}

struct FindMatch: Equatable {
    let slot: FindSlot
    /// The characters of the slot's text that match.
    let range: Range<Int>
    /// Where the slot comes in the order the view shows them.
    fileprivate let order: Int

    /// How far along an unwrapped line the match starts (0...1), `columns` being the longest
    /// line: as a scroll anchor's x it brings the match into view sideways.
    func fraction(of columns: Int) -> CGFloat {
        min(CGFloat(range.lowerBound) / CGFloat(max(columns, 1)), 1)
    }
}

/// A request to scroll to a match (each request is distinct, so repeats trigger again).
struct FindReveal: Equatable {
    let match: FindMatch
    let nonce = UUID()
}

/// A file as the diff area shows it: what Find looks through.
struct FindFile {
    let id: String
    let diff: RenderedDiff
    let layout: DiffMode

    /// Tells one rendering of a file in a layout from another, without comparing the rows.
    struct Signature: Equatable {
        let id: String
        let render: UUID
        let layout: DiffMode
    }

    var signature: Signature { Signature(id: id, render: diff.renderID, layout: layout) }

    /// The file's texts in the order they are shown.
    fileprivate func texts(_ append: (FindSlot, AttributedString) -> Void) {
        func add(_ row: MarkdownRow, rowID: Int, column: Int) {
            func cells(_ values: [AttributedString]) {
                for (index, cell) in values.enumerated() {
                    append(FindSlot(file: id, row: rowID, column: column, cell: index), cell)
                }
            }
            switch row.content {
            case .text(let text, _), .code(let text, _):
                append(FindSlot(file: id, row: rowID, column: column), text)
            case .properties(let properties):
                cells(properties.cells)
            case .tableRow(let values, _, _, _):
                cells(values)
            case .rule, .image:
                break
            }
        }
        switch (diff.markdown, layout) {
        case (let markdown?, .unified):
            for row in markdown.rows { add(row, rowID: row.id, column: 0) }
        case (let markdown?, .split):
            for row in markdown.split {
                let same = row.left?.change == .context && row.right?.change == .context
                if let left = row.left, !same { add(left, rowID: row.id, column: left.change == .context ? 0 : 1) }
                if let right = row.right { add(right, rowID: row.id, column: right.change == .context ? 0 : 2) }
            }
        case (nil, .unified):
            for row in diff.unified where row.key != nil {
                append(FindSlot(file: id, row: row.id, column: 0), row.text)
            }
        case (nil, .split):
            for row in diff.split where row.header == nil {
                let same = row.left?.kind == .context && row.right?.kind == .context
                if let left = row.left, !same {
                    append(.side(1, of: row.id, in: id, unchanged: left.kind == .context), left.text)
                }
                if let right = row.right {
                    append(.side(2, of: row.id, in: id, unchanged: right.kind == .context), right.text)
                }
            }
        }
    }
}

/// Every text Find looks through, in one string: one search goes through all of them (a search
/// per line takes many times as long).
private struct FindTexts {
    /// The texts in the order they are shown, a line break after each.
    let all: NSString
    let slots: [FindSlot]
    /// Where each slot's text starts in `all` (UTF-16), and the length of `all` at the end.
    let starts: [Int]

    init(_ files: [FindFile]) {
        let all = NSMutableString()
        var slots: [FindSlot] = []
        var starts: [Int] = []
        for file in files {
            file.texts { slot, text in
                slots.append(slot)
                starts.append(all.length)
                all.append(String(text.characters))
                all.append("\n")
            }
        }
        starts.append(all.length)
        self.all = all
        self.slots = slots
        self.starts = starts
    }

    /// Where a text is in these, in order: at most `limit` matches, and whether there are more.
    /// Upper and lower case are the same. A match is within one slot's text.
    func matches(of query: String, limit: Int) -> (found: [FindMatch], limited: Bool) {
        var found: [FindMatch] = []
        var slot = 0
        var text: (slot: Int, string: String)? // the text of the slot of the last match
        var location = 0
        while location < all.length {
            let hit = all.range(of: query, options: .caseInsensitive,
                                range: NSRange(location: location, length: all.length - location))
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            while starts[slot + 1] <= hit.location { slot += 1 }
            let start = starts[slot], end = starts[slot + 1] - 1 // without the line break
            guard NSMaxRange(hit) <= end else {
                location = hit.location + 1 // across two texts (a text with a line break in it)
                continue
            }
            guard found.count < limit else { return (found, true) }
            if text?.slot != slot {
                text = (slot, all.substring(with: NSRange(location: start, length: end - start)))
            }
            // Characters, as the text's highlighting counts them.
            let string = text!.string
            let lower = String.Index(utf16Offset: hit.location - start, in: string)
            let upper = String.Index(utf16Offset: NSMaxRange(hit) - start, in: string)
            let first = string.distance(from: string.startIndex, to: lower)
            let range = first..<(first + max(string.distance(from: lower, to: upper), 1))
            if found.last?.slot != slots[slot] || found.last?.range != range { // not twice within a character
                found.append(FindMatch(slot: slots[slot], range: range, order: slot))
            }
            location = NSMaxRange(hit)
        }
        return (found, false)
    }
}

// MARK: - State

/// Find in the diff area (⌘F): the text looked for, where it is in what the diff area shows,
/// and the match last jumped to. One per window. Its own object, so typing in the find bar
/// redraws the bar and the lines, not everything observing the model.
@MainActor
final class FindState: ObservableObject {
    /// More matches than this aren't collected (one letter in a large commit).
    static let matchLimit = 10_000

    /// The find bar is open. Matches are only looked for, and highlighted, while it is.
    @Published private(set) var isShown = false
    @Published var query = "" {
        didSet { if query != oldValue { search(following: true) } }
    }
    /// In the order the view shows them.
    @Published private(set) var matches: [FindMatch] = []
    /// There are more matches than `matches` has (see `matchLimit`).
    @Published private(set) var hitLimit = false
    /// The match last jumped to, an index of `matches`; nil before the first jump.
    @Published private(set) var current: Int?
    /// The match to scroll to; handled by the diff view.
    @Published private(set) var reveal: FindReveal?
    /// Bumped to put the keyboard focus into the bar's field (⌘F).
    @Published private(set) var focusRequest = 0
    /// The last request the field acted on.
    var handledFocus = 0
    /// The bar and its field while they're on screen, to tell clicks in the bar from clicks
    /// elsewhere (which take the focus from the field).
    weak var bar: NSView?
    weak var field: NSSearchField?

    private var files: [FindFile] = []
    /// The texts of `files`, read from the rows when they are first searched.
    private var texts: FindTexts?
    private var ranges: [FindSlot: [Range<Int>]] = [:]

    var currentMatch: FindMatch? { current.flatMap { matches[safe: $0] } }

    /// What the bar says next to the field.
    var status: String {
        guard !query.isEmpty else { return "" }
        if matches.isEmpty { return "Not found" }
        let total = matches.count.formatted() + (hitLimit ? "+" : "")
        if let current { return "\(current + 1) of \(total)" }
        return matches.count == 1 ? "1 match" : "\(total) matches"
    }

    /// Opens the bar (⌘F) and puts the focus in its field, with what it says selected.
    func show() {
        if !isShown {
            isShown = true
            search(following: false)
        }
        focusRequest += 1
    }

    /// Closes the bar (Done, Esc): the matches are no longer highlighted. What was looked for
    /// is kept for the next time.
    func close() {
        guard isShown else { return }
        isShown = false
        search(following: false)
    }

    /// The diff area shows these files now (another file, another layout, or the same ones
    /// rendered again after a change on disk).
    func setContent(_ files: [FindFile]) {
        self.files = files
        texts = nil
        search(following: false)
    }

    /// Jumps to the next or the previous match (⌘G / ⇧⌘G, Return / ⇧Return in the field); after
    /// the last one comes the first one again. Before the first jump: to the first or the last
    /// match of the view.
    func step(forward: Bool) {
        if !isShown {
            isShown = true
            search(following: false)
        }
        guard !query.isEmpty else {
            focusRequest += 1 // nothing to look for yet
            return
        }
        guard !matches.isEmpty else {
            NSSound.beep()
            return
        }
        let count = matches.count
        let index = current.map { ($0 + (forward ? 1 : count - 1)) % count } ?? (forward ? 0 : count - 1)
        current = index
        reveal = FindReveal(match: matches[index])
    }

    /// Looks for the text in what the diff area shows.
    ///
    /// - Parameter following: the text changed while typing: the current match becomes the
    ///   first one at or after where it was, and is scrolled to. Otherwise the content changed:
    ///   the current match stays if it is still there, and nothing scrolls.
    private func search(following: Bool) {
        let previous = currentMatch
        guard isShown, !query.isEmpty, !files.isEmpty else {
            ranges = [:]
            if hitLimit { hitLimit = false }
            if current != nil { current = nil }
            if !matches.isEmpty { matches = [] }
            return
        }
        let texts = self.texts ?? FindTexts(files)
        self.texts = texts
        let (found, limited) = texts.matches(of: query, limit: Self.matchLimit)
        var bySlot: [FindSlot: [Range<Int>]] = [:]
        for match in found { bySlot[match.slot, default: []].append(match.range) }

        var index: Int?
        if following {
            if let previous {
                index = found.firstIndex { ($0.order, $0.range.lowerBound) >= (previous.order, previous.range.lowerBound) }
            }
            if index == nil, !found.isEmpty { index = 0 }
        } else if let previous {
            index = found.firstIndex { $0.slot == previous.slot && $0.range == previous.range }
        }
        ranges = bySlot
        hitLimit = limited
        matches = found
        current = index
        if following, let index { reveal = FindReveal(match: found[index]) }
    }

    func highlights(in slot: FindSlot) -> [Range<Int>] { ranges[slot] ?? [] }

    // MARK: Highlighting

    /// A text of the diff area with the matches in it highlighted, the current one stronger.
    func highlighted(_ text: AttributedString, in slot: FindSlot) -> AttributedString {
        guard let found = ranges[slot] else { return text }
        var result = text
        let count = text.characters.count
        let current = currentMatch.flatMap { $0.slot == slot ? $0.range : nil }
        for range in found where range.upperBound <= count {
            let start = result.characters.index(result.startIndex, offsetBy: range.lowerBound)
            let end = result.characters.index(start, offsetBy: range.count)
            if range == current {
                result[start..<end].backgroundColor = FindStyle.current
                result[start..<end].foregroundColor = .black
            } else {
                result[start..<end].backgroundColor = FindStyle.match
            }
        }
        return result
    }

    /// A click outside the bar takes the keyboard focus from its field: a line clicked is
    /// marked, and typing then annotates it instead of changing what is looked for.
    func resignFocusOnClickOutside(_ event: NSEvent) {
        guard isShown, let bar, let window = bar.window, window === event.window,
              field?.currentEditor() != nil,
              !bar.bounds.contains(bar.convert(event.locationInWindow, from: nil)) else { return }
        window.makeFirstResponder(nil)
    }
}

enum FindStyle {
    /// Behind the match last jumped to (with black text), and behind every other match.
    static let current = Color(nsColor: .findHighlightColor)
    static let match = Color.yellow.opacity(0.38)
}

extension RepoModel {
    /// Find… (⌘F). An open annotation editor is saved first, like by a click elsewhere.
    func showFind() {
        saveEditing()
        find.show()
    }
}

// MARK: - Views

/// A text of the diff area, with the find matches in it highlighted.
struct FindableText: View {
    @ObservedObject var find: FindState
    let text: AttributedString
    let slot: FindSlot

    var body: some View {
        Text(find.highlighted(text, in: slot))
    }
}

/// Tells Find what the diff area shows, whenever that changes.
private struct FindContent: ViewModifier {
    let find: FindState
    let files: [FindFile]

    func body(content: Content) -> some View {
        content.onChange(of: files.map(\.signature), initial: true) { find.setContent(files) }
    }
}

/// Scrolls to a match when Find asks for it.
private struct FindRevealer: ViewModifier {
    @ObservedObject var find: FindState
    let reveal: (FindMatch) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: find.reveal) {
            if let request = find.reveal { reveal(request.match) }
        }
    }
}

extension View {
    /// On a view of the diff area: these are the files it shows, for Find to look through.
    func findContent(_ find: FindState, files: [FindFile]) -> some View {
        modifier(FindContent(find: find, files: files))
    }

    /// On the diff area's scroll view: scrolls to the match Find jumps to.
    func onFindReveal(_ find: FindState, perform reveal: @escaping (FindMatch) -> Void) -> some View {
        modifier(FindRevealer(find: find, reveal: reveal))
    }
}

/// Esc unmarks the marked lines. An open annotation editor's Cancel takes Esc first, and the
/// find bar's Done after it.
struct UnmarkOnEscape: View {
    @ObservedObject var model: RepoModel
    @ObservedObject var find: FindState

    init(model: RepoModel) {
        self.model = model
        self.find = model.find
    }

    var body: some View {
        if model.mark != nil && model.editing == nil && !find.isShown {
            Button("") { model.mark = nil }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
        }
    }
}

/// The find bar above the diff area, while Find is open: the field, how many matches there
/// are, and buttons for the previous and the next one.
struct FindBar: View {
    @ObservedObject var find: FindState
    /// Esc closes the bar wherever the focus is (not while an annotation editor is open, whose
    /// Cancel is Esc).
    let escCloses: Bool
    /// A line under the bar, where what follows has none above it.
    let divider: Bool

    var body: some View {
        if find.isShown {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    FindField(find: find)
                        .frame(minWidth: 120)
                    if !find.status.isEmpty {
                        Text(find.status)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    ControlGroup {
                        Button { find.step(forward: false) } label: {
                            Label("Previous Match", systemImage: "chevron.left")
                        }
                        .help("Previous match (⇧⌘G, or ⇧Return in the field)")
                        Button { find.step(forward: true) } label: {
                            Label("Next Match", systemImage: "chevron.right")
                        }
                        .help("Next match (⌘G, or Return in the field)")
                    }
                    .fixedSize()
                    .disabled(find.matches.isEmpty)
                    Button("Done") { find.close() }
                        .keyboardShortcut(escCloses ? .cancelAction : nil)
                        .help("Close the find bar (Esc)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .windowBackgroundColor))
                .background(FindBarFrame(find: find))
                if divider { Divider() }
            }
        }
    }
}

/// Sits behind the bar, so its frame is known in AppKit terms (see
/// `FindState.resignFocusOnClickOutside`).
private struct FindBarFrame: NSViewRepresentable {
    let find: FindState

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        find.bar = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        find.bar = view
    }
}

/// The bar's search field. Return jumps to the next match and ⇧Return to the previous one, Esc
/// closes the bar, and it takes the focus once per request of the find state. (A SwiftUI text
/// field can't tell Return from ⇧Return.)
private struct FindField: NSViewRepresentable {
    @ObservedObject var find: FindState

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Find"
        field.stringValue = find.query
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        // The clear button changes the text without telling the delegate.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel("Find in the changes shown")
        find.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.find = find
        find.field = field
        if field.stringValue != find.query { field.stringValue = find.query }
        guard find.focusRequest != find.handledFocus else { return }
        find.handledFocus = find.focusRequest
        DispatchQueue.main.async { [weak field] in
            guard let field, field.window != nil else { return }
            field.selectText(nil) // takes the focus, with what the field says selected
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(find: find) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var find: FindState
        init(find: FindState) { self.find = find }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            find.query = field.stringValue
        }

        @objc func changed(_ field: NSSearchField) {
            find.query = field.stringValue
        }

        /// Not called while an input method is composing: Return and Esc are its own then.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                find.close()
                return true
            }
            guard selector == #selector(NSResponder.insertNewline(_:))
                    || selector == #selector(NSResponder.insertLineBreak(_:)) else { return false }
            find.query = control.stringValue
            find.step(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
            return true
        }
    }
}
