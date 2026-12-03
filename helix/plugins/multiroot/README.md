# multiroot.hx

Multi-root workspaces for Helix, ported from [multiroot.nvim](https://github.com/kratosgado/multiroot.nvim). It reads the same `.nvim-workspace.json`, so one file can drive both editors.

It runs on the Steel plugin system (the Helix fork behind `init.scm`) and uses `steel-pty` for terminals. There is no JSON library in Steel, so the plugin includes a small parser (`json.scm`).

## Setup

Already wired in `init.scm`:

```scheme
(require "plugins/multiroot/multiroot.scm")
```

Pickers come from [ui-utils.hx](https://github.com/waddie/ui-utils.hx). Install it with forge, next to the other plugins:

```sh
forge pkg install --git https://github.com/waddie/ui-utils.hx
```

Inside tmux, terminals, tasks and stacks open as tmux panes (see `../tmux.scm` and `../../bin/hx-tmux`) instead of steel-pty terminals. Bottom panes split the strip side by side. Task panes stay open until Enter, and `:workspace-close` kills the workspace's panes. Outside tmux nothing changes.

Workspaces are not opened at startup. Helix has no views while `init.scm` loads, and opening files or changing directories there panics it. Run `:workspace-detect` (or `<space>qo`) after Helix starts.

## Workspace file

Same format as multiroot.nvim:

```json
{
  "name": "auts",
  "folders": ["~/projects/auts-frontend", "~/projects/auts-backend"],
  "env": { "AWS_PROFILE": "auts-dev" },
  "envs": { "dev": { "NODE_ENV": "development" } },
  "terminals": [
    { "name": "backend-dev", "folder": "auts-backend", "cmd": "npm run dev", "env": "dev", "autostart": true },
    { "name": "shell", "folder": "auts-frontend" }
  ],
  "tasks": [
    { "name": "build", "folder": "auts-backend", "cmd": "make" },
    { "name": "test", "folder": "auts-backend", "cmd": "pytest -q" }
  ],
  "stacks": [{ "name": "ci", "tasks": ["build", "test"] }],
  "hooks": {
    "on_open": ["docker compose up -d db"],
    "on_close": [{ "cmd": "docker compose stop db", "folder": "auts-backend" }]
  }
}
```

`folder` is a folder's basename or a path. Relative paths are resolved against the workspace file's directory. Commands run through `$SHELL -ic`, so your aliases and `PATH` additions apply.

## Commands and keys

Keys match `lua/plugins/multiroot.lua` in the Neovim config. In Neovim the picker keys only exist while a workspace is open. Here they always exist and fall back to Helix's own file picker, grep and lazygit when no workspace is open.

| Key | Command | What it does |
| --- | --- | --- |
| `<space>mo` | `:workspace-open [path]` | Open a workspace file, or a directory containing one. With no argument it shows the recent-workspaces picker. |
| `<space>mr` | `:workspace-recent [n]` | Recent-workspaces picker, or open number `n`. |
| `<space>mc` | `:workspace-close` | Save the session, stop terminals, run `on_close` hooks, close the workspace's unmodified buffers. |
| `<space><space>` | `:workspace-files [folder]` | Pick a folder, then the file picker rooted there. |
| `<space>/` | `:workspace-grep [folder]` | Pick a folder, then live grep there. |
| `<space>ma` | `:workspace-add-folder [dir]` | Add a folder (defaults to the cwd). |
| `<space>mi` | `:workspace-list` | Show the workspace and its numbered folders. |
| `<space>mt` | `:workspace-term [name]` | Pick a declared terminal or a folder shell. |
| `<space>mx` | `:workspace-task [name]` | Pick a task and run it in a fresh terminal. |
| `<space>me` | `:workspace-edit` | Open the workspace file. |
| `<space>ml` | `:workspace-reload` | Re-read the workspace file. |
| `<space>gg` | `:workspace-git [folder]` | lazygit in the buffer's folder. |
| `<space>ms` | `:workspace-stack [name]` | Pick a stack and run every task, one terminal each. (No Neovim equivalent.) |
| | `:workspace-remove-folder <folder>` | Remove a folder. |
| | `:workspace-folder [folder]` | Pick a folder and make it the cwd. |
| | `:workspace-sync-lsp` | Re-send the folders to the language servers. |
| | `:workspace-create [folders...]` | Write `.nvim-workspace.json` in the cwd and open it. |
| | `:workspace-detect` | Open the workspace file found in the launch directory. |
| | `:workspace-save-session` / `:workspace-load-session` | Save or restore the open buffers. |
| | `:workspace-term-list` / `:workspace-task-list` / `:workspace-stack-list` | List declared entries. |

`<C-/>` stays bound to `:toggle-term`. Neovim rebinds it to a workspace terminal, which here is `<space>mt`.

Every command that takes a name also works without one by opening a filterable picker (type to filter, Enter to pick, Esc to cancel). Pass an argument to skip the picker. `[folder]` accepts a folder's basename, its number from `:workspace-list`, or a path. `files` and `grep` skip the folder picker when the workspace has one folder. `git` and `:workspace-term <folder>` default to the folder that owns the current buffer.

## What differs from multiroot.nvim

Supported: `folders`, `name`, `terminals` (including `autostart` and `env` profiles), `tasks`, `stacks`, `env`/`envs` for spawned processes, `hooks`, recent workspaces, per-workspace sessions, close handoff.

- **Files and grep run in one folder at a time.** Helix has a single working directory, so these commands `cd` into the folder and open the normal picker. The cwd stays there afterwards. `:workspace-folder` moves it between folders.
- **LSP multi-root is best effort.** The plugin sends `workspace/didChangeWorkspaceFolders` to the servers of the current buffer when the workspace opens, closes or changes. Helix still picks each server's root itself, so servers that ignore the notification keep their own root. Run `:workspace-sync-lsp` after opening a file in another folder.
- **Stacks have no `layout`.** A stack starts every task in its own terminal, and they split the bottom strip side by side (this needs the terminal patch in `patches/steel-pty.patch`). Clicking a pane focuses it, and Shift-Tab hands focus back to the editor. Task terminals stay open after the command ends until you press Enter.
- **`env` reaches child processes only.** It is applied to terminals, tasks and hooks, not to Helix's own environment.
- **Hooks:** `on_open` runs in the background. `on_close` runs when you call `:workspace-close` or open another workspace, and waits for each hook, with a 30 second limit when `timeout` is installed. Helix gives plugins no exit event, so quitting Helix does not run `on_close` and does not save the session. Close the workspace first. Hook output is discarded.
- **Sessions store buffer paths only.** Layout and cursor positions are not restored.
- **Not implemented:** `commands`, `keymaps`, `settings.lsp`, the statusline component, `on_buf_enter.lcd`, and the JSON schema registration. These fields are ignored.
- **`:workspace-add-folder` and `:workspace-remove-folder` rewrite the workspace file.** Keys are written in a fixed order (`name`, `folders`, `terminals`, `tasks`, `stacks`, then alphabetical) and any custom formatting is lost.

## Files

- `multiroot.scm`: commands and state.
- `json.scm`: JSON reader and writer.
- `util.scm`: path and shell helpers with no Helix dependency.
- State is kept under `~/.local/share/helix-multiroot/` (`recent` and `sessions/`).

## Testing

`json.scm` and `util.scm` run under plain `steel`. `multiroot.scm` can be run under `steel` with the Helix functions stubbed, which is how the command flow was checked. It has not been run inside Helix.

## Trust

Hooks, terminals and tasks run shell commands from the workspace file, with the same trust model as `:h exrc` in Neovim. Only open workspace files you trust, and `:workspace-detect` opens the workspace file found in the launch directory.
