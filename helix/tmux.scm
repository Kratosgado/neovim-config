;; tmux.scm: run Helix's terminals as tmux panes when Helix is started inside tmux.
;;
;; Outside tmux everything falls back to steel-pty (the embedded terminals), so the same
;; keys work in both. tmux does the splitting, resizing, borders and focus; panes keep
;; running while hidden and survive a Helix crash or :config-reload.
;;
;; The pane logic is in bin/hx-tmux. Used by:
;;   - the shell terminals (<space>ft, <space>fT, C-/)  -> term-toggle, term-new
;;   - lazygit (<space>gG)                               -> git-open, git-open-here
;;   - sidekick.scm and multiroot.scm                    -> the tmux-* helpers below
;;
;; Focus keys (Alt-hjkl, Ctrl-/ inside a pane) come from tmux-hx.conf, sourced by tmux.conf.
;; Panes are killed when Helix exits (a watcher started by bin/hx-tmux). Debug log: $TMPDIR/hx-tmux.log.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "steel-pty/term.scm")
(require (only-in "lazygit/lazygit.scm" lazygit-open lazygit-open-here))

(provide tmux-active?
         tmux-show!
         tmux-toggle!
         tmux-hide!
         tmux-kill!
         tmux-kill-prefix!
         tmux-exists?
         tmux-visible?
         tmux-send!
         term-toggle
         term-new
         term-focus-down
         term-focus-right
         term-grow
         term-shrink
         git-open
         git-open-here)

(define *bottom-size* "30%")
(define *right-size* "40%")

(define (getenv name)
  (with-handler (lambda (_) #f) (env-var name)))

(define *script* (string-append (or (getenv "HOME") "") "/.config/helix/bin/hx-tmux"))

;; True when Helix runs inside tmux and the helper script exists.
(define (tmux-active?)
  (let ([v (getenv "TMUX")])
    (and (string? v) (not (equal? v "")) (which "tmux") (path-exists? *script*) #true)))

;; Run bin/hx-tmux with `args`, output discarded. Returns the exit code when `wait?`.
(define (run-script! args wait?)
  (with-handler (lambda (_) 1)
    (let* ([c (command "sh"
                       (append (list "-c" "exec \"$@\" >/dev/null 2>&1 </dev/null" "sh" *script*) args))]
           [child (Ok->value (spawn-process c))])
      (if wait?
          (let ([r (wait child)]) (if (Ok? r) (Ok->value r) 1))
          0))))

;; Roles are matched with awk on spaces-free fields.
(define (safe-role role)
  (string-replace (string-replace role " " "_") "|" "_"))

(define (size-of layout)
  (if (equal? layout "right") *right-size* *bottom-size*))

;; Show (or reveal, or start) the pane `role`. `argv` is the program and its arguments.
(define (tmux-show! role layout dir argv)
  (run-script! (append (list "show" (safe-role role) layout (size-of layout) dir) argv) #false))

;; Like tmux-show!, but hides the pane when it is already beside Helix.
(define (tmux-toggle! role layout dir argv)
  (run-script! (append (list "toggle" (safe-role role) layout (size-of layout) dir) argv) #false))

(define (tmux-hide! role) (run-script! (list "hide" (safe-role role)) #true))
(define (tmux-kill! role) (run-script! (list "kill" (safe-role role)) #true))
(define (tmux-kill-prefix! prefix) (run-script! (list "kill-prefix" (safe-role prefix)) #true))
(define (tmux-exists? role) (equal? 0 (run-script! (list "exists" (safe-role role)) #true)))
(define (tmux-visible? role) (equal? 0 (run-script! (list "visible" (safe-role role)) #true)))

;; Paste `text` into the pane without pressing Enter.
(define (tmux-send! role text)
  (run-script! (list "send" (safe-role role) text) #true))

;;; --- shell terminals ---------------------------------------------------------------------------

(define *shell-count* 1)

(define (shell-argv)
  (list (or (getenv "SHELL") "/bin/bash") "-i"))

(define (shell-dir) (helix-find-workspace))

(define (shell-role n) (string-append "shell-" (int->string n)))

;;@doc
;; Toggle the bottom terminal (a tmux pane when inside tmux)
(define (term-toggle)
  (if (tmux-active?)
      (tmux-toggle! (shell-role 1) "bottom" (shell-dir) (shell-argv))
      (toggle-term)))

;;@doc
;; Open another terminal next to the bottom one
(define (term-new)
  (if (tmux-active?)
      (begin
        (set! *shell-count* (+ *shell-count* 1))
        (tmux-show! (shell-role *shell-count*) "bottom" (shell-dir) (shell-argv)))
      (new-term)))

;;@doc
;; Focus the pane below the editor
(define (term-focus-down)
  (if (tmux-active?)
      (run-script! (list "focus" "down") #false)
      (terminal-focus-down)))

;;@doc
;; Focus the pane right of the editor
(define (term-focus-right)
  (if (tmux-active?)
      (run-script! (list "focus" "right") #false)
      (terminal-focus-right)))

;;@doc
;; Make the terminal pane bigger
(define (term-grow)
  (if (tmux-active?)
      (run-script! (list "resize" "grow") #false)
      (terminal-grow)))

;;@doc
;; Make the terminal pane smaller
(define (term-shrink)
  (if (tmux-active?)
      (run-script! (list "resize" "shrink") #false)
      (terminal-shrink)))

;;; --- lazygit -------------------------------------------------------------------------------------

(define *editlist* (string-append (trim-end-matches (or (getenv "TMPDIR") "/tmp") "/") "/lazygit-hx/editlist"))

;; Open every file lazygit queued with `e`, then clear the list.
(define (drain-editlist!)
  (when (path-exists? *editlist*)
    (let ([contents (with-handler (lambda (_) "")
                      (let* ([p (open-input-file *editlist*)]
                             [s (read-port-to-string p)])
                        (close-input-port p)
                        s))])
      (for-each (lambda (entry) (unless (equal? entry "") (with-handler (lambda (_) void) (helix.open entry))))
                (split-many contents "\n"))
      (with-handler (lambda (_) void) (delete-file! *editlist*)))))

;; lazygit in a popup. Helix waits for it, then reloads buffers and opens queued files.
(define (lazygit-popup! dir)
  (if (which "lazygit")
      (begin
        (run-script! (list "lazygit" dir) #true)
        (with-handler (lambda (_) void) (helix.reload-all))
        (with-handler (lambda (_) void) (helix.lsp-restart))
        (drain-editlist!))
      (set-status! "lazygit: binary not found on PATH")))

(define (parent-of path)
  (trim-end-matches path (string-append (path-separator) (file-name path))))

;;@doc
;; Open lazygit at the project root
(define (git-open)
  (if (tmux-active?)
      (lazygit-popup! (helix-find-workspace))
      (lazygit-open)))

;;@doc
;; Open lazygit at the current file
(define (git-open-here)
  (if (tmux-active?)
      (let ([path (editor-document->path (editor->doc-id (editor-focus)))])
        (lazygit-popup! (if (string? path) (parent-of path) (helix-find-workspace))))
      (lazygit-open-here)))
