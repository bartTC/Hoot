import AppKit

// Reverting and stashing files: the only places where JustReview changes a repository. Both
// are asked for in the file list and confirmed first (see `RepoModel.confirmRevert`).

// MARK: - Git

extension Git {
    /// Runs a command that changes the repository, and throws what git said when it fails.
    @discardableResult
    private static func change(_ args: [String], in root: URL) throws -> Output {
        let result = try run(args, in: root, changing: true)
        guard result.status == 0 else {
            let said = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: said.isEmpty ? "git \(args[0]) failed." : said)
        }
        return result
    }

    /// What is at a path of the working tree, itself and not what a symbolic link there leads
    /// to; nil when nothing is.
    private static func kind(of path: String, in root: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path))?[.type]
            as? FileAttributeType
    }

    /// There is a last commit (not in a repository without commits).
    static func hasHead(in root: URL) -> Bool { base(in: root) == "HEAD" }

    /// The file isn't in the last commit: reverting it means it goes away.
    static func isNew(_ change: FileChange, hasHead: Bool) -> Bool {
        change.isUntracked || change.status == "A" || !hasHead
    }

    /// Takes files back to the last commit, in the index and in the working tree: changed and
    /// deleted files are as they were, a renamed file has its old name again. A file the last
    /// commit doesn't have is taken out of the index and moved to the Trash, so that it isn't
    /// lost for good.
    ///
    /// - Parameter trash: moves a file to the Trash.
    static func revert(_ changes: [FileChange], in root: URL,
                       trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let hasHead = hasHead(in: root)
        var restore: [String] = [], unstage: [String] = [], discard: [String] = []
        for change in changes where !change.isUnchanged {
            if change.isUntracked {
                discard.append(change.path)
            } else if isNew(change, hasHead: hasHead) {
                unstage.append(change.path)
                discard.append(change.path)
            } else if let old = change.oldPath {
                restore.append(old)
                unstage.append(change.path)
                discard.append(change.path)
            } else {
                restore.append(change.path)
            }
        }
        for path in restore { try checkRestorable(path, in: root) }
        if !restore.isEmpty {
            try change(["restore", "--source=HEAD", "--staged", "--worktree", "--"] + restore, in: root)
        }
        if !unstage.isEmpty {
            try change(["rm", "--cached", "-f", "-q", "--ignore-unmatch", "--"] + unstage, in: root)
        }
        var kept: [String] = []
        for path in discard where kind(of: path, in: root) != nil {
            // git lists a repository inside this one as one untracked entry, "folder/".
            if path.hasSuffix("/") {
                kept.append(path)
                continue
            }
            do {
                try trash(root.appendingPathComponent(path))
            } catch {
                throw GitError(message: "“\(path)” couldn’t be moved to the Trash: \(error.localizedDescription)")
            }
        }
        if !kept.isEmpty {
            let names = kept.map { "“\($0)”" }.joined(separator: ", ")
            throw GitError(message: kept.count == 1
                ? "\(names) is a repository of its own and was left as it is."
                : "\(names) are repositories of their own and were left as they are.")
        }
    }

    /// git writes a restored file over what is in its place without asking: a folder there is
    /// deleted with everything in it, also files git doesn't know. Such a file isn't restored.
    private static func checkRestorable(_ path: String, in root: URL) throws {
        let parts = path.split(separator: "/").map(String.init)
        for count in 1...max(parts.count, 1) {
            let prefix = parts.prefix(count).joined(separator: "/")
            guard let kind = kind(of: prefix, in: root) else { return } // nothing in the way
            if count == parts.count, kind == .typeDirectory {
                throw GitError(message: "“\(path)” is a folder now. Reverting the file would delete the folder "
                    + "and everything in it, so nothing was reverted.")
            }
            if count < parts.count, kind != .typeDirectory {
                throw GitError(message: "“\(prefix)” is in the place of the folder of “\(path)”. Reverting the "
                    + "file would delete it, so nothing was reverted.")
            }
        }
    }

    /// Takes the files' changes out of the working tree and keeps them in a stash, untracked
    /// files too (`git stash push --include-untracked`, for these files only).
    ///
    /// - Parameter message: the stash's description; empty for git's own ("WIP on main: …").
    static func stash(_ changes: [FileChange], message: String, in root: URL) throws {
        let changes = changes.filter { !$0.isUnchanged }
        guard !changes.isEmpty else { return }
        // Taken out of the index but kept on disk (`git rm --cached`), or a folder in the file's
        // place: git's stash of that can't be read back.
        if let stuck = changes.first(where: { $0.status == "D" && kind(of: $0.path, in: root) != nil }) {
            throw GitError(message: "“\(stuck.path)” is deleted for git but still there on disk. git can’t stash "
                + "that, so nothing was stashed.")
        }
        // A path that is neither in the index nor on disk (a staged deletion, the old name of a
        // staged rename): git saves the stash and then fails to take the changes out of the
        // working tree. Back in the index, as a file deleted on disk only, it is stashed like
        // any other; a stash applied comes back unstaged anyway.
        let gone = changes.compactMap { $0.status == "D" ? $0.path : $0.oldPath }
        if !gone.isEmpty {
            let listed = try change(["ls-files", "--cached", "-z", "--"] + gone, in: root)
            let inIndex = Set(listed.text.split(separator: "\0").map(String.init))
            let staged = gone.filter { !inIndex.contains($0) }
            if !staged.isEmpty { try change(["restore", "--staged", "--"] + staged, in: root) }
        }
        let paths = changes.flatMap { [$0.oldPath, $0.path].compactMap { $0 } }
        try change(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["-m", message])
            + ["--"] + paths, in: root)
    }
}

