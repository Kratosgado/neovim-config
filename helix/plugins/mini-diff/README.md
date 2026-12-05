# mini-diff

A port of the overlay of [mini.diff](https://github.com/nvim-mini/mini.diff) to Helix's Steel plugin system.
It shows the changes against git's index in the buffer: added lines green, changed lines blue, and removed lines
shown again, in red, as rows of their own where they were.

```scheme
;; init.scm
(require "plugins/mini-diff/mini-diff.scm")
```

| Command | Key | What it does |
| --- | --- | --- |
| `:mini-diff-toggle` | `<space>go` | Turn the overlay on or off |
| `:mini-diff-next` / `:mini-diff-prev` | `]h` / `[h` | Jump to the next / previous hunk (wraps) |
| `:mini-diff-refresh` | | Diff the buffer again |

## What it shows

- Green: added lines.
- Blue: changed lines. Their old text is shown above them in red.
- Red rows: removed lines, between the lines they were between. They are not part of the file: the cursor skips
  them and they can't be edited.

`(mini-diff-compare! doc-id base-path)` compares a buffer with a file instead of the index (`#f`: the index again).
diffview uses it to show what a commit changed. Turning the overlay off goes back to the index for every buffer.

## How the removed rows work

A Steel plugin can't add lines to a view, but it can add inlay hints, and Helix lays out a newline inside a hint's
text as a new row. Each removed block is a hint at the end of the line above it, starting with a newline, so Helix
treats its rows like the wrapped rows of that line: scrolling, the cursor and the line numbers all stay right. The
red background is painted by a transparent component, like `plugins/coverage`.

Helix keeps a view's hints in one list that must be sorted by position, and `add-inlay-hint` only appends. So
mini-diff and git-blame hand their hints to `plugins/inlay.scm`, which keeps them in order and follows them through
edits.

## Behaviour

- The buffer is compared as it is on screen (unsaved edits included) with `git show :file`, the index, like
  mini.diff's git source. Staging a hunk and saving clears it.
- The diff reruns 150 ms after an edit, and on save, open and buffer switch. It runs on a worker thread.
- Untracked files show as all added. Files outside a repository and ignored files show nothing.
- The primary selection's lines keep Helix's own colors.
- Removed text above the first line is shown under it: Helix draws nothing above the first line.
- While it is on, it turns off LSP inlay hints and inline diagnostics, and puts them back when it is turned off.
  A language server's inlay-hint reply replaces every hint in the view, which would drop the removed rows. Inline
  diagnostics add rows of their own, which the tint doesn't account for. Soft wrap must be off for the same reason.
- If coverage's tint turned inline diagnostics off first, mini-diff leaves that setting alone. In the other order,
  turn coverage off before mini-diff so the setting is restored.

## Options

```scheme
(mini-diff-configure! #:add-bg '(31 61 43)
                      #:change-bg '(31 50 80)
                      #:delete-bg '(74 36 48)
                      #:delete-fg #f              ; text color of removed rows, (r g b); #f: the theme's ui.text
                      #:delay 150
                      #:gutter-width #f
                      #:hide-inline-diagnostics? #t)
```

h #f
                      #:hide-inline-diagnostics? #t)
```

## Tests

`plugins/mini-diff/tests/run.sh` tests the diff parsing and the row layout with the `steel` CLI.
