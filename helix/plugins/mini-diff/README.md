# mini-diff

A port of the overlay of [mini.diff](https://github.com/nvim-mini/mini.diff) to Helix's Steel plugin system.
It tints the lines that differ from git's index, using the same transparent component as `plugins/coverage`.

```scheme
;; init.scm
(require "plugins/mini-diff/mini-diff.scm")
```

| Command | Key | What it does |
| --- | --- | --- |
| `:mini-diff-toggle` | `<space>go` | Turn the overlay on or off |
| `:mini-diff-next` / `:mini-diff-prev` | `]h` / `[h` | Jump to the next / previous hunk (wraps) |
| `:mini-diff-refresh` | | Diff the buffer again |

## Colors

- Green: added lines.
- Blue: changed lines.
- Red: the line below removed text.
- Removed text: Helix has no virtual lines, so the old text cannot sit between the rows like in Neovim. Instead,
  while the cursor is on a deletion or a changed hunk, the old lines are drawn in a red box under the hunk
  (`- old text`). The box covers the rows below it until the cursor moves away. `#:peek-removed? #f` turns it off.

`(mini-diff-compare! doc-id base-path reverse?)` compares a buffer with a file instead of the index.
diffview uses it to highlight the two sides of a diff.

## Behaviour

- The buffer is compared as it is on screen (unsaved edits included) with `git show :file`, the index, like
  mini.diff's git source. Staging a hunk and saving clears it.
- The diff reruns 150 ms after an edit, and on save, open and buffer switch. It runs on a worker thread.
- Untracked files show as all added. Files outside a repository and ignored files show nothing.
- Only drawn in normal mode, and the primary selection keeps Helix's own colors.
- Like coverage, it needs soft wrap off, and turns inline diagnostics off while it is on. If coverage's tint is
  on first, mini-diff leaves the setting alone. In the other order, turn mini-diff off last-in-first-out
  (coverage off, then mini-diff off) so the setting is restored.

## Options

```scheme
(mini-diff-configure! #:add-bg '(31 61 43)
                      #:change-bg '(31 50 80)
                      #:delete-bg '(74 36 48)
                      #:delete-fg '(255 160 170)
                      #:peek-removed? #t
                      #:delay 150
                      #:gutter-width #f
                      #:hide-inline-diagnostics? #t)
```

## Tests

`plugins/mini-diff/tests/run.sh` tests the diff parsing with the `steel` CLI.