// MARK: - Asking first

extension RepoModel {
    /// The changes among these files, in the order of the list.
    private func changes(among paths: [String]) -> [FileChange] {
        let wanted = Set(paths)
        return changes.filter { wanted.contains($0.path) }
    }

    /// “Views.swift” for one file, "3 files" for several.
    private static func naming(_ files: [FileChange]) -> String {
        files.count == 1 ? "“\(files[0].fileName)”" : "\(files.count) files"
    }

    /// The files' paths, one per line; of many the first ones and how many more there are.
    private static func listing(_ files: [FileChange]) -> String {
        let shown = files.count > 12 ? 10 : files.count
        var lines = files.prefix(shown).map(\.path)
        if files.count > shown { lines.append("and \(files.count - shown) more") }
        return lines.joined(separator: "\n")
    }

    /// Asks, then takes the changed files among `paths` back to the last commit (file list:
    /// Revert Changes…). See `Git.revert`.
    func confirmRevert(_ paths: [String]) {
        guard let root else { return }
        let files = changes(among: paths)
        guard !files.isEmpty else { return }
        saveEditing()
        let hasHead = Git.hasHead(in: root)
        let new = files.filter { Git.isNew($0, hasHead: hasHead) }.count
        var explanation: [String] = []
        if files.count == 1 {
            explanation.append(new == 1 ? "The file is new, so it is moved to the Trash."
                                        : "The file goes back to the last commit. This can’t be undone.")
        } else {
            if new < files.count {
                explanation.append(new == 0 ? "The files go back to the last commit. This can’t be undone."
                    : "Changed and deleted files go back to the last commit. This can’t be undone.")
            }
            if new > 0 {
                explanation.append(new == files.count ? "The files are new, so they are moved to the Trash."
                                                      : "New files are moved to the Trash.")
            }
        }
        let alert = NSAlert()
        alert.messageText = "Revert the changes in \(Self.naming(files))?"
        alert.informativeText = Self.listing(files) + "\n\n" + explanation.joined(separator: " ")
        alert.alertStyle = .warning
        let revert = alert.addButton(withTitle: "Revert")
        revert.hasDestructiveAction = true
        revert.keyEquivalent = "" // not on Return: the changes are gone for good
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change { try Git.revert(files, in: root) }
    }

    /// Asks, then stashes the changed files among `paths` (file list: Stash Changes…). See
    /// `Git.stash`.
    func confirmStash(_ paths: [String]) {
        guard let root else { return }
        let files = changes(among: paths)
        guard !files.isEmpty else { return }
        saveEditing()
        let alert = NSAlert()
        alert.messageText = "Stash the changes in \(Self.naming(files))?"
        alert.informativeText = Self.listing(files) + "\n\n"
            + (files.count == 1 ? "Its changes are" : "Their changes are")
            + " taken out of the working tree and kept in a stash. “git stash pop” brings them back."
        let message = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        message.placeholderString = "Message (optional)"
        message.setAccessibilityLabel("Stash message")
        alert.accessoryView = message
        alert.window.initialFirstResponder = message
        alert.addButton(withTitle: "Stash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = message.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        change { try Git.stash(files, message: text, in: root) }
    }

    /// Runs a change of the repository off the main thread, says what went wrong, and shows
    /// the repository as it is afterwards.
    private func change(_ action: @escaping @Sendable () throws -> Void) {
        Task {
            do {
                try await Task.detached(operation: action).value
            } catch {
                self.error = error.localizedDescription
            }
            await refresh()
        }
    }
}
