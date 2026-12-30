![Hoot — See what changed.](.github/hoot-header.svg)

Hoot is a native Mac app for reviewing diffs, reading Markdown and annotating files. You can
copy your notes and paste them into any AI coding agent. It works with Git repositories,
folders and single files.

**[Features and screenshots](https://barttc.github.io/Hoot/)** ·
**[Download the latest release](https://github.com/bartTC/Hoot/releases/latest)**

## Install

Hoot requires macOS 26 or later on Apple silicon.

Download `Hoot-x.y.z.zip` from the
[latest release](https://github.com/bartTC/Hoot/releases/latest), unzip it and move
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
