;; Steel plugins. Packages are installed with forge into ~/.local/share/steel/cogs:
;;   forge pkg install --git https://github.com/bojohnson5/lazygit.hx
;;   forge pkg install --git https://github.com/ivoronin/fresco.hx.git   (auto-reload)
;;   forge pkg install --git https://github.com/thomasschafer/scooter.hx.git   (search and replace)
;;   forge pkg install --git https://github.com/waddie/ui-utils.hx   (pickers, used by multiroot)
;;   forge pkg install --git https://github.com/Ra77a3l3-jar/moka.hx.git   (statusline; pulls in glyph)
;; then re-apply local fixes: ~/.config/helix/patches/apply.sh

;; steel-pty (pulled in by lazygit.hx): terminals.
;; Shells dock at the bottom like LazyVim's terminal; lazygit stays a 90% float.
(require "steel-pty/term.scm")
(set-default-shell! "/usr/bin/bash")
(set-terminal-fraction 9/10)
(set-shell-terminal-layout! 'bottom)
(set-terminal-layout-fraction! 'bottom 3/10)
(set-terminal-layout-fraction! 'right 4/10)

;; lazy.scm: plugins below load on first use of one of their commands (see plugins/lazy/lazy.scm).
(require "plugins/lazy/lazy.scm")

;; neotest: port of neotest, runs jest/vitest, pytest, go, cargo and dart/flutter tests, with a
;; summary panel on the left (<space>ts). Keys are under <space>t below. See plugins/neotest/README.md.
;; coverage: port of nvim-coverage, runs tests with coverage and tints covered / uncovered lines.
;; Keys are <space>tc* below. See plugins/coverage/README.md.
;; coverage-statusline (below) feeds the moka statusline.
(lazy-require "plugins/neotest/neotest.scm"
  test-nearest test-file test-all test-last test-stop test-summary test-output test-output-last neotest-configure!)
(lazy-require "plugins/coverage/coverage.scm"
  coverage-run coverage-stop coverage-next coverage-prev coverage-load coverage-toggle coverage-clear coverage-summary coverage-configure!)
;; Called on every redraw: returns "" until coverage has loaded, instead of loading it.
(lazy-passive "plugins/coverage/coverage.scm" coverage-statusline "")
;; Workspace name and the buffer's folder ("demo:backend"), "" until a workspace is open.
(lazy-passive "plugins/multiroot/multiroot.scm" workspace-statusline "")

;; moka.hx: statusline on the last screen row (below terminals, like Neovim's global statusline).
;; Helix's own statusline row is blanked, so bottom terminals cover it.
(require "moka/moka.scm")
(moka-configure!
 #:row-offset 1
 #:transparent? #t
 #:sections (list (moka-section (list (moka-segment 'mode) (moka-segment 'file) (moka-segment workspace-statusline)) #:align 'left #:gap 2)
                  (moka-section (list (moka-segment coverage-statusline)
                                      (moka-segment 'git-branch)
                                      (moka-segment 'lsp)
                                      (moka-segment 'position))
                                #:align 'right
                                #:gap 2)))
(moka-enable!)
;; Keep the statusline out of the neotest summary panel's way (runs when neotest first loads).
(lazy-on-load "plugins/neotest/neotest.scm"
              "(require \"moka/moka.scm\")"
              "(neotest-configure! #:on-panel-resize moka-set-forest-clip!)")
(set-terminal-cover-statusline! #t)

;; lazygit.hx: lazygit in a floating terminal, reloads buffers on quit.
;; Keymaps live in helix.scm.
(require "lazygit/lazygit.scm")

;; sidekick.scm: AI CLIs (claude, kiro, opencode, gemini) docked on the right.
;; Keys are under <space>a in config.toml.
(require "plugins/sidekick.scm")

;; tmux.scm: when Helix runs inside tmux, terminals, lazygit, sidekick and workspace
;; terminals become tmux panes (bin/hx-tmux). Outside tmux they use steel-pty as above.
(require "plugins/tmux.scm")

;; fresco.hx: auto-reload buffers when files change on disk (skips unsaved buffers).
(require "fresco/fresco.scm")
(fresco-start!)

;; scooter.hx: project-wide search and replace (:scooter), bound to <space>sr in helix.scm.
(lazy-require "scooter/scooter.scm" scooter)

;; multiroot.hx: VSCode-style multi-root workspaces (see plugins/multiroot/README.md).
;; Reads .nvim-workspace.json, so the same file works with multiroot.nvim.
(lazy-require "plugins/multiroot/multiroot.scm"
  workspace-open workspace-close workspace-reload workspace-edit workspace-create workspace-add-folder workspace-remove-folder workspace-list workspace-recent workspace-detect workspace-folder workspace-files workspace-grep workspace-git workspace-term workspace-term-list workspace-task workspace-task-list workspace-stack workspace-stack-list workspace-save-session workspace-load-session workspace-sync-lsp
  workspace-cmd workspace-cmd-list workspace-prune-recent workspace-configure!)
;; The JSON schema for .nvim-workspace.json is registered in languages.toml
;; (vscode-json-language-server.config.json.schemas).

;; mini-files: port of mini.files (columns, preview, edit-to-manipulate). Bound to <space>e / <space>E
;; in config.toml; press g? inside it for keys. See plugins/mini-files/README.md.
(lazy-require "plugins/mini-files/mini-files.scm"
  mini-files-open mini-files-open-root mini-files-close mini-files-configure!)

;; git-blame: port of git-blame.nvim, blame for the cursor line at the end of the line.
;; See plugins/git-blame/README.md.
(require "plugins/git-blame/git-blame.scm")

;; spider: port of nvim-spider, subword w/e/b. Bound to W / e / b in helix.scm.
;; See plugins/spider/README.md.
(lazy-require "plugins/spider/spider.scm"
  spider-w spider-e spider-b spider-ge)

;; mini-diff: port of the mini.diff overlay, tints lines that differ from git's index.
;; Bound to <space>go, ]h and [h below. See plugins/mini-diff/README.md.
(lazy-require "plugins/mini-diff/mini-diff.scm"
  mini-diff-toggle mini-diff-next mini-diff-prev mini-diff-refresh mini-diff-configure! mini-diff-compare!)

;; diffview: port of diffview.nvim, a file panel on the left (<space>gd), side-by-side diffs,
;; merge conflict tint and per-region resolution, file history. Keys are under <space>g below.
;; See plugins/diffview/README.md.
(lazy-require "plugins/diffview/diffview.scm"
  diffview-open diffview-close diffview-toggle-files diffview-focus-files diffview-history diffview-refresh diffview-conflict-ours diffview-conflict-theirs diffview-conflict-both diffview-conflict-none diffview-conflict-base diffview-conflict-next diffview-conflict-prev diffview-stage-file diffview-unstage-file diffview-restore-file diffview-configure!)
;; Its merge-conflict tint must still work on files you open, so load it when a file has markers.
(lazy-load-on-text "plugins/diffview/diffview.scm" "<<<<<<<")

;; gh-actions: a VSCode-style GitHub Actions panel on the right (<space>gA): workflows, runs,
;; jobs, logs, re-run, dispatch, secrets and variables through the gh CLI. Keys are under
;; <space>g below. See plugins/gh-actions/README.md.
(lazy-require "plugins/gh-actions/gh-actions.scm"
  gh-actions-toggle gh-actions-open gh-actions-close gh-actions-refresh gh-actions-runs gh-actions-logs gh-actions-dispatch gh-actions-secrets gh-actions-variables gh-actions-rerun gh-actions-configure!)


;; gcp: a Google Cloud panel on the right (<space>og): APIs & services, API keys, service accounts
;; (keys, roles), secrets and resources of the active project, plus project switching, through the
;; gcloud CLI. Every other key is inside the panel (? lists them). See plugins/gcp/README.md.
(lazy-require "plugins/gcp/gcp.scm" gcp-toggle gcp-configure!)

;; cloudflare: a Cloudflare panel on the right (<space>oc): API tokens, Workers and Pages config
;; per environment (variables, secrets, settings), KV, R2, D1, zones and DNS, tunnels and
;; accounts, through the Cloudflare API with an API token (CLOUDFLARE_API_TOKEN). Every other key
;; is inside the panel (? lists them). See plugins/cloudflare/README.md.
(lazy-require "plugins/cloudflare/cloudflare.scm" cf-toggle cf-configure!)


;; Keybindings. They live here, after the plugins are required, so the key menu shows each
;; command's doc (helix.scm runs before the plugins exist and would show "Undocumented").
(require "helix/keymaps.scm")

(keymap (global)
        (normal (space ;; Same keys as multiroot.nvim (lua/plugins/multiroot.lua). The picker
                       ;; keys fall back to Helix's own file picker / grep / lazygit
                       ;; when no workspace is open.
                       (space ":workspace-files")
                       ;; <leader>e / <leader>E: mini-files at the current file / workspace root
                       (e ":mini-files-open")
                       (E ":mini-files-open-root")
                       (/ ":workspace-grep")
                       (m (o ":workspace-open")
                          (r ":workspace-recent")
                          (c ":workspace-close")
                          (a ":workspace-add-folder")
                          (i ":workspace-list")
                          (t ":workspace-term")
                          (x ":workspace-task")
                          (s ":workspace-stack")
                          (p ":workspace-cmd")
                          (e ":workspace-edit")
                          (l ":workspace-reload"))
                       (g (g ":workspace-git") (G ":git-open-here") (o ":mini-diff-toggle"))
                       ;; <leader>ft: toggle the bottom terminal, <leader>fT: another one
                       (s (r ":scooter"))
                       (f (t ":term-toggle") (T ":term-new") (+ ":term-grow") (- ":term-shrink"))
                       ;; <leader>a*: sidekick.nvim keys. Inside a CLI: Ctrl-Esc hides it,
                       ;; Shift-Tab returns focus to the editor.
                       (a (a ":sidekick-toggle")
                          (d ":sidekick-close")
                          (t ":sidekick-send-this")
                          (f ":sidekick-send-file")
                          (v ":sidekick-send-selection")
                          (c ":sidekick-claude")
                          (k ":sidekick-kiro")
                          (o ":sidekick-opencode")
                          (g ":sidekick-gemini")
                          (b ":sidekick-freebuff")
                          (p (e ":sidekick-prompt-explain")
                             (f ":sidekick-prompt-fix")
                             (r ":sidekick-prompt-review")
                             (t ":sidekick-prompt-tests")
                             (o ":sidekick-prompt-optimize")
                             (d ":sidekick-prompt-document")
                             (R ":sidekick-prompt-refactor"))))
                ;; Alt-j / Alt-l: focus the bottom / right terminal. Inside a terminal, Alt-h/j/k/l
                ;; move between panes and back to the editor; Alt-arrows resize.
                (A-j ":term-focus-down")
                (A-l ":term-focus-right")
                ;; Ctrl-/ toggles the terminal, like LazyVim. Inside it, Ctrl-Esc hides it.
                (C-/ ":term-toggle")
                ;; tmux sends Ctrl-/ as Ctrl-_, which Helix reads as Ctrl-7
                (C-7 ":term-toggle"))
        (select (space (a (t ":sidekick-send-this")
                          (v ":sidekick-send-selection")
                          (p (e ":sidekick-prompt-explain")
                             (f ":sidekick-prompt-fix")
                             (r ":sidekick-prompt-review")
                             (t ":sidekick-prompt-tests")
                             (o ":sidekick-prompt-optimize")
                             (d ":sidekick-prompt-document")
                             (R ":sidekick-prompt-refactor"))))))

;; spider (plugins/spider): subword w / e / b, same keys as lua/plugins/nvim-spider.lua
(keymap (global)
        (normal (W ":spider-w") (e ":spider-e") (b ":spider-b"))
        (select (W ":spider-w") (e ":spider-e") (b ":spider-b")))

;; neotest (plugins/neotest) and nvim-coverage (plugins/coverage), LazyVim's <leader>t keys.
(keymap (global)
        (normal (space (t (r ":test-nearest")
                          (t ":test-file")
                          (T ":test-all")
                          (l ":test-last")
                          (s ":test-summary")
                          (o ":test-output")
                          (O ":test-output-last")
                          (S ":test-stop")
                          (c (r ":coverage-run")
                             (S ":coverage-stop")
                             (l ":coverage-load")
                             (t ":coverage-toggle")
                             (s ":coverage-summary")
                             (c ":coverage-clear"))))
                ;; ]u / [u: next / previous uncovered lines, like ]d / [d for diagnostics
                ("]" (u ":coverage-next"))
                ("[" (u ":coverage-prev"))))

;; mini-diff (plugins/mini-diff): <leader>go toggles the overlay, ]h / [h jump between hunks
(keymap (global)
        (normal ("]" (h ":mini-diff-next"))
                ("[" (h ":mini-diff-prev"))))

;; diffview (plugins/diffview): <leader>g keys next to the workspace git ones, ]x / [x jump between
;; merge conflicts. The panel reads its own keys, see plugins/diffview/keys.scm.
(keymap (global)
        (normal (space (g (d ":diffview-open")
                          (D ":diffview-close")
                          (h ":diffview-history")
                          (f ":diffview-focus-files")
                          (t ":diffview-toggle-files")
                          (c (o ":diffview-conflict-ours")
                             (t ":diffview-conflict-theirs")
                             (b ":diffview-conflict-both")
                             (n ":diffview-conflict-none")
                             (B ":diffview-conflict-base"))
                          (s ":diffview-stage-file")
                          (u ":diffview-unstage-file")
                          (x ":diffview-restore-file")))
                ("]" (x ":diffview-conflict-next"))
                ("[" (x ":diffview-conflict-prev"))))

;; gh-actions (plugins/gh-actions): <leader>gA toggles the panel on the right, <leader>gr* are
;; shortcuts into it. The panel reads its own keys, see plugins/gh-actions/keys.scm.
(keymap (global)
        (normal (space (g (A ":gh-actions-toggle")
                          (r (r ":gh-actions-runs")
                             (l ":gh-actions-logs")
                             (d ":gh-actions-dispatch")
                             (R ":gh-actions-rerun")
                             (s ":gh-actions-secrets")
                             (v ":gh-actions-variables")
                             (o ":gh-actions-open")
                             (f ":gh-actions-refresh")
                             (c ":gh-actions-close"))))))

;; gcp (plugins/gcp): <leader>og, and cloudflare (plugins/cloudflare): <leader>oc, toggle their
;; panels on the right. Each panel reads its own keys, see its keys.scm.
(keymap (global) (normal (space (o (g ":gcp-toggle") (c ":cf-toggle")))))
