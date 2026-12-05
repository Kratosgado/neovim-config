# git-blame

A port of [git-blame.nvim](https://github.com/f-person/git-blame.nvim) to Helix's Steel plugin system, set up like
`lua/plugins/git.lua`: on at startup, blame for the cursor line at the end of the line.

```scheme
;; init.scm
(require "plugins/git-blame/git-blame.scm")
```

```
const total = add(first: 1, second: 2); Add adder • 12-04-2026 00:05:03 • Tester • <de41365>
```

| Command | What it does |
| --- | --- |
| `:git-blame-toggle` | Turn the hint on or off |
| `:git-blame-enable` / `:git-blame-disable` | |
| `:git-blame-copy-sha` | Copy the line's full commit SHA to the clipboard |

## Behaviour

- The hint appears 250 ms after the cursor settles on a line (git-blame.nvim's `delay`) and is hidden in insert
  mode, like git-blame.nvim's default `CursorMoved` / `CursorMovedI` events.
- Unsaved buffers are blamed with `git blame --contents`, so the hint matches the text on screen. Changed lines
  show `Not Committed Yet`.
- `git` runs on a worker thread, once per line change, in the file's own repository.
- Dates use your local timezone at the commit's time (from `date -d @<time> +%z`).

## Options

```scheme
(git-blame-configure! #:enabled? #t
                      #:message-template " <summary> • <date> • <author> • <<sha>>"
                      #:date-format "%m-%d-%Y %H:%M:%S"
                      #:message-when-not-committed "  Not Committed Yet"
                      #:delay 250)
```

- Template fields: `<author>`, `<committer>`, `<date>`, `<committer-date>`, `<summary>`, `<sha>` (7 characters).
- Date tokens: `%Y %y %m %d %e %H %I %M %S %p %b %B %a %A %c %x %X %D %F %T %R %%`, plus `%r` for relative
  time ("2 days ago").

## Sharing inlay hints with LSP

Steel plugins can only put text at the end of a line through Helix's inlay hints, which language servers also use.
The plugin works around how Helix manages them:

- Helix asks servers for hints only when the editor goes idle after a key press, and skips views that already have
  hints. So the blame is never the first hint in a view while a language server is attached: in a freshly opened
  file it appears after your first key press once the server is ready.
- A server's hint response replaces all hints in the view, so the blame is put back 0.4, 1.2 and 3 seconds after it
  is shown.
- The blame is removed by its position. A server hint at exactly the same position (the end of the cursor line,
  like rust-analyzer's closing-brace hints) is removed with it until the server's next refresh.
- Helix needs a view's hints sorted by position and `add-inlay-hint` only appends, so the blame goes through
  `plugins/inlay.scm`, which keeps it in order with mini-diff's removed rows.

## Differences from git-blame.nvim

- No `virtual_text_column`, highlight group, ignored filetypes, `:GitBlameOpenCommitURL` or visual-range blame.
- The hint uses the theme's `ui.virtual.inlay-hint` style rather than `Comment`.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` (porcelain parsing, dates, the template).
