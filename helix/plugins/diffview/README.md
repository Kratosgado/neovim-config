# diffview

A port of [diffview.nvim](https://github.com/sindrets/diffview.nvim) (configured in `lua/plugins/git.lua`) to Helix's Steel plugin system.

- A file panel docked on the left lists changed files in four groups: Conflicts, Staged Changes, Changes and Untracked, with their git status letter and rename source.
- `Enter` opens the diff of a file: the working file against the index for unstaged files, the index version against HEAD for staged files.
- Merge conflicts are tinted in the buffer (ours green, theirs blue, base amber, markers red) and resolved per region with ours, theirs, both or none.
- File history lists the commits that touched a file (following renames). `Enter` shows what a commit changed, `w` what changed in the working file since that commit.

A diff is one view, highlighted by mini-diff's overlay: removed lines are shown again in red between the lines, added lines green, changed lines blue (with their old text above them). Diffview.nvim's two side-by-side windows aren't possible here: Steel can only paint the focused view.

Helix has no read-only scratch buffers, so a commit's or the index's version of a file is a snapshot file under `$XDG_RUNTIME_DIR/hx-diffview/` (or `/tmp`). Editing it changes nothing in the repository.

## Setup

```scheme
(require "plugins/diffview/diffview.scm")

;; optional
(diffview-configure! #:width 40
                     #:ours-bg '(31 61 43)
                     #:theirs-bg '(31 50 80)
                     #:base-bg '(61 52 31)
                     #:marker-bg '(74 36 48))
```

The keys are in `helix/init.scm`, after the requires, so the key menu shows each command's doc.

## Keys in the editor

| Key | Command | diffview.nvim |
| --- | --- | --- |
| `<space>gd` | `:diffview-open` | `:DiffviewOpen` |
| `<space>gD` | `:diffview-close` | `:DiffviewClose` |
| `<space>gh` | `:diffview-history` | `:DiffviewFileHistory %` |
| `<space>gf` | `:diffview-focus-files` | `:DiffviewFocusFiles` |
| `<space>gt` | `:diffview-toggle-files` | `:DiffviewToggleFiles` |
| `<space>gco` | `:diffview-conflict-ours` | `<leader>co` |
| `<space>gct` | `:diffview-conflict-theirs` | `<leader>ct` |
| `<space>gcb` | `:diffview-conflict-both` | `<leader>cb` |
| `<space>gcn` | `:diffview-conflict-none` | `<leader>c0` |
| `<space>gcB` | `:diffview-conflict-base` | `<leader>ca` |
| `]x` / `[x` | `:diffview-conflict-next` / `-prev` | `]x` / `[x` |
| `<space>gs` | `:diffview-stage-file` | stage in the panel |
| `<space>gu` | `:diffview-unstage-file` | unstage in the panel |
| `<space>gx` | `:diffview-restore-file` | restore in the panel |

The existing `<space>gg`, `<space>gG` and `<space>go` keys are untouched. `:diffview-refresh` has no key.

Resolving a conflict acts on the region under the cursor, or the next one when the cursor is outside any. The file is rewritten from the buffer's text and the buffer reloads, so unsaved edits are kept but the undo history is reset. The base choice needs `git config merge.conflictStyle diff3` (or `zdiff3`).

## Keys in the panel

The panel reads its own keys while focused (`Esc` hands them back to the editor), and draws its own prompts like mini-files, so every key can be changed in `keys.scm`.

| Key | Action |
| --- | --- |
| `j` `k`, arrows, `C-d` `C-u`, `gg` `G` | move |
| `Enter`, `l`, `o` | open the diff of a file, or fold a group |
| `h`, `Tab`, `za` | fold or unfold the group |
| `e` | open the file itself |
| `s` / `u` | stage / unstage the file, or the whole group on a header |
| `S` / `U` | stage / unstage everything |
| `x` | restore (discard changes, delete an untracked file, or re-create conflict markers); asks first |
| `O` / `T` | take the whole file from ours / theirs (asks first) |
| `c` | commit the staged changes, with a message typed in the panel |
| `H` | history of the file |
| `/` | filter by path; `Esc` clears it |
| `y` / `Y` | copy the relative / absolute path |
| `R` | refresh |
| `?` | key help |
| `q` | close the panel |

In the history list, `Enter` shows what the commit changed (its version against its parent's), `w` compares the working file with the commit's version, `y` copies its hash, and `q` or `Esc` goes back to the files. `<space>go` turns the overlay off afterwards, which also puts every buffer back to comparing with the index.

Staging a file that still has conflict markers asks for confirmation. Staging a clean one marks the conflict resolved.

## Layout

| File | Role |
| --- | --- |
| `model.scm` | pure logic: `git status --porcelain=v2 -z`, conflict markers, resolution, log parsing, panel rows |
| `tests/model-test.scm` | headless tests of `model.scm` (`tests/run.sh`) |
| `state.scm`, `ui.scm`, `render.scm`, `keys.scm` | panel state, drawing helpers, drawing, key handling (same split as mini-files) |
| `git.scm`, `actions.scm` | git on worker threads, panel actions |
| `conflicts.scm` | conflict tint and resolution in the buffer |
| `diffview.scm` | commands and the panel's open and close |

Git always runs on a worker thread and reports back on the main thread, so the editor never blocks.

## Highlighting

Diffs (files and history commits) are shown with mini-diff's overlay, through `mini-diff-compare!`: the newer version is opened and compared with the older one. See `plugins/mini-diff/README.md`.
