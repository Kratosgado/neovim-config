# spider.hx

A port of [nvim-spider](https://github.com/chrisgrieser/nvim-spider) to the
Steel plugin system of [Helix](https://github.com/mattwparas/helix). Its `w`, `e`, `b`
and `ge` motions move by subwords and skip punctuation that doesn't matter.

```
local myVariableName = FOO_BAR_BAZ
^     ^ ^       ^    ^ ^   ^   ^       spider's w

if foo:find("%d") and foo == bar then
^  ^   ^      ^   ^   ^   ^  ^   ^     spider's w: `:` `("%` `")` are skipped, `==` is a stop
```

## Install

This needs a Helix build with Steel, such as [mattwparas/helix](https://github.com/mattwparas/helix) on the
`steel-event-system` branch.

```sh
forge pkg install --git https://github.com/Kratosgado/spider.hx
```

```scheme
;; init.scm
(require "spider/spider.scm")
```

```scheme
;; helix.scm: pick the keys you want. These are the keys nvim-spider's README suggests.
(keymap (global)
        (normal (w ":spider-w") (e ":spider-e") (b ":spider-b"))
        (select (w ":spider-w") (e ":spider-e") (b ":spider-b")))
```

Without forge, copy this directory to `~/.config/helix/plugins/spider` and use
`(require "plugins/spider/spider.scm")`.

## Commands

| Command | Selects (normal mode) |
| --- | --- |
| `:spider-w` | from the cursor to just before the start of the next subword, like Helix's `w` |
| `:spider-e` | from the cursor to the end of the current or next subword, like Helix's `e` |
| `:spider-b` | from the cursor back to the start of the current or previous subword, like Helix's `b` |
| `:spider-ge` | nothing: the cursor moves to the end of the previous subword |

```
local myVariableName = FOO_BAR_BAZ
w w w w:  "local "  "my"  "Variable"  "Name "
```

- In select mode (`v`) the selection keeps its anchor and extends to the stop instead.
- Counts work. `3w` selects the third subword, like Helix's `3w`.
- Every cursor moves. Cursors that land on the same spot are merged.
- Motions continue on the next or previous line when the current one has no more stops. Blank lines are skipped.

## Stops

- Subwords: `camelCase` pieces (`my`, `Variable`), all-caps runs (`FOO`, and `HTTP` in `HTTPRequest`, where
  nvim-spider stops after the `R`), lone capitals (`A` in `A_B_C`) and digit runs. So `snake_case`, `kebab-case`
  and `SCREAMING_CASE` names stop at each part.
- Punctuation is a stop only when it is surrounded by whitespace or the line edge (`==`, `..`, `->` between
  spaces). Punctuation attached to a word (`foo.bar`, `f(x)`, `"str"`) is skipped.

## Differences from Helix's own motions and from nvim-spider

- Selections follow Helix's rules: when the cursor is on the last char of a subword, `w` and `e` start on the next
  char. When `w` reaches the end of a line it first selects the rest of the line, then the first subword of the next
  non-blank line.
- There is no operator-pending mode in Helix. To change a subword, select it with `e` and press `c`.
- nvim-spider's `subwordMovement`, `skipInsignificantPunctuation` and `customPatterns` options aren't ported. The
  defaults are always used.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` with the `steel` CLI.

## License

MIT. The motion rules come from nvim-spider by Christopher Grieser (MIT).
