# Changelog

All notable changes to Hoot. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- In History, click a file’s name above its diff to jump to another file in the
  same commit, even with the sidebar hidden. The menu groups files by folder.
- Turn on **Never show line numbers in rendered Markdown** in **Settings → Fonts →
  Markdown** to hide line numbers in Hoot and Quick Look while keeping them
  available in source views.

### Changed

- Files stay expanded in Changes and History. Clicking an empty part of a file
  header no longer hides the diff.

## [2.1.0] - 2027-01-01

Hoot can follow the active tab in Rex. Keep the two windows side by side and the
diff follows you as you switch between local projects and worktrees.

### Added

- Choose **Connect to Rex** in the start window or click the dinosaur next to the
  worktree menu. Switching tabs in Rex opens the corresponding local Git repository
  in the same Hoot window and leaves keyboard focus in the terminal. Click the
  dinosaur again to disconnect. These controls appear only when Rex is installed.
- When a Rex tab shows both the main checkout and one linked worktree of the same
  repository, Hoot prefers the linked worktree. Pick a worktree manually to remember
  it for that tab until you disconnect.
- Syntax highlighting for XML, GPX, TCX, KML, SVG, XML property lists, XSD, XSL,
  XSLT and XHTML. Hoot chooses the grammar by file extension.
- A file’s name above its changes is a menu of the changed files, grouped by folder. Pick
  one to go to it, also with the sidebar hidden. In a plain folder it lists the files the
  sidebar shows.

### Changed

- When switching worktrees, Hoot keeps the current view visible until the next one
  is ready. A thin blue line below the repository name appears for longer switches.
- Show All Changes and History draw visible rows with Core Text and reuse file
  layouts to keep scrolling smooth in large diffs.
- A window can be as narrow as 420 points instead of 800, to stand beside another app in full
  screen. The toolbar’s buttons move into its overflow menu as the window narrows: first
  those at the right, then back and forward, then the title. The sidebar’s buttons stay.
- With that menu, a double-click on a file’s name no longer annotates the file. The speech
  bubble next to it still does.
- The sidebar’s toolbar buttons follow the window buttons directly. They used to sit at the
  right edge of the sidebar.

### Fixed

- In a standalone file, clicking Annotate File a second time saves the note and
  closes the editor without reopening it.
- Annotating a visible Markdown block keeps the surrounding diff context in place.
- In light mode, a file’s name in the sidebar no longer stays white after another file is
  selected. It did when the list had changed while the file was selected.
- In a full-screen window, the sidebar’s toolbar buttons start at the left edge of the
  window. They used to leave a gap where the window buttons are otherwise.
- Opening a file, folder or repository in an empty window that is in full screen shows the
  toolbar. It used to stay empty until the window left full screen.

## [2.0.0] - 2026-12-30

JustReview is now Hoot. This release adds standalone files and folders, Finder previews
and a Markdown reader. It requires macOS 26 or later on Apple silicon.

### Added

- Show or hide the sidebar in any document window with the toolbar button or ⌃⌘S.
  Files start with it hidden. Show it to browse the file’s folder.
  Folders and Git repositories start with the sidebar visible.
- Open a `.diff` or `.patch` file to see the same highlighted changes as in Quick Look.
  Annotations refer to line numbers in the patch itself.
- Show or hide the entire Annotations bar with the toolbar button or ⌥⌘A.
  When the bar is hidden, the button shows the number of annotations in this window.
  Edit → Copy All Annotations (⇧⌘C) also works when the bar is hidden.
- File and folder windows include the Annotations bar. In a separate file window,
  the list, Copy and Clear All apply only to the current file.
- Switch between a centered reading column and full-width Markdown in the toolbar or with
  View → Full-Width Markdown. The column scales with the font size. Adjust its width in
  Settings → Fonts → Markdown. Quick Look follows the same settings.
- Render YAML front matter as properties in Markdown and Quick Look, with
  tags, checkboxes and inline formatting. Edited front matter keeps its line-by-line diff.
- Press Space in Finder to preview rendered Markdown (`.md`, `.markdown`) and highlighted
  patches (`.diff`, `.patch`) with Hoot’s fonts and line number setting.
- View → Show Line Numbers toggles line numbers in all windows, including rendered Markdown.
  Hoot remembers the choice when you reopen the app.
