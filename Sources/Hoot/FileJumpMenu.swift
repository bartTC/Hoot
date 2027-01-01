import AppKit
import SwiftUI

/// A file's path as a menu of the files one can go to from it (⌥⌘←/→ step through the same
/// ones), grouped by folder like the sidebar. It is there with the sidebar hidden too.
///
/// The menu is an AppKit one: only there can an item show the sidebar's status badge at its
/// right edge.
struct FileJumpMenu: View {
    @ObservedObject var model: RepoModel
    /// The file whose name this is; it has the checkmark.
    let change: FileChange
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
    static func isOffered(in model: RepoModel) -> Bool {
        model.target?.isFile != true && !model.isFileWindow && model.jumpFiles.count > 1
    }

    var body: some View {
        Button {
            presenter.show(Self.menu(files: model.jumpFiles, current: change.id, badges: model.isRepository,
                                     target: presenter)) { model.selection = $0 }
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
        .help("Go to another file (⌥⌘← and ⌥⌘→ step through them)")
    }

    /// One item per file under its folder's header; a changed file's badge stands at the right.
    static func menu(files: [FileChange], current: String?, badges: Bool, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        let font = NSFont.menuFont(ofSize: 0)
        let box = StatusBadge.box(for: font.pointSize)
        let widest = files.map { ($0.fileName as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: (widest + 28 + box).rounded(.up))]
        style.lineBreakMode = .byClipping
        for group in groups(files) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if !group.folder.isEmpty { menu.addItem(.sectionHeader(title: group.folder)) }
            for file in group.files {
                let item = NSMenuItem(title: file.fileName, action: #selector(Presenter.pick(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = file.path
                item.state = file.id == current ? .on : .off
                if badges, !file.isUnchanged {
                    let badge = NSTextAttachment()
                    badge.image = StatusBadge.image(file.statusLabel, size: font.pointSize)
                    badge.bounds = NSRect(x: 0, y: ((font.capHeight - box) / 2).rounded(), width: box, height: box)
                    let title = NSMutableAttributedString(string: file.fileName + "\t")
                    title.append(NSAttributedString(attachment: badge))
                    title.addAttributes([.font: font, .paragraphStyle: style],
                                        range: NSRange(location: 0, length: title.length))
                    item.attributedTitle = title
                    item.toolTip = file.statusDescription
                }
                menu.addItem(item)
            }
        }
        return menu
    }

    /// Pops the menu up under the name and passes the picked file on.
    @MainActor
    final class Presenter: NSObject, ObservableObject {
        weak var anchor: NSView?
        private var pick: (String) -> Void = { _ in }

        func show(_ menu: NSMenu, pick: @escaping (String) -> Void) {
            guard let anchor else { return }
            self.pick = pick
            let below = anchor.isFlipped ? anchor.bounds.maxY + 6 : -6
            menu.popUp(positioning: nil, at: NSPoint(x: -12, y: below), in: anchor)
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
