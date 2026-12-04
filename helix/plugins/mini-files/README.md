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
| Search | `/` forward, `?` backward, `n` / `N` next / previous |

In insert mode: `Esc` finishes, `Enter` finishes and starts a new entry below, plus `Backspace`, `Delete`,
`Ctrl-w`, `Ctrl-u`, `Ctrl-a` / `Home`, `Ctrl-e` / `End` and the arrows.

## Search

`/` and `?` search the names in the focused column, moving the cursor as you type and wrapping around the ends.
`Enter` keeps the pattern, `Esc` goes back to where you started, and `n` / `N` repeat it. Matching is smart case
(case-insensitive unless the pattern has an uppercase letter), on plain text rather than a regex. Matches stay
highlighted until the explorer closes.

## Previews

- Text files are highlighted with the theme and the language's tree-sitter grammar, through Helix's own Markdown
  renderer (the file goes in as a fenced code block). The language comes from the extension, a few known names
  (`Makefile`, `Dockerfile`, ...) or the shebang line. Only the lines that fit are read, so a construct that starts
  above or continues below can be highlighted as if it were cut.
- Images (png, jpg, gif, webp, svg, ...) are converted by ImageMagick (`magick`) on a worker thread, so a preview
  shows "loading…" for a moment.
  - With sixel (tmux whose client reports the `sixel` feature, or foot outside tmux) they are drawn at full
    resolution, scaled down to fit the preview and never enlarged. The image is written to the terminal after Helix
    draws the frame; changing the preview makes Helix redraw those cells, which removes it. It is hidden while help
    or a confirmation box is open.
  - Elsewhere they are drawn with half-block characters, two pixels per cell.
  - `(mini-files-configure! #:image-backend 'blocks)` forces the block fallback; `'sixel` forces sixel.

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
  not Helix's selection model, and there are no counts, text objects or multi-cursor edits. Search is plain text,
  not a regex.
- Open buffers aren't renamed when their file is moved or renamed. Reopen them from the new path.
- No LSP file-operation hooks (`willRename` and friends) and no trash.

## Files

| File | What it holds |
| --- | --- |
| `mini-files.scm` | Entry point: commands, options, opening the explorer |
| `state.scm` | Options and session state (as boxes, so every file shares them), list helpers |
| `views.scm` | Directory listings and the branch of columns |
| `navigation.scm` | Going in and out, bookmarks, dotfiles, cwd, opening files |
| `editing.scm` | Insert mode, dd / yy / p, visual lines, undo |
| `search.scm` | `/` `?` `n` `N` |
| `sync.scm` | Edits to file system actions, running them, reloading |
| `session.scm` | Closing, with the pending-edits prompt |
| `ui.scm` | Text fitting, theme styles, boxes |
| `preview.scm` | Text previews (syntax highlighting) |
| `image.scm` | Image previews (sixel and half blocks) |
| `render.scm` | Drawing columns, prompts and help |
| `keys.scm` | Key handling for every mode |
| `model.scm` | Logic that doesn't need Helix (tested headlessly) |

Steel copies imported variables at import time, so state that changes lives in boxes (`(unbox *mode*)`,
`(set-box! *mode* 'normal)`), not plain `define`s.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` (paths, layout, action computation) with the `steel` CLI.
