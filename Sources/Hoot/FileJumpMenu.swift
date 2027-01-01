import AppKit
import SwiftUI

/// A file's path as a menu of the files in the working tree, folder or selected commit,
/// grouped by folder. It is there with the sidebar hidden too.
///
/// The menu is an AppKit one whose file items draw themselves (`FileMenuRow`): that puts the
/// sidebar's status badge at an item's right edge, and lets a click go to the file at once.
struct FileJumpMenu: View {
    /// The file whose name this is; it has the checkmark.
    let change: FileChange
    let makeMenu: (Presenter?) -> NSMenu
    private let hint: String
    private let pick: (String) -> Void
    @StateObject private var presenter = Presenter()

    struct Group: Equatable {
        let folder: String
        var files: [FileChange]
    }

    /// Files that follow one another in the same folder share a section under that folder's path.
    static func groups(_ files: [FileChange]) -> [Group] {
        var groups: [Group] = []
        for file in files {
            let folder = (file.path as NSString).deletingLastPathComponent
            if groups.last?.folder == folder {
                groups[groups.count - 1].files.append(file)
            } else {
                groups.append(Group(folder: folder, files: [file]))
            }
        }
        return groups
    }

    /// A file opened by itself shows its siblings through the window, not through the model.
    init?(model: RepoModel, change: FileChange) {
        guard model.target?.isFile != true, !model.isFileWindow, model.jumpFiles.count > 1 else { return nil }
        self.change = change
        makeMenu = { Self.menu(files: model.jumpFiles, current: change.id, badges: model.isRepository, target: $0) }
        hint = "Go to another file (⌥⌘← and ⌥⌘→ step through them)"
        pick = { model.selection = $0 }
    }

    /// Only build the list when the menu opens, not once for every header in a large commit.
    init?(commit: RenderedCommit, change: FileChange, pick: @escaping (String) -> Void) {
        guard commit.files.count > 1 else { return nil }
        self.change = change
        makeMenu = { Self.menu(files: commit.files.map(\.change), current: change.id, badges: true, target: $0) }
        hint = "Go to another file in this commit"
        self.pick = pick
    }

    var body: some View {
        Button {
            presenter.show(makeMenu(presenter), pick: pick)
        } label: {
            HStack(spacing: 4) {
                Text(change.path).fontWeight(.semibold)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(AnchorView(presenter: presenter))
        .help(hint)
    }

    /// One item per file under its folder's header; a changed file's badge stands at the right.
    static func menu(files: [FileChange], current: String?, badges: Bool, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        let width = FileMenuRow.width(for: files.map(\.fileName), badges: badges)
        for group in groups(files) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if !group.folder.isEmpty { menu.addItem(.sectionHeader(title: group.folder)) }
            for file in group.files {
                let item = NSMenuItem(title: file.fileName, action: #selector(Presenter.pick(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = file.path
                item.state = file.id == current ? .on : .off
                let changed = badges && !file.isUnchanged
                item.view = FileMenuRow(title: file.fileName, checked: file.id == current,
                                        badge: changed ? file.statusLabel : nil, width: width)
                if changed { item.view?.toolTip = file.statusDescription }
                menu.addItem(item)
            }
        }
        return menu
    }

    /// Pops the menu up under the name and passes the picked file on.
    @MainActor
    final class Presenter: NSObject, ObservableObject, NSMenuDelegate {
        weak var anchor: NSView?
        private var pick: (String) -> Void = { _ in }

        func show(_ menu: NSMenu, pick: @escaping (String) -> Void) {
            guard let anchor else { return }
            self.pick = pick
            let below = anchor.isFlipped ? anchor.bounds.maxY + 6 : -6
            menu.delegate = self
            menu.popUp(positioning: nil, at: NSPoint(x: -12, y: below), in: anchor)
        }

        /// The rows draw their own highlight.
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            for item in menu.items { item.view?.needsDisplay = true }
        }

        @objc func pick(_ sender: NSMenuItem) {
            if let path = sender.representedObject as? String { pick(path) }
        }
    }

    /// The AppKit view behind the name, for the menu to open under.
    private struct AnchorView: NSViewRepresentable {
        let presenter: Presenter

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            presenter.anchor = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { presenter.anchor = view }
    }
}

/// A file's item in the file menu, drawn like a menu item: the checkmark of the shown file, the
/// name, and a changed file's status badge at the right edge.
///
/// It takes the click itself. A menu flashes the chosen item and fades before it sends the
/// item's action, a third of a second in which the window still showed the old file.
final class FileMenuRow: NSView {
    let title: String
    let checked: Bool
    let badge: String?

    private static let font = NSFont.menuFont(ofSize: 0)
    private static let height: CGFloat = 24
    /// Where a menu puts an item's title when it keeps a column for checkmarks.
    private static let titleX: CGFloat = 30
    private static let trailing: CGFloat = 18

    static func width(for titles: [String], badges: Bool) -> CGFloat {
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let badge = badges ? 28 + StatusBadge.box(for: font.pointSize) : 0
        return (titleX + widest + badge + trailing).rounded(.up)
    }

    init(title: String, checked: Bool, badge: String?, width: CGFloat) {
        self.title = title
        self.checked = checked
        self.badge = badge
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        autoresizingMask = .width
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = enclosingMenuItem?.isHighlighted == true
        if highlighted {
            // A menu's own highlight, measured against an item it draws itself.
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 7, yRadius: 7).fill()
        }
        let color: NSColor = highlighted ? .selectedMenuItemTextColor : .labelColor
        let text = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: color])
        let textSize = text.size()
        text.draw(at: NSPoint(x: Self.titleX, y: ((bounds.height - textSize.height) / 2).rounded()))
        if checked {
            let mark = NSAttributedString(string: "✓", attributes: [
                .font: NSFont.systemFont(ofSize: Self.font.pointSize, weight: .semibold), .foregroundColor: color])
            let size = mark.size()
            mark.draw(at: NSPoint(x: 19 - size.width / 2, y: ((bounds.height - size.height) / 2).rounded()))
        }
        if let badge {
            let box = StatusBadge.box(for: Self.font.pointSize)
            let frame = NSRect(x: bounds.maxX - Self.trailing - box, y: ((bounds.height - box) / 2).rounded(),
                               width: box, height: box)
            // The badge draws from its own origin.
            let transform = NSAffineTransform()
            transform.translateX(by: frame.minX, yBy: frame.minY)
            NSGraphicsContext.saveGraphicsState()
            transform.concat()
            StatusBadge.draw(badge, size: Self.font.pointSize, in: NSRect(origin: .zero, size: frame.size),
                             color: highlighted ? color : .secondaryLabelColor)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, let menu = item.menu, let action = item.action else { return }
        menu.cancelTrackingWithoutAnimation()
        NSApp.sendAction(action, to: item.target, from: item)
    }
}
