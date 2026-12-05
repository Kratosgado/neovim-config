;; multiroot.hx: VSCode-style multi-root workspaces for Helix (Steel plugin system).
;;
;; Port of multiroot.nvim. Reads the same `.nvim-workspace.json` file, so one workspace
;; file can drive both editors. See plugins/multiroot/README.md for what is and isn't supported.
;;
;; Needs the Steel fork of Helix with steel-pty (terminals).
;; Load it from init.scm:
;;
;;   (require "plugins/multiroot/multiroot.scm")

(require "helix/editor.scm")
(require "helix/misc.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require "steel-pty/term.scm")
(require "plugins/multiroot/json.scm")
(require "plugins/multiroot/util.scm")
(require (only-in "ui-utils.hx/picker.scm" make-picker show-picker!))
(require "plugins/tmux.scm")

(#%require-dylib "libsteel_pty" (only-in pty-process-send-command))

(provide workspace-open
         workspace-close
         workspace-reload
         workspace-edit
         workspace-create
         workspace-add-folder
         workspace-remove-folder
         workspace-list
         workspace-recent
         workspace-detect
         workspace-folder
         workspace-files
         workspace-grep
         workspace-git
         workspace-term
         workspace-term-list
         workspace-task
         workspace-task-list
         workspace-stack
         workspace-stack-list
         workspace-save-session
         workspace-load-session
         workspace-sync-lsp)

;;; --- configuration ---------------------------------------------------------

(define *workspace-file* ".nvim-workspace.json")
(define *hook-timeout* 30) ; seconds, needs `timeout` from coreutils
(define *max-recent* 30)
(define *keys* '("name" "folders" "terminals" "tasks" "stacks"))

;;; --- state -------------------------------------------------------------------

;; Active workspace: (hash "file" "dir" "name" "folders" "raw") or #f.
(define *ws* #f)
;; full terminal name -> Terminal
(define *terms* (hash))
(define *task-counter* 0)

;;; --- small helpers -----------------------------------------------------------

(define (getenv name)
  (with-handler (lambda (_) #f) (env-var name)))

(define (say msg) (set-status! (string-append "workspace: " msg)))
(define (complain msg) (set-error! (string-append "workspace: " msg)))

(define (cwd) (helix.static.get-helix-cwd))

;; Filterable list picker. `choices` is a list of (label . thunk); Enter runs the thunk.
(define (pick! name title choices)
  (show-picker! (make-picker #:name name
                             #:items choices
                             #:item-label car
                             #:filter? #t
                             #:title title
                             #:instructions "type to filter   Enter: pick   Esc: cancel"
                             #:close-mode 'pop
                             #:on-accept (lambda (choice) ((cdr choice)))
                             #:empty-message "Nothing to pick"))
  void)

(define (data-dir)
  (let* ([xdg (getenv "XDG_DATA_HOME")]
         [base (if (and (string? xdg) (not (equal? xdg ""))) xdg (string-append (getenv "HOME") "/.local/share"))])
    (string-append base "/helix-multiroot")))

(define (ensure-dir! d)
  (with-handler (lambda (_) void)
    (unless (path-exists? d) (create-directory! d))))

(define (read-file path)
  (with-handler (lambda (_) #f)
    (let* ([p (open-input-file path)]
           [s (read-port-to-string p)])
      (close-input-port p)
      s)))

(define (write-file! path content)
  (let ([p (open-output-file path #:exists 'truncate)])
    (write-string content p)
    (close-output-port p)))

(define (lines-of text)
  (filter (lambda (l) (not (equal? l ""))) (split-many (or text "") "\n")))

(define (basename p) (file-name p))

(define (current-file)
  (let ([p (editor-document->path (editor->doc-id (editor-focus)))])
    (if (string? p) p #f)))

(define (ws-field key default)
  (if *ws* (json-ref (hash-ref *ws* "raw") key default) default))

(define (ws-folders) (if *ws* (hash-ref *ws* "folders") '()))

(define (require-ws!)
  (if *ws* #true (begin (complain "no active workspace (:workspace-open)") #false)))

(define (change-dir! dir)
  (with-handler (lambda (e) (complain (string-append "cannot cd to " dir)))
    (helix.change-current-directory dir)))

;;; --- folders -----------------------------------------------------------------

;; Folder named by `arg` (index, basename or path), the current buffer's folder when
;; `arg` is #f, else the first folder. Returns #f when `arg` matches nothing.
(define (resolve-folder arg)
  (let ([fs (ws-folders)])
    (cond
      [(null? fs) #f]
      [(not arg)
       (let ([f (current-file)])
         (or (and f (owning-folder f fs)) (car fs)))]
      [(string->number arg)
       (let ([i (string->number arg)])
         (if (and (>= i 1) (<= i (length fs))) (list-ref fs (- i 1)) #f))]
      [else
       (let loop ([xs fs])
         (cond
           [(null? xs) (let ([abs (expand-path arg (cwd))]) (if (member abs fs) abs #f))]
           [(equal? (basename (car xs)) arg) (car xs)]
           [else (loop (cdr xs))]))])))

;; Folder for a "folder" field of a terminal/task entry; defaults to the first folder.
(define (entry-folder entry)
  (let ([f (json-ref entry "folder" #f)])
    (cond
      [(not f) (car (ws-folders))]
      [(resolve-folder f) => (lambda (x) x)]
      [else (expand-path f (hash-ref *ws* "dir"))])))

(define (names-of items)
  (map (lambda (x) (json-ref x "name" "?")) items))

;;; --- recent workspaces ---------------------------------------------------------

(define (recent-file) (string-append (data-dir) "/recent"))

(define (recent-list) (lines-of (read-file (recent-file))))

(define (take-up-to xs n) (if (> (length xs) n) (take xs n) xs))

(define (remember! file)
  (ensure-dir! (data-dir))
  (write-file! (recent-file)
               (string-append
                (string-join (take-up-to (cons file (filter (lambda (f) (not (equal? f file))) (recent-list)))
                                         *max-recent*)
                             "\n")
                "\n")))

;;; --- sessions (open buffers) ---------------------------------------------------

(define (session-file ws-file)
  (string-append (data-dir) "/sessions/" (sanitize ws-file)))

(define (buffer-paths-in folders)
  (filter (lambda (p) (and (string? p) (owning-folder p folders)))
          (map editor-document->path (editor-all-documents))))

(define (save-session!)
  (when *ws*
    (ensure-dir! (data-dir))
    (ensure-dir! (string-append (data-dir) "/sessions"))
    (write-file! (session-file (hash-ref *ws* "file"))
                 (string-append (string-join (buffer-paths-in (ws-folders)) "\n") "\n"))))

(define (load-session!)
  (when *ws*
    (let ([paths (lines-of (read-file (session-file (hash-ref *ws* "file"))))])
      (for-each (lambda (p) (when (path-exists? p) (with-handler (lambda (_) void) (helix.open p)))) paths)
      (length paths))))

;;; --- processes: hooks, terminals -----------------------------------------------

(define (shell-bin) (or (getenv "SHELL") "/bin/bash"))

;; Environment for a child: workspace `env`, then the named profile from `envs`.
(define (env-for profile)
  (append (env-pairs (ws-field "env" (hash)))
          (if profile (env-pairs (json-ref (ws-field "envs" (hash)) profile (hash))) '())))

;; Run `cmd` in `folder` with output discarded (Helix owns the screen).
;; Returns the exit code, or #f when `wait?` is false.
(define (run-quiet! cmd folder env wait?)
  (let* ([inner (string-append "cd " (shell-quote folder) " && { " cmd "; } >/dev/null 2>&1 </dev/null")]
         [guarded (if (and wait? (which "timeout"))
                      (list "timeout" (number->string *hook-timeout*) "sh" "-c" inner)
                      (list "sh" "-c" inner))]
         [c (command "env" (append env guarded))])
    (with-handler (lambda (_) 1)
      (let ([child (Ok->value (spawn-process c))])
        (if wait?
            (let ([r (wait child)]) (if (Ok? r) (Ok->value r) 1))
            #false)))))

(define (hook-entries key)
  (let ([hooks (ws-field "hooks" (hash))])
    (map (lambda (h) (if (string? h) (hash "cmd" h) h))
         (let ([v (json-ref hooks key '())]) (if (list? v) v (list v))))))

;; Run `on_open` (background) or `on_close` (blocking) hooks. Returns the failure count.
(define (run-hooks! key wait?)
  (let loop ([hs (hook-entries key)] [failed 0])
    (cond
      [(null? hs) failed]
      [else
       (let* ([h (car hs)]
              [cmd (json-ref h "cmd" #f)]
              [code (if cmd
                        (run-quiet! cmd (entry-folder h) (env-for (json-ref h "env" #f)) wait?)
                        0)])
         (loop (cdr hs) (if (and wait? (not (equal? code 0))) (+ failed 1) failed)))])))

(define (stop-term! term)
  (with-handler (lambda (_) void)
    (hide-term term)
    (pty-process-send-command (Terminal-*pty-process* term) "\x03;")
    (pty-process-send-command (Terminal-*pty-process* term) "\x04;\x04;")))

(define (term-full-name kind name) (string-append "mr-" kind "-" name))

;; Start `cmd` (or a plain shell) in a docked terminal. `hold?` keeps the output
;; visible after the command ends until Enter is pressed.
(define (hold-script cmd)
  (string-append cmd "\n__mr=$?; printf '\\n[exit %s] press Enter to close' \"$__mr\"; read _"))

(define (term-args sh cmd hold? env)
  (cond
    [(not cmd) (append env (list sh "-i"))]
    [hold? (append env (list sh "-ic" (hold-script cmd)))]
    [else (append env (list sh "-ic" cmd))]))

(define (spawn-term! full-name folder cmd env hold?)
  (if (tmux-active?)
      (tmux-show! full-name "bottom" folder (cons (which "env") (term-args (shell-bin) cmd hold? env)))
      (spawn-term-pty! full-name folder cmd env hold?)))

(define (spawn-term-pty! full-name folder cmd env hold?)
  (set-terminal-layout! full-name 'bottom)
  (let ([term (open-program-in-terminal/args full-name
                                             (which "env")
                                             (term-args (shell-bin) cmd hold? env)
                                             folder
                                             (lambda () (set! *terms* (hash-remove *terms* full-name))))])
    (set! *terms* (hash-insert *terms* full-name term))
    term))

;; Named terminals reuse their buffer; tasks always start fresh.
(define (launch-terminal! entry)
  (let* ([name (json-ref entry "name" "shell")]
         [full (term-full-name "term" name)]
         [existing (hash-try-get *terms* full)])
    ;; Under tmux nothing is tracked here: tmux-show! reveals an existing pane or starts one.
    (if existing
        (show-term existing)
        (spawn-term! full (entry-folder entry) (json-ref entry "cmd" #f) (env-for (json-ref entry "env" #f)) #false))))

(define (launch-task! entry)
  (set! *task-counter* (+ *task-counter* 1))
  (let ([cmd (json-ref entry "cmd" #f)]
        [name (json-ref entry "name" "task")])
    (if cmd
        (spawn-term! (term-full-name "task" (string-append name "-" (number->string *task-counter*)))
                     (entry-folder entry)
                     cmd
                     (env-for (json-ref entry "env" #f))
                     #true)
        (complain (string-append "task '" name "' has no cmd")))))

;;; --- LSP -----------------------------------------------------------------------

(define (folder->lsp p)
  (hash "uri" (string-append "file://" p) "name" (basename p)))

;; Best-effort: tell every language server attached to the current buffer about the
;; workspace folders. Servers that ignore multi-root keep their own root.
(define (lsp-update-folders! added removed)
  (with-handler (lambda (_) void)
    (for-each (lambda (client)
                (send-lsp-notification client
                                       "workspace/didChangeWorkspaceFolders"
                                       (hash "event"
                                             (hash "added" (map folder->lsp added)
                                                   "removed" (map folder->lsp removed)))))
              (get-active-lsp-clients))))

;;@doc
;; Send the workspace folders to the language servers of the current buffer
(define (workspace-sync-lsp)
  (when (require-ws!)
    (lsp-update-folders! (ws-folders) '())
    (say "folders sent to language servers")))

;;; --- loading a workspace file ------------------------------------------------------

(define (build-ws file raw)
  (let* ([dir (dir-of file)]
         [folders (map (lambda (f) (normalize-dir (expand-path f dir))) (json-ref raw "folders" '()))])
    (hash "file" file
          "dir" dir
          "name" (json-ref raw "name" (basename dir))
          "folders" folders
          "raw" raw)))

(define (read-ws file)
  (let ([text (read-file file)])
    (if (not text)
        (begin (complain (string-append "cannot read " file)) #f)
        (with-handler (lambda (e) (complain (string-append file ": " (to-string e))) #f)
          (let ([ws (build-ws file (json-parse text))])
            (if (null? (hash-ref ws "folders"))
                (begin (complain (string-append file " has no folders")) #f)
                ws))))))

(define (workspace-file-arg arg)
  (let ([abs (expand-path arg (cwd))])
    (if (and (path-exists? abs) (is-dir? abs))
        (string-append abs "/" *workspace-file*)
        abs)))

;;; --- wipe buffers on close ---------------------------------------------------------

(define (wipe-buffers! folders)
  (let loop ([docs (editor-all-documents)] [wiped 0] [kept 0])
    (cond
      [(null? docs) (list wiped kept)]
      [else
       (let ([path (editor-document->path (car docs))])
         (cond
           [(not (and (string? path) (owning-folder path folders))) (loop (cdr docs) wiped kept)]
           [(editor-document-dirty? (car docs)) (loop (cdr docs) wiped (+ kept 1))]
           [else
            (with-handler (lambda (_) (loop (cdr docs) wiped (+ kept 1)))
              (editor-switch! (car docs))
              (helix.buffer-close)
              (loop (cdr docs) (+ wiped 1) kept))]))])))

;;; --- commands: lifecycle ---------------------------------------------------------------

(define (close-quietly!)
  (when *ws*
    (save-session!)
    (for-each stop-term! (hash-values->list *terms*))
    (set! *terms* (hash))
    (when (tmux-active?) (tmux-kill-prefix! "mr-"))
    (run-hooks! "on_close" #true)
    (let ([result (wipe-buffers! (ws-folders))]
          [folders (ws-folders)])
      (lsp-update-folders! '() folders)
      (set! *ws* #f)
      result)))

;;@doc
;; Close the active workspace (saves the session, kills terminals, wipes its buffers)
(define (workspace-close)
  (if *ws*
      (let* ([name (hash-ref *ws* "name")]
             [result (close-quietly!)])
        (say (string-append "closed " name
                            (if (> (cadr result) 0)
                                (string-append " (" (number->string (cadr result)) " modified buffers kept)")
                                ""))))
      (say "nothing to close")))

(define (activate! ws)
  (when *ws* (close-quietly!))
  (set! *ws* ws)
  (remember! (hash-ref ws "file"))
  (change-dir! (car (hash-ref ws "folders")))
  (lsp-update-folders! (hash-ref ws "folders") '())
  (run-hooks! "on_open" #false)
  (let ([restored (load-session!)])
    (for-each (lambda (t) (when (json-ref t "autostart" #false) (launch-terminal! t)))
              (ws-field "terminals" '()))
    (say (string-append "opened " (hash-ref ws "name") " (" (number->string (length (hash-ref ws "folders")))
                        " folders" (if (and restored (> restored 0))
                                       (string-append ", " (number->string restored) " buffers restored")
                                       "")
                        ")"))))

;;@doc
;; Open a workspace file or a directory containing one: :workspace-open [path]
(define (workspace-open . args)
  (if (null? args)
      (workspace-recent)
      (let ([ws (read-ws (workspace-file-arg (car args)))])
        (when ws (activate! ws)))))

;;@doc
;; Re-read the workspace file (terminals, hooks and buffers are left alone)
(define (workspace-reload)
  (when (require-ws!)
    (let ([ws (read-ws (hash-ref *ws* "file"))])
      (when ws
        (set! *ws* ws)
        (lsp-update-folders! (hash-ref ws "folders") '())
        (say "reloaded")))))

;;@doc
;; Open the workspace file for editing
(define (workspace-edit)
  (when (require-ws!)
    (helix.open (hash-ref *ws* "file"))))

(define (write-raw! raw)
  (write-file! (hash-ref *ws* "file") (string-append (json-stringify raw *keys*) "\n")))

;;@doc
;; Create .nvim-workspace.json in the current directory: :workspace-create [folders...]
(define (workspace-create . args)
  (let* ([dir (cwd)]
         [file (string-append dir "/" *workspace-file*)]
         [folders (if (null? args) (list dir) (map (lambda (a) (expand-path a dir)) args))])
    (if (path-exists? file)
        (complain (string-append file " already exists"))
        (begin
          (write-file! file (string-append (json-stringify (hash "name" (basename dir) "folders" folders) *keys*) "\n"))
          (let ([ws (read-ws file)])
            (when ws (activate! ws)))))))

;;@doc
;; Add a folder to the workspace (rewrites the workspace file): :workspace-add-folder [dir]
(define (workspace-add-folder . args)
  (when (require-ws!)
    (let* ([dir (normalize-dir (expand-path (if (null? args) (cwd) (car args)) (cwd)))]
           [raw (hash-ref *ws* "raw")])
      (cond
        [(not (and (path-exists? dir) (is-dir? dir))) (complain (string-append dir " is not a directory"))]
        [(member dir (ws-folders)) (say "folder already in workspace")]
        [else
         (let ([new-raw (hash-insert raw "folders" (append (json-ref raw "folders" '()) (list dir)))])
           (write-raw! new-raw)
           (set! *ws* (build-ws (hash-ref *ws* "file") new-raw))
           (lsp-update-folders! (list dir) '())
           (say (string-append "added " dir)))]))))

;;@doc
;; Remove a folder from the workspace (rewrites the workspace file): :workspace-remove-folder <name>
(define (workspace-remove-folder . args)
  (when (require-ws!)
    (let ([target (resolve-folder (if (null? args) #f (car args)))])
      (cond
        [(null? args) (complain "usage: :workspace-remove-folder <name|index|path>")]
        [(not target) (complain (string-append "no such folder: " (car args)))]
        [(= 1 (length (ws-folders))) (complain "cannot remove the last folder")]
        [else
         (let* ([raw (hash-ref *ws* "raw")]
                [dir (hash-ref *ws* "dir")]
                [kept (filter (lambda (f) (not (equal? (normalize-dir (expand-path f dir)) target)))
                              (json-ref raw "folders" '()))]
                [new-raw (hash-insert raw "folders" kept)])
           (write-raw! new-raw)
           (set! *ws* (build-ws (hash-ref *ws* "file") new-raw))
           (lsp-update-folders! '() (list target))
           (say (string-append "removed " target)))]))))

;;@doc
;; Show the active workspace and its folders
(define (workspace-list)
  (if *ws*
      (say (string-append (hash-ref *ws* "name") ": "
                          (string-join (let loop ([fs (ws-folders)] [i 1])
                                         (if (null? fs)
                                             '()
                                             (cons (string-append (number->string i) ":" (basename (car fs)))
                                                   (loop (cdr fs) (+ i 1)))))
                                       "  ")))
      (say "no active workspace")))

;;@doc
;; Pick a recent workspace, or open one by number: :workspace-recent [number]
(define (workspace-recent . args)
  (let ([recent (filter path-exists? (recent-list))])
    (cond
      [(null? recent) (say "no recent workspaces")]
      [(null? args)
       (pick! "workspace-recent" " Recent workspaces "
              (map (lambda (f)
                     (cons (string-append (basename (dir-of f)) "  " f) (lambda () (workspace-open f))))
                   recent))]
      [else
       (let ([i (string->number (car args))])
         (if (and i (>= i 1) (<= i (length recent)))
             (workspace-open (list-ref recent (- i 1)))
             (complain (string-append "no recent workspace " (car args)))))])))

;;@doc
;; Open the workspace file in the current directory, if there is one
(define (workspace-detect)
  (let* ([dir (or (getenv "PWD") (cwd))]
         [file (string-append dir "/" *workspace-file*)])
    (cond
      [(and *ws* (equal? (hash-ref *ws* "file") file)) (say "already open")]
      [(path-exists? file) (workspace-open file)]
      [else (say (string-append "no " *workspace-file* " in " dir))])))

;;@doc
;; Save the open buffers of the workspace
(define (workspace-save-session)
  (when (require-ws!)
    (save-session!)
    (say "session saved")))

;;@doc
;; Reopen the buffers saved for this workspace
(define (workspace-load-session)
  (when (require-ws!)
    (say (string-append "restored " (number->string (load-session!)) " buffers"))))

;;; --- commands: navigation ----------------------------------------------------------------

;; Move the cwd to `folder` and run (f folder).
(define (go-folder! folder f)
  (change-dir! folder)
  (f folder))

;; Run (f folder) in the folder named by `args`. With no argument: a picker when
;; `pick?` and there are several folders, otherwise the current buffer's folder.
(define (in-folder args pick? f)
  (when (require-ws!)
    (cond
      [(and (null? args) pick? (> (length (ws-folders)) 1))
       (pick! "workspace-folders" " Workspace folder "
              (map (lambda (fo) (cons (basename fo) (lambda () (go-folder! fo f)))) (ws-folders)))]
      [else
       (let ([folder (resolve-folder (if (null? args) #f (car args)))])
         (if folder
             (go-folder! folder f)
             (complain (string-append "no such folder: " (car args)))))])))

;;@doc
;; Pick a workspace folder and make it the working directory: :workspace-folder [name|index]
(define (workspace-folder . args)
  (in-folder args #true (lambda (f) (say (string-append "folder " (basename f))))))

;;@doc
;; File picker rooted at a workspace folder (asks which one): :workspace-files [folder]
;; Without a workspace this is Helix's normal file picker.
(define (workspace-files . args)
  (if *ws*
      (in-folder args #true (lambda (_) (helix.static.file_picker_in_current_directory)))
      (helix.static.file_picker_in_current_directory)))

;;@doc
;; Live grep in a workspace folder (asks which one): :workspace-grep [folder]
;; Without a workspace this is Helix's normal global search.
(define (workspace-grep . args)
  (if *ws*
      (in-folder args #true (lambda (_) (helix.static.global_search)))
      (helix.static.global_search)))

;; Without a workspace this is plain lazygit at the project root. The doc is one line: Helix's
;; key menu sizes its box by key count, so a second doc line hides the last key under <space>g.
;;@doc
;; Open lazygit at a workspace folder (default: the current buffer's): :workspace-git [folder]
(define (workspace-git . args)
  (if *ws*
      (in-folder args #false (lambda (_) (git-open)))
      (git-open)))

;;; --- commands: terminals, tasks, stacks ----------------------------------------------------

(define (list-names label key)
  (when (require-ws!)
    (let ([names (names-of (ws-field key '()))])
      (say (if (null? names)
               (string-append "no " label " declared")
               (string-append label ": " (string-join names ", ")))))))

(define (entry-label entry)
  (let ([detail (json-ref entry "description" (json-ref entry "cmd" ""))])
    (if (equal? detail "")
        (json-ref entry "name" "?")
        (string-append (json-ref entry "name" "?") "  " detail))))

;; Run (launch entry) for the entry named by `args`, or pick one when none is given.
(define (run-entry args key label launch)
  (when (require-ws!)
    (let ([items (ws-field key '())])
      (cond
        [(null? args)
         (pick! (string-append "workspace-" label) (string-append " " label " ")
                (map (lambda (e) (cons (entry-label e) (lambda () (launch e)))) items))]
        [(find-by-name items (car args)) => (lambda (entry) (launch entry))]
        [else (complain (string-append "no " label " named " (car args)))]))))

;;@doc
;; Pick a terminal or folder shell, or launch one by name: :workspace-term [name]
(define (workspace-term . args)
  (when (require-ws!)
    (cond
      [(null? args)
       (pick! "workspace-term" " Terminals "
              (append (map (lambda (t) (cons (entry-label t) (lambda () (launch-terminal! t))))
                           (ws-field "terminals" '()))
                      (map (lambda (f)
                             (cons (string-append "shell  " (basename f))
                                   (lambda () (spawn-term! (term-full-name "shell" (basename f)) f #f (env-for #f) #false))))
                           (ws-folders))))]
      [(find-by-name (ws-field "terminals" '()) (car args)) => launch-terminal!]
      [(resolve-folder (car args))
       => (lambda (f) (spawn-term! (term-full-name "shell" (basename f)) f #f (env-for #f) #false))]
      [else (complain (string-append "no terminal or folder named " (car args)))])))

;;@doc
;; List the terminals declared in the workspace file
(define (workspace-term-list) (list-names "terminals" "terminals"))

;;@doc
;; Run a task from the workspace file in a fresh terminal: :workspace-task [name]
(define (workspace-task . args)
  (run-entry args "tasks" "tasks" launch-task!))

;;@doc
;; List the tasks declared in the workspace file
(define (workspace-task-list) (list-names "tasks" "tasks"))

;; Stacks start every task in its own terminal. Helix shows one terminal at a time,
;; so there are no tab/column/grid layouts: switch with :switch-term.
(define (launch-stack! stack)
  (let ([tasks (ws-field "tasks" '())]
        [wanted (json-ref stack "tasks" '())])
    (let loop ([names wanted] [started 0])
      (cond
        [(null? names)
         (say (string-append "stack " (json-ref stack "name" "?") ": started " (number->string started)
                             " (split along the bottom; click a pane to focus it)"))]
        [(find-by-name tasks (car names))
         => (lambda (t) (launch-task! t) (loop (cdr names) (+ started 1)))]
        [else (complain (string-append "stack refers to unknown task " (car names)))
              (loop (cdr names) started)]))))

;;@doc
;; Run a stack of tasks, one terminal each: :workspace-stack [name]
(define (workspace-stack . args)
  (run-entry args "stacks" "stacks" launch-stack!))

;;@doc
;; List the stacks declared in the workspace file
(define (workspace-stack-list) (list-names "stacks" "stacks"))