- Open a file or folder with ⌘O, Finder, drag and drop or `hoot`. A file opens in its own
  window without a sidebar, showing the whole document even when it has uncommitted changes.
  A folder shows a file tree. Only a Git repository’s root shows Changes, Files and History.
  Search, annotations and live updates work in all three views.

### Changed

- Settings → Annotations now has one optional copy prefix for all windows.
- Hoot stores annotations locally in SwiftData and generates Markdown when you copy.
  This replaces the per-project JSON and Markdown files. Existing files are left untouched
  and aren't imported. Above 100 MB, Hoot clears the oldest annotations from closed items
  unused for over a year until 80 MB remain or no more items qualify.
- Click folded Markdown to open it like folded paper. Longer passages take a little
  longer to unfold, up to 0.54 seconds. With Reduce Motion enabled or when opening
  all folds with ⇧-click, the text appears immediately.
- Settings → Fonts now has separate File List, Diff and Markdown tabs to fit smaller
  screens. Restore Defaults applies only to the selected tab.
- Rendered Markdown in Hoot and Quick Look uses softer text and links, a little more line
  spacing by default and more space above section headings.
- Hoot no longer saves or restores window size and position for each repository or folder.
- Xcode Light and Xcode Dark now show syntax keywords in bold.
- Large diffs render faster by sharing formatted lines between the unified and split views.
- Renamed the app to Hoot and its command line tool to `hoot`.
- Hoot and its Quick Look extension now require macOS 26 or later on Apple Silicon.
  Windows use the native glass toolbar and sidebar.
- A night owl with a red minus and a green plus for eyes replaces the three stars on the app icon.

### Fixed

- Keep the annotation editor’s keyboard hints clear of the scrollbar when line wrapping is off.
- The scrollbar stays steadier when scrolling between code and rendered Markdown in
  Show All Changes and in commit history.
- A failed Git read no longer clears line annotations.
- Diffs with Windows line endings keep the correct line numbers and highlights.
- Opening a file with the same name in another folder now refreshes the preview.
- Switching between light and dark mode updates diff highlights even when both use the same theme.
- Opening the sidebar no longer adds empty space to the right of unwrapped code and diffs.
- Drop files, folders and Git repositories anywhere in the start window.
- Leave space below the last line of Markdown, code and diffs, even without a trailing newline.
- Keep the horizontal scrollbar available for long lines and the column guide visible in wide windows.
- Let the inline annotation editor fill the visible width of the document.
- The start screen always shows Open Recent next to Open, including when the list is empty.
- Code views no longer scroll sideways just to accommodate the vertical scrollbar.
- Scrolling a standalone document no longer draws sharp text over the toolbar title.
- The View menu now has a single separator below Refresh.

## [1.7.0] - 2026-12-29

### Added

- Find (Edit → Find → Find…, ⌘F): a find bar above the diff looks for text in what the diff
  area shows: the file, all changes on one page, or a commit, also in rendered Markdown.
  Every match is highlighted, and the bar says how many there are. Return or ⌘G goes to the
  next match, ⇧Return or ⇧⌘G to the previous one; after the last one comes the first one
  again. Upper and lower case are the same. Side by side, an unchanged line counts once. Esc
  or Done closes the bar.
