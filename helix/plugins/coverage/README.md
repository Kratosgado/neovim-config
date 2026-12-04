# coverage.hx

A port of [nvim-coverage](https://github.com/andythigpen/nvim-coverage) to the Steel plugin system of
[Helix](https://github.com/mattwparas/helix). It runs your tests with coverage, or reads the report your test runner
already wrote, and tints covered, uncovered and partly covered lines, like IntelliJ's coverage view.

```
    1  export function a(x: number) {     covered    (green)
    2    if (x > 1) {                     partial    (yellow: a branch was not taken)
    3      return 1;                      uncovered  (red)
```

## Install

Needs a Helix build with Steel ([mattwparas/helix](https://github.com/mattwparas/helix), branch
`steel-event-system`).

```scheme
;; init.scm. Bind keys after the require so the key menu shows each command's description.
(require "plugins/coverage/coverage.scm")
(require "helix/keymaps.scm")
(keymap (global)
        (normal (space (t (c (r ":coverage-run") (S ":coverage-stop") (l ":coverage-load") (t ":coverage-toggle")
                             (s ":coverage-summary") (c ":coverage-clear"))))
                ("]" (u ":coverage-next"))
                ("[" (u ":coverage-prev"))))
```

With [moka.hx](https://github.com/Ra77a3l3-jar/moka.hx), show the focused file's coverage (`☂ 68.6%`) in the
statusline by adding `(moka-segment coverage-statusline)` to a section. While `:coverage-run` is going it shows
`☂ running 0:42` instead. Require this plugin before `moka-configure!`.

## Commands

| Command | What it does |
| --- | --- |
| `:coverage-run` | Run the project's tests with coverage in the background, then load and show the report |
| `:coverage-stop` | Kill the coverage run |
| `:coverage-load [file]` | Load a report and show it. Without a file it takes the newest one found in the project |
| `:coverage-toggle` | Show or hide the tint. Loads a report first if none is loaded |
| `:coverage-clear` | Forget the report |
| `:coverage-summary` | A table of files with lines, missed lines, partial lines and percentages, worst first |
| `:coverage-next` / `:coverage-prev` | Jump to the next / previous uncovered or partial lines in the file (`]u` / `[u`) |

Loading a report always turns the tint on. The project is the nearest directory above the focused file holding
`Cargo.toml`, `go.mod`, `pubspec.yaml`, `package.json` or a pytest config.

## Running coverage

| Project | `:coverage-run` runs | Report |
| --- | --- | --- |
| Rust | `cargo llvm-cov --ignore-run-fail --lcov --output-path target/llvm-cov/lcov.info`, or `cargo tarpaulin --out Xml` when only tarpaulin is installed | lcov / cobertura |
| Go | `go test -coverprofile=cover.out ./...` | go profile |
| jest | `npx jest --coverage --coverageReporters=lcov` | `coverage/lcov.info` |
| vitest | `npx vitest run --coverage --coverage.reporter=lcov` (needs `@vitest/coverage-v8`) | `coverage/lcov.info` |
| pytest | `pytest --cov --cov-report=xml:coverage.xml` (needs `pytest-cov`) | `coverage.xml` |
| Flutter | `flutter test --coverage` | `coverage/lcov.info` |
| Dart | `dart run coverage:test_with_coverage` (needs the `coverage` dev dependency) | `coverage/lcov.info` |

Failing tests still produce coverage; the status line says so. When the tool writes no report, its output opens in
a window, colors included (tools run with `FORCE_COLOR=1`, `CARGO_TERM_COLOR=always`, `NO_COLOR` unset).

`cargo llvm-cov` without `--lcov` only prints a table and writes no file. That's why `:coverage-run` passes the
flags above. Reports you produce yourself are found at these paths: `coverage/lcov.info`, `lcov.info`,
`target/llvm-cov/lcov.info`, `coverage.xml`, `cobertura.xml`, `target/tarpaulin/cobertura.xml`, `cover.out`,
`coverage.out`. The format is detected from the contents.

With `auto-reload` on (the default) the report is re-read within 2 seconds of changing on disk.

## Summary

```
╭─ Coverage  56.0%  14/25 lines ─────────────────────────────────────╮
│   File                         Lines  Missed   Cover               │
│ ▾ src/lib.rs                      15       7   53.3%  ██████░░░░░░ │
│     ✘ 7-12      pub fn unused(x: i32) -> i32 {                     │
│     ✘ 26        }                                                  │
│ ▸ src/math.rs                     10       4   60.0%  ███████░░░░░ │
│ ────────────────────────────────────────────────────────────────── │
│   TOTAL                           25      11   56.0%  ███████░░░░░ │
╰────────────────────────────────────────────── sort: cover  ? keys ─╯
```

Each file expands into its uncovered (✘) and partly covered (◐) line ranges, with the first line of code of each.
It opens on the focused file, expanded.

| Key | What it does |
| --- | --- |
| `j` `k` `C-d` `C-u` `gg` `G` | Move |
| `J` / `K` | Next / previous file with missed lines |
| `Enter` | Open the file at its first miss, or jump to the range under the cursor |
| `v` / `x` | The same, in a vertical / horizontal split |
| `l` `h` `Tab` | Expand / collapse a file's ranges |
| `e` / `E` | Expand all / collapse all |
| `s` / `S` | Next sort key (cover, missed, lines, name) / reverse the order |
| `1` `2` `3` `4` | Sort by cover / missed / lines / name |
| `/` | Filter by path. Enter keeps the filter, Esc clears it |
| `t` | Toggle the tint in the editor |
| `r` | Run coverage again |
| `?` | Show these keys |
| `q` `Esc` | Close |

## Options

```scheme
(coverage-configure! #:auto-reload? #t
                     #:covered-bg '(31 61 43)
                     #:uncovered-bg '(74 36 48)
                     #:partial-bg '(74 63 31)
                     #:show-covered? #t                 ; #f tints only uncovered and partial lines
                     #:gutter-width #f                  ; #f: 4 + the line-number width, Helix's default gutters
                     #:hide-inline-diagnostics? #t)     ; see below
```

## How it draws, and its limits

Helix has no line-highlight API for plugins. The tint comes from a transparent component pushed over the editor.
For each visible line with coverage it patches the background of the row's cells, from the end of the gutter to the
right edge. The text and syntax colors underneath stay as they are. The cursor's screen row tells it which line is
on which row.

- Inline diagnostics (the ones drawn on extra rows under a line) would shift every row below them. While the tint is
  on, `inline-diagnostics.cursor-line` and `other-lines` are turned off and restored when it's hidden.
  End-of-line diagnostics still show. Set `#:hide-inline-diagnostics? #f` to keep them and accept a shifted tint.
- Only the focused view is tinted, and only in normal mode. Insert and select mode hide the tint.
- The cursor line and the lines of a selection keep Helix's colors.
- It needs soft wrap off. With soft wrap, rows no longer map to lines.
- The gutter width is assumed to be Helix's default layout. Set `#:gutter-width` if you changed `gutters`.
- The tint follows the report's line numbers. Edits shift lines until you re-run coverage.

## Tests

`tests/run.sh` runs the headless tests for `model.scm` with the `steel` CLI.

## License

MIT. The report handling follows nvim-coverage by Andy Thigpen (MIT).
