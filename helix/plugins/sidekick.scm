;; sidekick.scm: sidekick.nvim-style AI CLI sessions inside Helix.
;;
;; Each CLI runs in a steel-pty terminal docked on the right that keeps running while hidden,
;; so toggling it brings back the same session. Inside tmux (see tmux.scm) each CLI is a
;; tmux pane on the right instead, hidden panes are parked in a stash session. "Send" commands paste a file
;; reference (and optionally the selection) into the CLI without pressing Enter.
;;
;; Needs the steel-pty patch in patches/steel-pty.patch (docked layouts, show-term,
;; hide-term and the Terminal accessors). Run patches/apply.sh after reinstalling steel-pty.
;;
;; Inside a CLI: Ctrl-Esc hides it, Shift-Tab gives focus back to the editor
;; (the CLI stays on screen until you toggle it).

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require "steel-pty/term.scm")
(require "plugins/tmux.scm")

(require-builtin helix/core/text)

(#%require-dylib "libsteel_pty" (only-in pty-process-send-command))

(provide sidekick-toggle
         sidekick-claude
         sidekick-kiro
         sidekick-opencode
         sidekick-gemini
         sidekick-freebuff
         sidekick-prompt-explain
         sidekick-prompt-fix
         sidekick-prompt-review
         sidekick-prompt-tests
         sidekick-prompt-optimize
         sidekick-prompt-document
         sidekick-prompt-refactor
         sidekick-close
         sidekick-send-this
         sidekick-send-file
         sidekick-send-selection
         sidekick-prompt)

;; name -> (program args ...)
(define *tools*
  (list (list "claude" "claude")
        (list "kiro" "kiro-cli")
        (list "opencode" "opencode")
        (list "freebuff" "freebuff")
        (list "gemini" "gemini")))

(define *default-tool* "claude")

;; Time a freshly started CLI gets to draw its input box before we paste into it.
(define *startup-delay-ms* 2000)

;; name -> Terminal
(define *sessions* (hash))
(define *last-tool* #f)

(define (tool-command name)
  (let ([entry (assoc name *tools*)]) (if entry (cdr entry) #f)))

(define (session name)
  (hash-try-get *sessions* name))

(define (visible? term)
  (unbox (Terminal-active term)))

;; Name of the session currently on screen, if any.
(define (tool-role name) (string-append "sidekick-" name))

(define (visible-tool)
  (if (tmux-active?)
      (let loop ([names (map car *tools*)])
        (cond
          [(null? names) #f]
          [(tmux-visible? (tool-role (car names))) (car names)]
          [else (loop (cdr names))]))
      (let loop ([names (hash-keys->list *sessions*)])
        (cond
          [(null? names) #f]
          [(visible? (session (car names))) (car names)]
          [else (loop (cdr names))]))))

(define (hide-session! term)
  (hide-term term))

(define (hide-others! name)
  (let ([other (visible-tool)])
    (when (and other (not (equal? other name)))
      (if (tmux-active?)
          (tmux-hide! (tool-role other))
          (hide-session! (session other))))))

(define (start-session! name)
  (define cmd (tool-command name))
  (cond
    [(not cmd) (set-status! (string-append "sidekick: unknown tool " name)) #f]
    [(not (which (car cmd))) (set-status! (string-append "sidekick: " (car cmd) " is not installed")) #f]
    [else
     ;; Dock on the right, like sidekick.nvim
     (set-terminal-layout! (string-append "sidekick-" name) 'right)
     (define term
       ;; Pass the absolute path: with a bare name, portable-pty looks in the cwd first,
       ;; so a directory called "claude" in the project would shadow the binary.
       (open-program-in-terminal/args (string-append "sidekick-" name)
                                      (which (car cmd))
                                      (cdr cmd)
                                      (helix-find-workspace)
                                      (lambda ()
                                        (set! *sessions* (hash-remove *sessions* name)))))
     (set! *sessions* (hash-insert *sessions* name term))
     term]))

;; Show (and focus) a tool's session, starting it if needed.
;; Calls (on-ready term) once the CLI can take input.
(define (show-tool-tmux! name on-ready)
  (define cmd (tool-command name))
  (cond
    [(not cmd) (set-status! (string-append "sidekick: unknown tool " name))]
    [(not (which (car cmd))) (set-status! (string-append "sidekick: " (car cmd) " is not installed"))]
    [else
     (hide-others! name)
     (set! *last-tool* name)
     (let ([fresh? (not (tmux-exists? (tool-role name)))])
       (tmux-show! (tool-role name) "right" (helix-find-workspace) (cons (which (car cmd)) (cdr cmd)))
       (if fresh?
           (enqueue-thread-local-callback-with-delay *startup-delay-ms* (lambda () (on-ready #f)))
           (on-ready #f)))]))

(define (show-tool! name on-ready)
  (if (tmux-active?)
      (show-tool-tmux! name on-ready)
      (show-tool-pty! name on-ready)))

(define (show-tool-pty! name on-ready)
  (hide-others! name)
  (set! *last-tool* name)
  (define existing (session name))
  (if existing
      (begin
        (show-term existing)
        (on-ready existing))
      (let ([term (start-session! name)])
        (when term
          (enqueue-thread-local-callback-with-delay *startup-delay-ms* (lambda () (on-ready term)))))))

(define (current-tool)
  (or (visible-tool) *last-tool* *default-tool*))

;; Usage: :sidekick-toggle [claude|kiro|opencode|freebuff|gemini]
;;@doc
;; Toggle the AI CLI (visible or last used)
(define (sidekick-toggle . args)
  (define name (if (null? args) (current-tool) (car args)))
  (define term (session name))
  (cond
    [(tmux-active?)
     (if (tmux-visible? (tool-role name))
         (tmux-hide! (tool-role name))
         (show-tool! name (lambda (_) void)))]
    [(and term (visible? term)) (hide-session! term)]
    [else (show-tool! name (lambda (_) void))]))

;; One command per tool so each key gets its own label in the space menu.

;;@doc
;; Toggle Claude Code
(define (sidekick-claude)
  (sidekick-toggle "claude"))

;;@doc
;; Toggle Kiro
(define (sidekick-kiro)
  (sidekick-toggle "kiro"))

;;@doc
;; Toggle opencode
(define (sidekick-opencode)
  (sidekick-toggle "opencode"))

;;@doc
;; Toggle Gemini
(define (sidekick-gemini)
  (sidekick-toggle "gemini"))

;;@doc
;; Toggle freebuff
(define (sidekick-freebuff)
  (sidekick-toggle "freebuff"))

;;@doc
;; Close the AI CLI session
(define (sidekick-close)
  (define name (current-tool))
  (define term (session name))
  (if (tmux-active?)
      (if (tmux-exists? (tool-role name))
          (tmux-kill! (tool-role name))
          (set-status! "sidekick: no session to close"))
  (if term
      (begin
        (when (visible? term)
          (hide-session! term))
        (stop-session! term)
        (set! *sessions* (hash-remove *sessions* name)))
      (set-status! "sidekick: no session to close"))))

(define (stop-session! term)
  ;; Ctrl-D twice ends most CLIs; the pty loop then removes the terminal.
  (pty-process-send-command (Terminal-*pty-process* term) "\x03;")
  (pty-process-send-command (Terminal-*pty-process* term) "\x04;\x04;"))

;; Paste text into the current tool with bracketed paste, so newlines don't submit.
(define (send-text! text)
  (show-tool! (current-tool)
              (lambda (term)
                (if (tmux-active?)
                    (tmux-send! (tool-role (current-tool)) text)
                    (pty-process-send-command (Terminal-*pty-process* term)
                                              (string-append "\x1b;[200~" text "\x1b;[201~"))))))

;; Path of the focused buffer, relative to Helix's working directory.
(define (current-path)
  (define path (editor-document->path (editor->doc-id (editor-focus))))
  (define cwd (string-append (helix.static.get-helix-cwd) "/"))
  (cond
    [(not (string? path)) #f]
    [(starts-with? path cwd) (substring path (string-length cwd) (string-length path))]
    [else path]))

;; 1-based (start end) line numbers of the primary selection.
(define (selection-lines)
  (define text (editor->text (editor->doc-id (editor-focus))))
  (define r (helix.static.selection->primary-range (helix.static.current-selection-object)))
  (define from (helix.static.range->from r))
  (define to (helix.static.range->to r))
  ;; A selection ending right after a newline belongs to the previous line.
  (define last (if (> to from) (- to 1) from))
  (list (+ 1 (rope-char->line text from)) (+ 1 (rope-char->line text last))))

(define (range-ref path lines)
  (define start (int->string (car lines)))
  (define end (int->string (cadr lines)))
  (if (equal? start end)
      (string-append "@" path ":L" start)
      (string-append "@" path ":L" start "-L" end)))

;; Text of the primary selection.
(define (selection-text)
  (define text (editor->text (editor->doc-id (editor-focus))))
  (define r (helix.static.selection->primary-range (helix.static.current-selection-object)))
  (trim-end-matches (rope->string (rope->slice text (helix.static.range->from r) (helix.static.range->to r)))
                    "\n"))

;; Run (f path) when the focused buffer has a file path.
(define (with-path f)
  (define path (current-path))
  (if path
      (f path)
      (set-status! "sidekick: buffer has no file path")))

;;@doc
;; Send this line to the AI CLI
(define (sidekick-send-this)
  (with-path (lambda (path)
               (define line (car (selection-lines)))
               (send-text! (string-append (range-ref path (list line line)) " ")))))

;;@doc
;; Send this file to the AI CLI
(define (sidekick-send-file)
  (with-path (lambda (path) (send-text! (string-append "@" path " ")))))

;;@doc
;; Send the selection to the AI CLI
(define (sidekick-send-selection)
  (with-path (lambda (path)
               (define text (selection-text))
               (send-text! (string-append (range-ref path (selection-lines)) "\n```\n" text "\n```\n")))))

;; kind -> prompt prefix. Each has a command below, bound under <space>ap in init.scm.
(define *prompts*
  (list (list "explain" "Explain ")
        (list "fix" "Fix the diagnostics in ")
        (list "review" "Review for bugs and readability: ")
        (list "tests" "Write tests for ")
        (list "optimize" "Optimize ")
        (list "document" "Add documentation comments to ")
        (list "refactor" "Refactor to be simpler: ")))

;;@doc
;; Send a canned prompt with the selection's line range.
;; :sidekick-prompt <explain|fix|review|tests|optimize|document|refactor>
(define (sidekick-prompt kind)
  (define entry (assoc kind *prompts*))
  (if entry
      (with-path (lambda (path) (send-text! (string-append (cadr entry) (range-ref path (selection-lines))))))
      (set-status! (string-append "sidekick: unknown prompt " kind))))

;;@doc
;; Prompt: explain the selection
(define (sidekick-prompt-explain)
  (sidekick-prompt "explain"))

;;@doc
;; Prompt: fix diagnostics
(define (sidekick-prompt-fix)
  (sidekick-prompt "fix"))

;;@doc
;; Prompt: review for bugs
(define (sidekick-prompt-review)
  (sidekick-prompt "review"))

;;@doc
;; Prompt: write tests
(define (sidekick-prompt-tests)
  (sidekick-prompt "tests"))

;;@doc
;; Prompt: optimize
(define (sidekick-prompt-optimize)
  (sidekick-prompt "optimize"))

;;@doc
;; Prompt: add documentation
(define (sidekick-prompt-document)
  (sidekick-prompt "document"))

;;@doc
;; Prompt: refactor
(define (sidekick-prompt-refactor)
  (sidekick-prompt "refactor"))
