;; Keybindings. Plugins are required and configured in init.scm.
(require "helix/keymaps.scm")

(keymap (global)
        (normal (space ;; Same keys as multiroot.nvim (lua/plugins/multiroot.lua). The picker
                       ;; keys fall back to Helix's own file picker / grep / lazygit
                       ;; when no workspace is open.
                       (space ":workspace-files")
                       (/ ":workspace-grep")
                       (m (o ":workspace-open")
                          (r ":workspace-recent")
                          (c ":workspace-close")
                          (a ":workspace-add-folder")
                          (i ":workspace-list")
                          (t ":workspace-term")
                          (x ":workspace-task")
                          (s ":workspace-stack")
                          (e ":workspace-edit")
                          (l ":workspace-reload"))
                       (g (g ":workspace-git") (G ":git-open-here"))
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
