# ![Hoot — See what changed.](.github/hoot-header.svg)

Hoot is a native Mac app for reviewing diffs, reading Markdown and annotating files. You can
copy your notes and paste them into any AI coding agent. It works with Git repositories,
folders and single files.

**[Download the latest release](https://github.com/bartTC/JustReview/releases/latest)** for
macOS 26 or later on Apple silicon.

## Features

### Open anything

Hoot can open Git repositories, folders and individual files from Finder, with
File → Open… (⌘O) or by dropping them onto the window or the Dock icon. You can also launch
it directly from the terminal with `hoot`.

### Unified diff

Inside a Git repository, Hoot shows you what changed: staged, unstaged and untracked files
in one sidebar. Added and removed lines share one column (⌘1), and the exact words you
edited are highlighted.

### All changes

You can also see every changed file in a single scrolling view (⇧⌘A). Scroll through code
and rendered Markdown in one pass and get through a review faster.

### Inline annotations

While you read, you can annotate any line or range of lines in Markdown, source code, diffs
and patches. Double-click a line, or click it and start typing. You can also add notes to
rendered Markdown blocks or entire files.

### AI coding agents

When you’re done, copy all your annotations together as Markdown (⇧⌘C) and paste them into
any AI coding agent as a single prompt. Each note carries its file path and line numbers:

```
## src/utils/permissions.ts:6 (+)
Should this check the role first?
```

Hoot refreshes the diff as the agent changes files. Notes follow lines that move and
disappear when the line’s text changes, so only the open points remain.

### Rendered Markdown diffs

Hoot highlights changes in Markdown too. You see the edits inside formatted paragraphs,
code blocks and checklists, without reading raw syntax. Unchanged sections fold away.
⇧⌘M switches between rendered Markdown and source.

### Side-by-side diff

If you prefer two columns, switch to side by side (⌘2). The original code sits on the
left, with the revised version aligned on the right.

### Git worktrees

Working in several worktrees? You can switch between them right from the toolbar, without
reopening a folder or typing `cd` in the terminal. Each checkout keeps its own annotations.

### History and blame

The History tab lists the commits, each with all its changed files in one view. Blame
(⌥⌘B) shows who last changed each line and links to that commit.

### Markdown reader

Hoot is also a Markdown reader. Open any file and you get tables, checklists, YAML front
matter and syntax-highlighted code blocks. The reading column scales with the font size,
or you can use the full window.

### Standalone patches

You don’t even need a repository. Open any `.diff` or `.patch` file and Hoot displays it
with the line numbers from the patch itself.

### Quick Look

You don’t even have to open Hoot. Select a Markdown or `.diff` file in Finder, press Space
and Quick Look shows the same preview, with your fonts and theme.

### Fonts and themes

Code and rendered Markdown each have their own font family, size and line height. Every
[Helix](https://docs.helix-editor.com/themes.html) theme is included. Pick one for Light
Mode and another for Dark Mode, or add your own.

## Install

Hoot requires macOS 26 or later on Apple silicon.

Download `Hoot-x.y.z.zip` from the
[latest release](https://github.com/bartTC/JustReview/releases/latest), unzip it and move
`Hoot.app` to Applications.

Choose **Hoot → Install Command Line Tool…** to install `hoot`:

    hoot                      # open the current directory
    hoot ~/code/project       # review a Git repository
    hoot docs/                # browse just this folder
    hoot README.md            # read a single file

### Build from source

You need the Command Line Tools for Xcode 26 or later.

    ./build.sh                # builds build/Hoot.app
    just build --quicklook    # same build, and registers the Quick Look extension

Neither command changes your default apps for Markdown or patch files.

## License

MIT, see [LICENSE](LICENSE). Bundled grammars and themes keep their own licenses, included
next to them.
