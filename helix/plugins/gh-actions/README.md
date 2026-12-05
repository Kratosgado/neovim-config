# gh-actions

A GitHub Actions panel for Helix, in the spirit of the VSCode GitHub Actions extension. It runs
on the `gh` CLI and docks on the right of the screen (about 40% of the width), next to the
diffview panel on the left.

The panel shows a tree:

```
 GitHub Actions  owner/repo
 1 running, 1 failed, 1 passed  ⟳ live
▾ Workflows 3
  ▾ ● CI                                  2 runs
    ▾ ● #31 feat: add panel         main · 2m ago
        ✓ build                              2m 30s
          ✓ Set up job                           2s
          ✗ Run tests                        2m 18s
    ▸ ✗ #30 fix: flaky test      fix/flaky · 3h ago
  ▸ ✓ Release                               1 run
▾ Secrets 2
    ◆ DEPLOY_KEY                  updated 1d ago
▾ Variables 2
    = NODE_VERSION                              20
▾ Environments 2
    ◈ production
```

Status icons are colored: `✓` success (green), `✗` failure (red), `●` in progress (yellow),
`◌` queued, `⊘` cancelled, `⊖` skipped, `○` neutral or disabled. While a run is in progress
the panel refreshes itself every 5 seconds (shown as `⟳ live`).

## Requirements

- [`gh`](https://cli.github.com), logged in with `gh auth login`. The token needs the `repo`
  and `workflow` scopes (`gh auth refresh -s workflow` adds the second).
- Admin rights on the repository to list or change secrets, variables and environments.
- Helix with Steel, and the `ui-utils.hx` cog (for the text input, like mini-files).

Without a login, outside a GitHub repository, or without network the panel says so and shows
what to do (`gh auth login`), instead of failing.

## Commands

| Command | What it does |
| --- | --- |
| `:gh-actions-toggle` | Open the panel, focus it, or close it when focused |
| `:gh-actions-open` | Open the panel and focus it |
| `:gh-actions-close` | Close the panel |
| `:gh-actions-refresh` | Load workflows, runs, secrets and variables again |
| `:gh-actions-runs` | Show the workflows and their runs |
| `:gh-actions-logs` | Open the log of the run under the cursor, or of the latest run |
| `:gh-actions-dispatch` | Dispatch the workflow under the cursor |
| `:gh-actions-secrets` | Jump to the secrets |
| `:gh-actions-variables` | Jump to the variables |
| `:gh-actions-rerun` | Re-run the run under the cursor, or the latest run (asks first) |

Keys in `init.scm`:

| Key | Command |
| --- | --- |
| `<space>gA` | `:gh-actions-toggle` |
| `<space>grr` | `:gh-actions-runs` |
| `<space>grl` | `:gh-actions-logs` |
| `<space>grd` | `:gh-actions-dispatch` |
| `<space>grR` | `:gh-actions-rerun` |
| `<space>grs` | `:gh-actions-secrets` |
| `<space>grv` | `:gh-actions-variables` |
| `<space>gro` | `:gh-actions-open` |
| `<space>grf` | `:gh-actions-refresh` |
| `<space>grc` | `:gh-actions-close` |

## Keys in the panel

The panel draws its own prompts and reads every key itself, the way mini-files does (`ui.scm`,
`keys.scm`, `render.scm`, `state.scm`, and `line-edit` for text input). No Helix prompt is used,
so each key can be changed in `keys.scm`. Press `?` in the panel for the list.

| Key | Where | Action |
| --- | --- | --- |
| `j` `k` `C-d` `C-u` `gg` `G` | anywhere | move |
| `{` `}` | anywhere | previous / next section |
| `ret` `l` `tab` `o` | tree node | expand or collapse |
| `h` | anywhere | collapse, or go to the parent |
| `r` | anywhere | refresh everything |
| `/` | anywhere | filter by name (`esc` clears) |
| `esc` | anywhere | back to the editor (the panel stays) |
| `q` | anywhere | close the panel |
| `L` | run, job, step | open the log (`ret` or `l` on a job does the same) |
| `f` | run, job, step | open only the failed steps' log |
| `R` | run, job | re-run all jobs (a job row re-runs that job), asks first |
| `F` | run | re-run the failed jobs, asks first |
| `c` | run | cancel a run in progress, asks first |
| `D` | run | delete the run, asks first |
| `w` | any row | open the page in the browser |
| `y` | any row | copy the URL (run, job), file (workflow), name (secret), value (variable) |
| `Y` | run, job, workflow, variable | copy the id, or the variable's name |
| `d` | workflow or run | dispatch: asks the ref, then each `workflow_dispatch` input |
| `e` | workflow | enable or disable |
| `a` `n` | secrets or variables | add one (asks the name, then the value) |
| `u` `ret` | secret, variable | update the value (a variable's prompt starts with its value) |
| `x` | secret, variable, run | delete, asks first |
| `v` | variable | show the full value (`y` there copies it) |

Logs open as a file under `$XDG_RUNTIME_DIR/hx-gh-actions/` and are fetched again each time.

### Secrets

The value is typed in a masked prompt and goes to `gh secret set NAME` on its **stdin**: it is
not on a command line, not in a status message, and not stored once sent. `gh` never returns a
secret's value, so the panel shows only the name and the update time. Copying a secret copies
its name.

## From the VSCode GitHub Actions extension

| VSCode | here |
| --- | --- |
| Workflows view with the latest run's status | `Workflows`, with the icon of the newest run |
| Run, job and step tree | expand a run with `ret` |
| Open logs of a job or step | `L` on the row |
| Re-run workflow, re-run failed jobs | `R`, `F` |
| Cancel workflow run | `c` |
| Trigger workflow (with inputs) | `d` |
| Open in browser | `w` |
| Settings: secrets, variables | `Secrets`, `Variables` sections |
| Environments | `Environments` section (`w` opens its settings page) |
| Pinned workflows, current branch only | not ported; use `/` to filter |

## Options

```scheme
(gh-actions-configure! #:width-fraction 0.4   ; share of the screen
                       #:refresh-seconds 5)   ; 0 turns the automatic refresh off
```

## Where gh runs

In the directory of the focused file, so a clone you opened a file from is the repository the
panel shows. Press `r` after switching to a file of another repository. Without a file, the
workspace folder is used.

## Files

| File | Content |
| --- | --- |
| `gh-actions.scm` | commands, opening and closing the panel |
| `model.scm` | pure logic: JSON parsing, status icons, times, the tree, error classification |
| `actions.scm` | loading with gh, the actions on rows |
| `gh.scm` | running gh on worker threads, with stdin for secrets |
| `render.scm`, `ui.scm` | drawing, copied from mini-files' conventions |
| `keys.scm`, `state.scm` | key handling, session state |
| `json.scm` | JSON reader (the same as neotest's) |
| `tests/` | `tests/run.sh` runs the model tests against JSON fixtures |
