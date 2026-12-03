# mini-files

A port of [mini.files](https://github.com/nvim-mini/mini.files) to Helix's Steel plugin system, set up like
`lua/plugins/minifiles.lua` in the Neovim config: focused column 30 wide, other columns 15, preview 80, `jk` closes.

```scheme
;; init.scm
(require "plugins/mini-files/mini-files.scm")
```

| Command | Key | What it does |
| --- | --- | --- |
| `:mini-files-open [path]` | `<space>e` | Open at the current file (cursor on it), or `path` |
| `:mini-files-open-root` | `<space>E` | Open at the workspace root |
| `:mini-files-close` | | Close (asks first when there are unsynchronized edits) |

Reopening a directory brings back the last branch that showed it, like `MiniFiles.open(path, true)`.

## Keys

Press `g?` in the explorer for this list.

| Action | Keys |
| --- | --- |
| Close | `q`, `Esc`, `jk` |
| Go in / go in plus | `l` / `L`, `Enter` (on a file: open it; plus also closes) |
| Go out / go out plus | `h` / `H` |
| Bookmarks | `m<char>` sets, `'<char>` jumps, `''` jumps back |
| Reset, reveal cwd | `Backspace`, `@` |
| Synchronize | `=` |
| Trim left / right | `<` / `>` |
| Toggle dotfiles, set cwd | `g.`, `gc` (from LazyVim's mini-files extra) |
| Open in split | `Ctrl-w s` / `Ctrl-w v`, uppercase also closes |
| Move | `j` `k`, `gg` `G`, `Ctrl-d` `Ctrl-u` |
| Edit a name | `i` `a` `I` `A`, `cc` `S` (replace) |
| New entry | `o` `O`; end the name with `/` for a directory, `a/b.txt` creates `a` too |
| Delete, yank | `dd`, `yy`, or `V`, move, then `d` / `y` |
| Paste | `p` `P` |
| Undo | `u` |

In insert mode: `Esc` finishes, `Enter` finishes and starts a new entry below, plus `Backspace`, `Delete`,
`Ctrl-w`, `Ctrl-u`, `Ctrl-a` / `Home`, `Ctrl-e` / `End` and the arrows.

## Editing the file system

Edits stay in the explorer until `=`, which lists the actions and asks for `y` / `n`. The rules are mini.files':

- A changed name is a rename.
- A line without a source (from `o` / `O`) is a create.
- A missing line is a delete. Deletes are permanent (`permanent_delete = true`, the mini.files default).
- A line pasted into another directory is a move when it was cut (`dd`) from its own directory, and a copy when it
  is still there (`yy`).
- Nothing is overwritten: an action whose target exists is skipped with an error.

A column with unsynchronized edits has a yellow border.

## Differences from mini.files

- The explorer is a Helix overlay drawn by the plugin, not real buffers. Editing uses the vim-style keys above,
  not Helix's selection model, and there are no counts, text objects or multi-cursor edits.
- File previews are plain text, without syntax highlighting.
- Open buffers aren't renamed when their file is moved or renamed. Reopen them from the new path.
- No LSP file-operation hooks (`willRename` and friends) and no trash.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` (paths, layout, action computation) with the `steel` CLI.
