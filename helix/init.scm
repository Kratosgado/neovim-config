;; Steel plugins. Packages are installed with forge into ~/.local/share/steel/cogs:
;;   forge pkg install --git https://github.com/mattwparas/vim.hx.git
;;   forge pkg install --git https://github.com/bojohnson5/lazygit.hx
;; then re-apply local fixes: ~/.config/helix/patches/apply.sh
(require "helix/keymaps.scm")

;; vim.hx: Vim motions and operators (dd, cw, ciw, V, ...)
(require "vim-hx/init.scm")
(set-vim-keybindings!)

;; steel-pty (pulled in by lazygit.hx): terminals.
;; Shells dock at the bottom like LazyVim's terminal; lazygit stays a 90% float.
(require "steel-pty/term.scm")
(set-default-shell! "/usr/bin/bash")
(set-terminal-fraction 9/10)
(set-shell-terminal-layout! 'bottom)
(set-terminal-layout-fraction! 'bottom 3/10)
(set-terminal-layout-fraction! 'right 4/10)

;; lazygit.hx: lazygit in a floating terminal, reloads buffers on quit.
;; Required before the keymap so the space menu picks up the docstrings.
(require "lazygit/lazygit.scm")

;; sidekick.scm: AI CLIs (claude, kiro, opencode, gemini) docked on the right.
;; Keys are under <space>a in config.toml.
(require "sidekick.scm")

(keymap (global)
        (normal (space (g (g ":lazygit-open") (G ":lazygit-open-here"))
                       ;; <leader>ft: toggle the bottom terminal, <leader>fT: another one
                       (f (t ":toggle-term") (T ":new-term"))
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
                ;; Ctrl-/ toggles the terminal, like LazyVim. Inside it, Ctrl-Esc hides it.
                (C-/ ":toggle-term"))
        (select (space (a (t ":sidekick-send-this")
                          (v ":sidekick-send-selection")
                          (p (e ":sidekick-prompt-explain")
                             (f ":sidekick-prompt-fix")
                             (r ":sidekick-prompt-review")
                             (t ":sidekick-prompt-tests")
                             (o ":sidekick-prompt-optimize")
                             (d ":sidekick-prompt-document")
                             (R ":sidekick-prompt-refactor"))))))
