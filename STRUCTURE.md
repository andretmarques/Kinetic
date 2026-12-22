# Repository structure

Kinetic's catalog follows the Interpretable Context Methodology (ICM), described in [Folder Structure as Agent Architecture](https://arxiv.org/abs/2603.16021). In ICM, folders and short Markdown files tell a person or a coding agent where things are and which file to read next. These are the parts of the method this repository uses.

## Entry file

- [CLAUDE.md](CLAUDE.md) is the entry file. It says what the project is, where each part lives, how to build and release, and where status is kept.
- [AGENTS.md](AGENTS.md) holds one line that points to it, for tools that look for that name.
- The entry file loads into every agent session, so it stays at 2,000 words or fewer. Move longer explanations into their own file and link it.
- It names every top-level folder that git tracks, except those starting with a dot. A change that adds, renames or removes one updates the table in the same pull request.

## Folders

- Each folder does one job, stated in the entry file's table.
- New code goes in the source folder whose job it fits. The table says which layer may do system I/O.
- Add a folder when there is something to put in it.

## Facts and links

- Each fact has one home. Link to it from anywhere else that needs it.
- Files describe the current state. Git holds the history, and `ReleaseNotes/` holds what each version shipped.
- Links between files are relative and must resolve. Use standard Markdown links, because GitHub does not render wikilinks in repository files.

## Status

The `## Status` section of the entry file says where to find shipped versions. Its `Next:` line links the next piece of planned work, or reads `Next: none`.

## Check a change

Open `CLAUDE.md` as if you had never seen the project. With that file and at most two more, you should be able to say what Kinetic is, where your change belongs and what comes next. If you cannot, move or split files until you can.
