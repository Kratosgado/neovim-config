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

;; moka.hx: statusline on the last screen row (below terminals, like Neovim's global statusline).
;; Helix's own statusline row is blanked, so bottom terminals cover it.
(require "moka/moka.scm")
(moka-configure!
 #:row-offset 1
 #:transparent? #t
 #:sections (list (moka-section (list (moka-segment 'mode) (moka-segment 'file)) #:align 'left #:gap 2)
                  (moka-section (list (moka-segment 'git-branch)
                                      (moka-segment 'lsp)
                                      (moka-segment 'position))
                                #:align 'right
                                #:gap 2)))
(moka-enable!)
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
(require "scooter/scooter.scm")

;; multiroot.hx: VSCode-style multi-root workspaces (see plugins/multiroot/README.md).
;; Reads .nvim-workspace.json, so the same file works with multiroot.nvim.
(require "plugins/multiroot/multiroot.scm")

;; mini-files: port of mini.files (columns, preview, edit-to-manipulate). Bound to <space>e / <space>E
;; in config.toml; press g? inside it for keys. See plugins/mini-files/README.md.
(require "plugins/mini-files/mini-files.scm")

;; git-blame: port of git-blame.nvim, blame for the cursor line at the end of the line.
;; See plugins/git-blame/README.md.
(require "plugins/git-blame/git-blame.scm")

;; spider: port of nvim-spider, subword w/e/b. Bound to W / e / b in helix.scm.
;; See plugins/spider/README.md.
(require "plugins/spider/spider.scm")
