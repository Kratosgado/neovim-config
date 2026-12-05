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
- Red: the line below removed text. Helix has no virtual lines, so the removed text is not shown.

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
                      #:delay 150
                      #:gutter-width #f
                      #:hide-inline-diagnostics? #t)
```

## Tests

`plugins/mini-diff/tests/run.sh` tests the diff parsing with the `steel` CLI.