- Rendered Markdown folds unchanged text away. In a changed file, the changed blocks are
  shown with a few unchanged blocks around them, and a row stands for the text in between:
  it says how many lines that is and which section comes after it ("148 unchanged lines ·
  Installation"). A click on the row unfolds the text, a ⇧-click all folded text of the
  file. View → Context Lines sets how many blocks stay around each change; Whole File shows
  the whole document, as before. A block with an annotation is never folded away, and Find
  (⌘F) looks through folded text too and unfolds the text of the match it goes to.
- A double-click on a file in the Changes or the Files list opens it in its default app, like
  File → Open File in Default App (⌥⌘O).
- Stash Changes… and Revert Changes… in the file list's context menu, for the file clicked or
  for all marked files: ⌘-click and ⇧-click mark more files along with the one shown. A stash
  keeps the files' changes (`git stash pop` brings them back) and can have a message. A
  revert takes the files back to the last commit: changed and deleted files are as they
  were, a renamed file has its old name again, and a new file is moved to the Trash. Both
  ask first. These are the first commands with which JustReview changes a repository.

### Changed

- ⌥-click, not ⌘-click, opens a file's diff in its own window: ⌘-click marks files, as in
  any list. Open in New Window in the context menu is as before.

## [1.6.0] - 2026-12-29

### Added

- Markdown files are shown rendered instead of as source: headings, lists, task lists,
  definition lists (a term, then lines starting with ": "), tables, code blocks, quotes, and
  pictures from the repository. In a changed file the changed blocks are tinted green, each
  with its old version in red above it (side by side: to the left of it) and the part that
  changed highlighted. A block is annotated like a line (double-click, or click and type;
  drag to mark several), and the annotation is on the block's source lines
  (`README.md:3-5`), so it is the same annotation in the source. View → Render Markdown
  (⇧⌘M) or the toolbar button switches between rendered and source wherever a Markdown file
  is shown: alone, on the page of all changes and in a commit. A rendered file is always the
  whole file. Settings → Fonts has the font, size and line height of the rendered text
  (headings are a multiple of the size); code is set in the diff font.
- Column guide: a vertical hairline in the diff after 80 characters. Settings → General sets
  the column; 0 turns it off.

### Changed

- Switch Worktree lists the main worktree and the linked worktrees under headers of their own,
  so a worktree folder named like a branch no longer reads as a branch. Each worktree's path
  shows when the pointer rests on it.

### Fixed

- A file removed from the index but kept on disk (`git rm --cached`) is listed once, as
  deleted, instead of twice (deleted and untracked).

## [1.5.0] - 2026-11-27

### Added

- New Window (File menu, ⌘N) opens a new window without a repository.

### Changed

- Closing the last window no longer quits the app. It keeps running, and a click on its Dock
  icon opens a new window.

## [1.4.0] - 2026-11-19

### Added

- Open Recent (File menu): the repositories opened recently, newest first, to open one again
  with one click. They are also in the Dock icon's menu and in a window without a repository.
- Switch Worktree: a button above the file list (and File → Switch Worktree) lists the
  repository's git worktrees with their branches. Picking one shows
  it in the same window; a worktree that already has a window gets that window brought to the
  front. Each worktree keeps its own annotations.

### Changed

- The Changes and the Files tab are independent of each other: each keeps its own selected
  file, its scroll position and its folded folders, and nothing carries over when switching
  between them. The Files tab starts with no file selected. An annotation on a file without
  changes is shown on the Files tab.
- Changes tab: when the shown file stops being a change (reverted or committed), the first
  change is shown instead, so the shown file is always the selected one in the list.
- Images are shown in the History tab and with Show All Changes too, the version before and
  after the change next to each other, instead of "Binary file, not shown."

### Fixed

- File list: after switching between Changes and Files, or when files changed, a row of the
  list shown before could stay drawn over another one (two names on top of each other, a
  second row highlighted in gray). The list is now a native macOS outline view.
- With Wrap Lines off, picking a file while Show All Changes is on, or an annotation in the
  annotations pane, no longer scrolls the diff sideways.
- A window whose remembered position lies partly off screen, e.g. after taking the laptop off
  an external display, is moved back onto the screen when it opens, and made smaller if it
  doesn't fit.
- An app built from source with `just build` shows the version of the latest release in the
  About window, instead of 0.0.0.

## [1.3.0] - 2026-11-14

### Added

- Show All Changes (⇧⌘A, View menu or the toolbar): the Changes tab shows the changes of every
  file on one page, one after another, instead of one file at a time. For an overview of a
  small change that touches several files. Lines and files are annotated as usual; picking a
  file in the list scrolls to it, a click on a file's header folds it away, and ⌥⌘↓/↑ step
  through the changes from file to file. Show Blame works there too. Off by default. A change
  of more than 100 files or 20,000 diff lines is shown one file at a time, with a note saying
  so.

### Fixed

- The app icon is no longer shown smaller on a light tile in the Dock and Finder on macOS 26
  and later.

## [1.2.0] - 2026-11-14

### Added

- Back and Forward (⌘[ / ⌘], or the arrows in the toolbar) step through the files and commits
  you looked at, so after clicking a name in the blame column you can return to the file.
- Hovering a name in the blame column highlights every line from that commit.
- Instructions for copied annotations (Settings → Annotations), one text per repository: put
  in front of the annotations when you copy them, e.g. "Below are my changes. Apply them and
  commit automatically."
- Annotations are kept in files, one folder per repository in
  ~/Library/Application Support/JustReview/repositories (shown in Settings → Annotations), for
  your own workflows: annotations.md is what Copy puts on the clipboard, annotations.json the
  annotations themselves, with a copy of the instructions. Changes to the annotations in
  annotations.json show up in the app; deleting it clears them. Annotations kept in the app's preferences by earlier versions move there.
- Swipe between pages on the trackpad, or a mouse's back and forward buttons, go back and
  forward too.

### Changed

- Annotations are written in an editor that opens right under the line instead of a popover.
  Return or a click anywhere else saves it (so: click a line, type, click the next line,
  type…), Esc cancels; ⇧Return starts a new line, and the text box grows as you write. The
  text is kept while you scroll away, and saved when you show another file. The keys are
  spelled out next to the buttons, and Save is off until there is something to save.
- Typing with lines marked starts an annotation on them; no need to double-click.

### Fixed

- With Context Lines set above 3, an annotation on an unchanged line far from any change was
  dropped the next time the files changed.
- An annotation being written follows its line when the code above it changes meanwhile,
  instead of ending up on whatever line has its number by then. When the line itself is
  rewritten, the editor stays open on it with what you typed.
- A note deleted in another window while its editor was open is no longer brought back by
  closing the editor.
- VoiceOver names the annotation editor, the notes under the lines and their delete buttons.

## [1.1.0] - 2026-11-13

### Added

- History tab: lists the commits; picking one shows its message and the changes of every file
  it touched, one after another (read-only, no annotations). Click a file's header to fold it.
- Show Blame (⌥⌘B): who last changed each line and when, in a column next to the line
  numbers, for every line that was already committed. Click a name to see its commit on the
  History tab.
- Context Lines (View menu): 3, 5, 10 or 25 unchanged lines around each change, or the
  whole file with the changes in it.

### Changed

- Sections of a diff are set apart by a gap and a quieter band showing the enclosing
  function, instead of git's raw "@@" line.
- The sidebar has three tabs: Changes, Files and History (⌃⌘1/2/3). The Files tab replaces the
  Show All Files toggle (⇧⌘A).

### Fixed

- Switching between changed and all files could leave an old row drawn over another one in
  the file list.
- A selected unchanged file's name stays readable (white) instead of dimmed grey on the
  selection color.

## [1.0.0] - 2026-11-12

The first release.

### Added

- Review everything that changed against HEAD: staged, unstaged and untracked files in a tree,
  with stacked or side-by-side diffs, changed words highlighted and optional line wrapping.
- Show All Files (⇧⌘A) lists unchanged files too, so any file can be read and annotated.
- Image previews for changed images, old and new side by side, with pixel and file size.
- Annotations for your LLM: double-click a line or a file name to leave a note, or drag across
  several lines and leave one note for the range. Copy all notes as Markdown (⇧⌘C).
- Notes follow lines that move, and are dropped once their line changes.
- Marked lines copy without line numbers (⌘C).
- Syntax highlighting with Tree-sitter for Python, JavaScript, TypeScript, JSON, CSS, HTML,
  Bash, Go, Rust, Swift, YAML, Markdown and TOML.
- Every Helix theme, with separate picks for light and dark mode, and your own themes.
- Live updates as files change on disk.
- Keyboard navigation: ⌥⌘↓/↑ between changes across files, ⌥⌘→/← between files.
- One window per repository; ⌘-click opens a file's diff in its own window.
- Open files in their default app or another app, or reveal them in Finder.
- `jrev` command line tool to open a repository from the terminal.
- Settings for fonts, line height, tab width, themes and app appearance.
- Signed with a Developer ID and notarized by Apple.

[Unreleased]: https://github.com/bartTC/Hoot/compare/v2.1.0...HEAD
[2.1.0]: https://github.com/bartTC/Hoot/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/bartTC/Hoot/compare/v1.7.0...v2.0.0
[1.7.0]: https://github.com/bartTC/Hoot/compare/v1.6.0...v1.7.0
[1.6.0]: https://github.com/bartTC/Hoot/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/bartTC/Hoot/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/bartTC/Hoot/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/bartTC/Hoot/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/bartTC/Hoot/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/bartTC/Hoot/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/bartTC/Hoot/releases/tag/v1.0.0
