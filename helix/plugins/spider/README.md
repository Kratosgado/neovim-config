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

| Command | Moves to |
| --- | --- |
| `:spider-w` | the start of the next subword |
| `:spider-e` | the end of the current or next subword |
| `:spider-b` | the start of the current or previous subword |
| `:spider-ge` | the end of the previous subword |

- Counts work (`3w`).
- Every cursor moves. Cursors that land on the same spot are merged.
- Motions continue on the next or previous line when the current one has no more stops. Blank lines are skipped.

## Stops

- Subwords: `camelCase` pieces (`my`, `Variable`), all-caps runs (`FOO`), lone capitals (`A` in `A_B_C`) and digit
  runs. So `snake_case`, `kebab-case` and `SCREAMING_CASE` names stop at each part.
- Punctuation is a stop only when it is surrounded by whitespace or the line edge (`==`, `..`, `->` between
  spaces). Punctuation attached to a word (`foo.bar`, `f(x)`, `"str"`) is skipped.

## Differences from Helix's own motions and from nvim-spider

- In normal mode the cursor moves to the target and the selection collapses to that one character. Helix's `w` would
  select the word instead. In select mode (`v`) the selection extends to the target.
- There is no operator-pending mode in Helix. To change a subword, select it first (`v` then `:spider-e`, then `c`).
- nvim-spider's `subwordMovement`, `skipInsignificantPunctuation` and `customPatterns` options aren't ported. The
  defaults are always used.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` with the `steel` CLI.

## License

MIT. The motion rules come from nvim-spider by Christopher Grieser (MIT).
