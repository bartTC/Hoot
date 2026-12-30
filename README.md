# Hoot

A macOS app for reviewing Git changes, reading Markdown and annotating files for the LLM of
your choice.

**[Download the latest release](https://github.com/bartTC/JustReview/releases/latest)** for
macOS 26 or later on Apple Silicon.

![Hoot, a diff with an annotation and the annotation editor open under a line](docs/screenshot-editor.png)

<table>
  <tr>
    <td align="center"><a href="docs/screenshot-code-stacked.png"><img src="docs/screenshot-code-stacked.png" width="130" alt="The changes of a Python test file, stacked, with an annotation under a line"></a><br><sub>Code, stacked</sub></td>
    <td align="center"><a href="docs/screenshot-code-split.png"><img src="docs/screenshot-code-split.png" width="130" alt="The same changes side by side"></a><br><sub>Code, side by side</sub></td>
    <td align="center"><a href="docs/screenshot-markdown-stacked.png"><img src="docs/screenshot-markdown-stacked.png" width="130" alt="A changed Markdown file, rendered: the old text in red above the new text in green, unchanged text folded away"></a><br><sub>Markdown, stacked</sub></td>
    <td align="center"><a href="docs/screenshot-markdown-split.png"><img src="docs/screenshot-markdown-split.png" width="130" alt="The same Markdown changes side by side, the old version on the left"></a><br><sub>Markdown, side by side</sub></td>
    <td align="center"><a href="docs/screenshot-markdown-preview.png"><img src="docs/screenshot-markdown-preview.png" width="130" alt="An unchanged Markdown file, rendered whole, with a table, a code block and a list"></a><br><sub>Markdown preview</sub></td>
  </tr>
</table>

## Opening files and folders

Choose File → Open… (⌘O), drop an item onto the window or Dock icon, or use `hoot`.
Use the toolbar’s sidebar button or press ⌃⌘S to show or hide the entire sidebar in any
document window. Each window has its own setting.

- **File** — start with the sidebar hidden. Show it to browse the current file’s folder.
  Files opened this way show the whole document, including files with
  uncommitted changes. Use ⇧⌘M to switch between rendered Markdown and source. With syntax
  highlighting enabled, `.diff` and `.patch` files show additions, deletions and changes
  within lines. Line numbers and annotations refer to the patch file itself.
- **Folder** — browse the file tree. Opening a subfolder such as `docs/` shows only that folder.
  Subfolders load as you expand them. Hidden items, packages and symbolic links are skipped.
- **Git repository root** — review changes with the Changes, Files and History tabs. Use
  ⌥-click in the sidebar to see a file’s diff in a separate window.

Search, annotations and live updates work in all three views. Annotations belong to the item
you opened. A directly opened file keeps its own notes, separate from reviews of its parent
folder or repository. A window opened with ⌥-click shares the sidebar’s notes.
Use the toolbar button or ⌥⌘A to show or hide the Annotations bar below the document.
When the bar is hidden, the button shows the number of annotations in the list.
Click a note to jump to it. Edit → Copy All Annotations (⇧⌘C) also works with the bar hidden.
In a separate file window the list, Copy and Clear All apply only to that file.

## Quick Look

Select a file in Finder and press Space. Hoot renders Markdown (`.md`, `.markdown`)
and shows unified diffs (`.diff`, `.patch`) with additions, deletions and changes within
lines highlighted. The preview uses your Hoot fonts, line spacing, bundled theme and
line number setting, even when the app is closed.

Quick Look reads only the selected document. Images in Markdown appear as their alt text or
path. For files over 400 KB, the preview shows the first 400 KB as plain text.

## Features

- **Everything that changed:** staged, unstaged and untracked files, shown as a tree.
- **Stash or revert files:** mark one or more files in the list (⌘-click, ⇧-click) and
  right-click them. Stash Changes… keeps their changes in a git stash, Revert Changes… takes
  the files back to the last commit; a new file is moved to the Trash. Both ask first.
- **Stacked or side-by-side diffs** with changed words highlighted and optional line wrapping,
  just the changed parts or the whole file.
- **All changes on one page:** Show All Changes (⇧⌘A) lists every file's changes one after
  another, for an overview of a small change that touches several files.
- **Markdown width** — choose View → Full-Width Markdown or click the horizontal arrows in
  the toolbar while reading a Markdown file. Turn it off to return to the centered reading
  column. Its maximum width is 40 times the Markdown font size by default (520 pt at 13 pt).
  Adjust the multiplier from 30 to 60 in Settings → Fonts → Markdown → Reading width.
  Quick Look uses the same settings. Markdown source stays left-aligned.
- **Markdown properties** — Hoot and Quick Look display YAML front matter above the text.
  Text values support inline Markdown. Lists appear as chips and booleans as read-only
  checkboxes. Changed front matter and unsupported YAML stay visible as source.
- **Rendered Markdown:** Markdown files are shown rendered, with headings, lists, definition
  lists, tables, code blocks and pictures, or as source (⇧⌘M switches). In a changed file the
  changed blocks are tinted green, each with its old version in red above it, or to the left
  of it side by side. Unchanged text far from every change is folded away, so a small change
  in a long document is found at once; a click on the row that stands for it unfolds it (⇧-click: all of the file's), and
  View → Context Lines sets how much stays around a change (Whole File: the whole document).
  Blocks are annotated like lines: the annotation is on the block's source
  lines (`README.md:3-5`). The text has its own font, size and line height in
  Settings → Fonts → Markdown.
- **Line numbers** are on by default. View → Show Line Numbers toggles them in all windows.
  The choice persists across launches.
- **Find:** ⌘F looks for text in what the diff shows (a file, all changes on one page, a
  commit, also rendered Markdown) and highlights every match; ⌘G and ⇧⌘G go to the next and
  the previous one.
- **Annotations for your LLM:** double-click any line, or a file's name, to add an annotation —
  or click a line and just start typing. It's written right under the line; Return or a
  click anywhere else saves it, Esc cancels.
  Drag across several lines to mark them: typing or a double-click adds one annotation for all of them
  (`path:12-18`), ⌘C copies their code without line numbers.
  Copy all annotations as Markdown with one click (or ⇧⌘C) and paste them into the LLM of your choice:

  ```
  ## src/utils/permissions.ts:6 (+)
  Should this check the role first?
  ```

  The LLM's changes show up automatically. When it changes an annotated line, that annotation is
  dropped, so only the open points remain. Instructions you set for the repository (Settings →
  Annotations) are copied in front of the annotations, e.g. "Apply them and commit
  automatically."
- **Annotations on disk, for your own workflows:** each repository's annotations are kept in
  `~/Library/Application Support/Hoot/repositories/<name>-<hash>/` (Settings → Annotations
  shows the folder). `annotations.md` is what Copy puts on the clipboard, rewritten whenever the
  annotations change, so a script can watch it and hand it to your LLM. `annotations.json` holds
  the annotations themselves, plus a copy of the instructions: changes to the annotations show
  up in the app, and deleting the file clears them.
- **History:** browse the commits and read each one's changes, every file in one view.
- **Open Recent** on the start screen reopens files, folders and repositories. The same items
  appear in the File menu and the Dock icon's menu.
- **Worktrees:** in a repository with several git worktrees, switch between them with one
  click, in the same window.
- **Blame:** who last changed each line and when; click a name to see that commit.
- **Syntax highlighting** for Python, JavaScript, TypeScript, JSON, CSS, HTML, Bash, Go, Rust,
  Swift, YAML, Markdown and TOML.
- **Themes:** every [Helix](https://docs.helix-editor.com/themes.html) theme is included. Pick
  one for light mode and one for dark mode, or add your own.
- **Live:** the view updates as files change on disk.
- **Native macOS:** one window per repository, open any file's diff in its own window, light
  and dark mode.

## Install

Requires macOS 26 or later on Apple Silicon.

Download `Hoot-x.y.z.zip` from the
[latest release](https://github.com/bartTC/JustReview/releases/latest), unzip it and move
`Hoot.app` to Applications. Or build it yourself with the Command Line Tools for Xcode 26 or later.

    ./build.sh                # builds build/Hoot.app

With `just`, use `just build` for the same local build or `just build --quicklook` to
also register its Quick Look extension with Finder. Neither command changes your
default apps for Markdown or patch files.

Choose **Hoot → Install Command Line Tool…** to install `hoot`.

    hoot                      # open the current directory
    hoot ~/code/project       # review a Git repository
    hoot docs/                # browse just this folder
    hoot README.md            # read a single file

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌥⌘↓ / ⌥⌘↑ | Next / previous change (continues into the next file) |
| ⌥⌘→ / ⌥⌘← | Next / previous file |
| ⌘1 / ⌘2 | Stacked / side by side |
| ⇧⌘A | Show all changes on one page |
| ⇧⌘M | Render Markdown files, or show their source |
| ⌥Z | Wrap lines |
| ⌘F | Find in the diff shown (Esc closes the find bar) |
| ⌘G / ⇧⌘G | Next / previous match (in the find field: Return / ⇧Return) |
| ⌥⌘B | Show blame |
| ⌃⌘1 / ⌃⌘2 / ⌃⌘3 | Changes / all files / history |
| ⌥-click | Open a file's diff in its own window |
| ⌘-click / ⇧-click in the file list | Mark more files, to stash or revert their changes together (right-click) |
| ⌥⌘A | Show or hide annotations |
| ⌘C | Copy the marked lines' code, or else the annotations as Markdown |
| ⇧⌘C | Copy all annotations as Markdown, even with the bar hidden |
| Return | Save the annotation being written (⇧Return for a new line) |
| Esc | Cancel the annotation being written, or unmark lines |
| ⌘R | Clear annotations |
| ⌘N | New empty window |
| ⌘O | Open a file, folder or Git repository |
| ⌥⌘O, or double-click in the file list | Open the file in its default app |

## License

MIT, see [LICENSE](LICENSE). Bundled grammars and themes keep their own licenses, included next
to them.
