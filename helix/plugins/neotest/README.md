# neotest.hx

A port of [neotest](https://github.com/nvim-neotest/neotest) to the Steel plugin system of
[Helix](https://github.com/mattwparas/helix). It runs the test under the cursor, the current file or the whole
project. Results show in a summary panel docked on the right, a tree of files, groups and tests you can run and
jump from, and in a floating output window that keeps the runner's colors.

```
    1  package t                         │ Tests
    2                                    │ ✔ 3  ✘ 2  ↓ 1
    3  import "testing"                  │ ▾ ✘ a_test.go
    4                                    │     ✔ TestAdd
    5  func TestAdd(t *testing.T) {      │   ▾ ✘ TestFail
    ...                                  │       ✘ sub case
                                         │       ✔ fine
                                         │     ↓ TestSkip
                                         │ ▸ ✔ sub/s_test.go
```

| Language | Runner | Detected from |
| --- | --- | --- |
| JavaScript, TypeScript | jest or vitest | `"vitest"` in the nearest `package.json`, else jest |
| Python | pytest | `.venv/bin/python`, else `uv run` when `uv.lock` exists, else `python -m pytest` |
| Go | `go test` | |
| Rust | `cargo test` | |
| Dart, Flutter | `dart test` or `flutter test` | `flutter:` in `pubspec.yaml` |

## Install

Needs a Helix build with Steel ([mattwparas/helix](https://github.com/mattwparas/helix), branch
`steel-event-system`) and [ripgrep](https://github.com/BurntSushi/ripgrep) to find test files.

```scheme
;; init.scm. Bind keys after the require so the key menu shows each command's description.
(require "plugins/neotest/neotest.scm")
(require "helix/keymaps.scm")
(keymap (global)
        (normal (space (t (r ":test-nearest") (t ":test-file") (T ":test-all") (l ":test-last")
                          (s ":test-summary") (o ":test-output") (O ":test-output-last") (S ":test-stop")))))
```

With [moka.hx](https://github.com/Ra77a3l3-jar/moka.hx), keep its statusline beside the panel:

```scheme
(neotest-configure! #:on-panel-resize moka-set-forest-clip!)
```

## Commands

| Command | LazyVim key | What it does |
| --- | --- | --- |
| `:test-nearest` | `<leader>tr` | Run the test at the cursor (or its group; the file when the cursor is outside any test) |
| `:test-file` | `<leader>tt` | Run the tests in the current file |
| `:test-all` | `<leader>tT` | Run the project's tests |
| `:test-last` | `<leader>tl` | Run the last run again |
| `:test-stop` | `<leader>tS` | Kill the run in progress and drop queued runs |
| `:test-summary` | `<leader>ts` | Open and focus the summary panel; focus it again when it lost focus |
| `:test-output` | `<leader>to` | Output of the test at the cursor, in a floating window |
| `:test-output-last` | `<leader>tO` | Output of the whole last run |

Runs happen in the background. A run started while another is going is queued. The status line shows
`test: 1 passed, 1 failed (0.6s) vitest math › breaks` when a run ends.

## Summary panel

The panel lists every test file under the workspace (found with `rg`, skipping `node_modules`, `target`,
`.dart_tool`, `build`, `.venv`, `dist` and `vendor`) with the tests in each. The file you opened it from is expanded,
and so is any file with a failure. Tests keep their last result until they run again. Saving a test file refreshes
its tree.

The editor is clipped to make room, so the panel never covers code. It takes keys only while focused. Esc (or Alt-h,
Alt-l) gives focus back to the editor and `<leader>ts` takes it again. `#:panel-side 'left` docks it on the left.

| Key | What it does |
| --- | --- |
| `j` `k` `C-d` `C-u` `gg` `G` | Move |
| `Enter` | Expand or collapse; on a test without children, jump to it |
| `l` / `h` | Expand / collapse (or go to the parent) |
| `e` / `E` | Expand all / collapse all |
| `i` | Jump to the test and focus the editor |
| `r` | Run the test, group or file under the cursor |
| `A` | Run all tests of that file's project |
| `m` / `M` | Mark or unmark / clear marks |
| `R` | Run everything marked, one run per test or file, queued |
| `o` | Output of the test under the cursor |
| `O` | Output of the last run |
| `J` / `K` | Next / previous failure |
| `u` | Stop the run |
| `?` | Show these keys |
| `Esc` `A-h` `A-l` | Back to the editor |
| `q` | Close the panel |

The output window scrolls with `j` `k` `C-d` `C-u` `g` `G` and closes with `q` or Esc.

## What runs

| Runner | nearest | file | all |
| --- | --- | --- | --- |
| jest | `npx jest <file> -t '^<describe> <test>$' --colors` | `npx jest <file>` | `npx jest` |
| vitest | `npx vitest run <file> -t '^<describe> <test>$'` | `npx vitest run <file>` | `npx vitest run` |
| pytest | `<file>::<Class>::<test>` | `<file>` | |
| go | `go test -run '^TestX$/^sub_case$' .` in the package | `-run '^(TestA\|TestB)$' .` | `go test ./...` |
| cargo | `cargo test -- --exact <mod::path::fn>` (`--test <name>` for `tests/`) | `cargo test <module::path>` or `--test <name>` | `cargo test` |

Every cargo run gets `--no-fail-fast` and colors.
| dart, flutter | `<file> --plain-name '<group> <test>'` | `<file>` | |

Runners are asked for color (`cargo test --color always -- --color always`, `pytest --color=yes`, `jest --colors`,
and `FORCE_COLOR=1` / `CLICOLOR_FORCE=1` / `CARGO_TERM_COLOR=always` in the environment, with `NO_COLOR` unset). The
parsers read the output with the escapes stripped, and the output window draws the colors. Go and dart report
through JSON, so their output is colored by what each line says (`--- FAIL`, `ok`, ...).

Commands run from the nearest directory holding `package.json`, `pyproject.toml` (or `pytest.ini`, `setup.cfg`,
`.git`), `go.mod`, `Cargo.toml` or `pubspec.yaml`. Output is parsed from each runner's machine format: jest and
vitest write a JSON report, go and dart use their JSON event streams, pytest runs with `-rA` and cargo's text is
parsed. Results are matched to the tree by name, and a failure that only has a file and line goes to the test that
holds that line.

## Finding tests

Helix gives plugins no syntax tree, so tests are found line by line and nested by indentation, which holds for
formatted code:

- jest, vitest: `describe(`, `it(`, `test(` and their `.only`, `.skip`, `.todo`, `.concurrent` forms, with a quoted title.
- dart: `group(`, `test(`, `testWidgets(`.
- pytest: `class` and `def test_*`. Classes without tests are dropped.
- go: `func TestX`, `BenchmarkX`, `FuzzX`, `ExampleX`, and `t.Run("name", ...)` subtests.
- rust: `mod name {` and a `fn` after a `#[test]`-like attribute (`#[test]`, `#[tokio::test]`, ...).

Tests declared with computed titles (`it.each`, template strings, table-driven subtests) aren't found. `:test-file`
still runs them.

## Differences from neotest

- No result signs in the editor gutter, no watch mode, no debugging.
- No adapter API. Runners are fixed to the five above. Playwright isn't ported.

## Options

```scheme
(neotest-configure! #:save-first? #t       ; write a modified buffer before running
                    #:panel-width 42
                    #:panel-side 'right     ; or 'left
                    #:on-panel-resize #f)   ; (lambda (side width) ...) when the panel opens or closes
```

## Tests

`tests/run.sh` runs the headless tests for `model.scm` with the `steel` CLI. The fixtures in `tests/fixtures` are real
output from go, cargo and pytest.

## License

MIT. The runner conventions follow neotest by Ronan Cooke (MIT).
