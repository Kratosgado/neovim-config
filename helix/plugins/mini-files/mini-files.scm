;; mini-files: a port of mini.files (nvim-mini/mini.files) to Helix's Steel plugin system.
;;
;; Column view of one branch of directories: each column is a directory, its parent on the
;; left, the entry under the cursor previewed on the right. Edit the listings like text
;; (rename, add, delete, cut/copy and paste lines between columns), then press `=` to see and
;; confirm the file system actions. Press `g?` inside the explorer for the keys.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/mini-files/mini-files.scm")
;;
;; Commands:
;;   :mini-files-open [path]   open at path (default: the current file, focused on it)
;;   :mini-files-open-root     open at the workspace root (like LazyVim.root())
;;   :mini-files-close
;;
;; Options mirror the Neovim spec in lua/plugins/minifiles.lua; change them with
;; (mini-files-configure! #:width-focus 30 #:width-nofocus 15 #:width-preview 80 #:preview? #t
;;                        #:show-hidden? #t #:close-chord "jk")

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin steel/time)
(require "glyph/glyph.scm")
(require (only-in "ui-utils.hx/line-edit.scm"
                  line-insert
                  line-delete-back
                  line-delete-forward
                  line-delete-word-back
                  line-move-char
                  line-boundary))
(require "plugins/mini-files/model.scm")

(provide mini-files-open
         mini-files-open-root
         mini-files-close
         mini-files-configure!)

;;; --- options -----------------------------------------------------------------------

(define *width-focus* 30)
(define *width-nofocus* 15)
(define *width-preview* 80)
(define *preview?* #t)
;; LazyVim's mini-files extra starts with dotfiles shown; g. toggles them.
(define *show-hidden?* #t)
;; Two normal-mode keys pressed within *chord-ms* close the explorer (mappings.close = "jk").
(define *close-chord* "q")
(define *chord-ms* 300)

(define COMPONENT-NAME "mini-files")

;;@doc
;; Change mini-files options. All keywords are optional.
(define (mini-files-configure! #:width-focus [width-focus *width-focus*]
                               #:width-nofocus [width-nofocus *width-nofocus*]
                               #:width-preview [width-preview *width-preview*]
                               #:preview? [preview? *preview?*]
                               #:show-hidden? [show-hidden? *show-hidden?*]
                               #:close-chord [close-chord *close-chord*])
  (set! *width-focus* width-focus)
  (set! *width-nofocus* width-nofocus)
  (set! *width-preview* width-preview)
  (set! *preview?* preview?)
  (set! *show-hidden?* show-hidden?)
  (set! *close-chord* close-chord))

;;; --- state -------------------------------------------------------------------------

;; One directory listing. `lines` are (hash 'text name 'src path-or-#f 'dir? bool); `children`
;; are the source paths listed when it was loaded, used to detect deletions.
(struct view (dir children lines cursor scroll) #:mutable)

(define *open?* #f)
(define *views* (hash)) ; dir -> view, for the current session
(define *branch* '()) ; directories from left to right; the last one may be a previewed file
(define *depth* 0) ; index of the focused column in *branch*
(define *anchor* #f) ; (branch depth dir cursor-name) at open, for reset
(define *mode* 'normal) ; normal | insert | visual | confirm | discard | help
(define *pending* #f) ; first key of a two-key mapping
(define *register* '()) ; lines from the last dd / yy
(define *undo* '()) ; (dir lines cursor) snapshots
(define *insert-text* "")
(define *insert-caret* 0)
(define *visual-start* 0)
(define *confirm-actions* '())
(define *chord-at* #f) ; when the first chord key was pressed
(define *chord-cursor* 0) ; cursor before it moved
(define *marks* (hash))
(define *history* (hash)) ; dir -> (branch . depth), mini.files' use_latest
(define *cursor-memory* (hash)) ; dir -> entry name the cursor was on
(define *preview-cache* (hash))

(define (home) (with-handler (lambda (_) #f) (env-var "HOME")))
(define (say msg) (set-status! (string-append "mini-files: " msg)))
(define (complain msg) (set-error! (string-append "mini-files: " msg)))

;;; --- small list helpers --------------------------------------------------------------

(define (list-set lst i v)
  (let loop ([l lst] [n 0] [acc '()])
    (cond
      [(null? l) (reverse acc)]
      [(= n i) (loop (cdr l) (+ n 1) (cons v acc))]
      [else (loop (cdr l) (+ n 1) (cons (car l) acc))])))

(define (list-insert lst i items)
  (append (take lst (min i (length lst))) items (list-tail lst (min i (length lst)))))

(define (list-remove-range lst from to)
  (append (take lst from) (list-tail lst (min (length lst) (+ to 1)))))

(define (slice lst from to)
  (take (list-tail lst from) (+ (- to from) 1)))

(define (index-where pred lst)
  (let loop ([l lst] [i 0])
    (cond
      [(null? l) #f]
      [(pred (car l)) i]
      [else (loop (cdr l) (+ i 1))])))

(define (clamp v lo hi) (max lo (min v hi)))

;;; --- views ---------------------------------------------------------------------------

(define (entry->line e)
  (hash 'text (hash-ref e 'name) 'src (hash-ref e 'path) 'dir? (hash-ref e 'dir?)))

(define (load-view! dir)
  (let* ([entries (list-entries dir *show-hidden?*)]
         [lines (map entry->line entries)]
         [remembered (hash-try-get *cursor-memory* dir)]
         [cursor (or (and remembered (index-where (lambda (l) (equal? (hash-ref l 'text) remembered)) lines)) 0)]
         [v (view dir (map (lambda (e) (hash-ref e 'path)) entries) lines cursor 0)])
    (set! *views* (hash-insert *views* dir v))
    v))

(define (get-view dir)
  (or (hash-try-get *views* dir) (load-view! dir)))

(define (view->model v)
  (hash 'dir (view-dir v) 'children (view-children v) 'lines (view-lines v)))

(define (view-modified? v) (lines-modified? (view->model v)))

(define (any-modified?)
  (let loop ([vs (hash-values->list *views*)])
    (cond
      [(null? vs) #f]
      [(view-modified? (car vs)) #t]
      [else (loop (cdr vs))])))

(define (current-line v)
  (let ([lines (view-lines v)])
    (and (< (view-cursor v) (length lines)) (list-ref lines (view-cursor v)))))

;; Path the line points at: its source, or where a new line would be created.
(define (line-path dir line)
  (or (hash-ref line 'src) (let ([t (trim (hash-ref line 'text))]) (and (not (equal? t "")) (path-join dir t)))))

(define (line-dir? line)
  (if (hash-ref line 'src) (hash-ref line 'dir?) (ends-with? (trim (hash-ref line 'text)) "/")))

(define (focused-dir) (list-ref *branch* *depth*))
(define (focused-view) (get-view (focused-dir)))

(define (dir-path? p) (and p (path-exists? p) (is-dir? p)))

;;; --- branch ----------------------------------------------------------------------------

;; Keep every column's cursor pointing at the column to its right; past the first mismatch,
;; cut the branch and (from the focused column) add the entry under the cursor as preview.
;; Port of H.explorer_sync_cursor_and_branch.
(define (sync-branch!)
  (let loop ([d 0])
    (when (< d (length *branch*))
      (let ([p (list-ref *branch* d)])
        (when (dir-path? p)
          (let* ([v (get-view p)]
                 [line (current-line v)]
                 [cursor-path (and line (line-path p line))]
                 [right (and (< (+ d 1) (length *branch*)) (list-ref *branch* (+ d 1)))])
            (unless (and right (equal? cursor-path right))
              (set! *branch* (take *branch* (+ d 1)))
              (set! *depth* (min *depth* (- (length *branch*) 1)))
              (when (and *preview?* (= d *depth*) cursor-path)
                (set! *branch* (append *branch* (list cursor-path)))))
            (loop (+ d 1))))))))

(define (set-cursor! v i)
  (set-view-cursor! v (clamp i 0 (max 0 (- (length (view-lines v)) 1))))
  (sync-branch!))

(define (move-cursor! delta)
  (let ([v (focused-view)])
    (set-cursor! v (+ (view-cursor v) delta))))

(define (focus-on-entry! dir name)
  (let ([v (get-view dir)])
    (when name
      (let ([i (index-where (lambda (l) (equal? (hash-ref l 'text) name)) (view-lines v))])
        (when i (set-view-cursor! v i))))))

(define (set-branch! branch depth)
  (set! *branch* branch)
  (set! *depth* depth)
  (sync-branch!))

;;; --- navigation ------------------------------------------------------------------------

(define (go-in!)
  (let* ([v (focused-view)]
         [line (current-line v)])
    (cond
      [(not line) #f]
      [(not (hash-ref line 'src)) (say "synchronize (=) before going into a new entry") #f]
      [(hash-ref line 'dir?)
       (let ([p (hash-ref line 'src)])
         (unless (and (< (+ *depth* 1) (length *branch*)) (equal? (list-ref *branch* (+ *depth* 1)) p))
           (set! *branch* (append (take *branch* (+ *depth* 1)) (list p))))
         (set! *depth* (+ *depth* 1))
         (sync-branch!)
         #t)]
      [else (open-file! (hash-ref line 'src) 'current) 'file])))

(define (go-out!)
  (if (= *depth* 0)
      (let* ([dir (focused-dir)]
             [parent (path-parent dir)])
        (when parent
          (set! *branch* (cons parent *branch*))
          (focus-on-entry! parent (path-basename dir))
          (sync-branch!)))
      (begin
        (set! *depth* (- *depth* 1))
        (sync-branch!))))

(define (trim-left!)
  (set! *branch* (list-tail *branch* *depth*))
  (set! *depth* 0))

(define (trim-right!)
  (set! *branch* (take *branch* (+ *depth* 1)))
  (sync-branch!))

(define (reset!)
  (when *anchor*
    (set! *branch* (list-ref *anchor* 0))
    (set! *depth* (list-ref *anchor* 1))
    (focus-on-entry! (list-ref *anchor* 2) (list-ref *anchor* 3))
    (sync-branch!)))

;; Add parents on the left until the cwd is in the branch (when the branch is inside it).
(define (reveal-cwd!)
  (let ([cwd (path-normalize (helix.static.get-helix-cwd))])
    (when (path-under? (car *branch*) cwd)
      (let loop ()
        (unless (equal? (car *branch*) cwd)
          (let* ([first (car *branch*)]
                 [parent (path-parent first)])
            (when parent
              (focus-on-entry! parent (path-basename first))
              (set! *branch* (cons parent *branch*))
              (set! *depth* (+ *depth* 1))
              (loop)))))
      (sync-branch!))))

(define (goto-dir! dir)
  (let ([i (index-where (lambda (p) (equal? p dir)) *branch*)])
    (if i
        (set! *depth* i)
        (begin
          (set! *branch* (list dir))
          (set! *depth* 0)))
    (sync-branch!)))

(define (mark-set! ch)
  (set! *marks* (hash-insert *marks* ch (focused-dir)))
  (say (string-append "bookmark '" ch "' set to " (path-shorten (focused-dir) (home)))))

(define (mark-goto! ch)
  (let ([target (hash-try-get *marks* ch)])
    (cond
      [(not target) (complain (string-append "no bookmark '" ch "'"))]
      [(not (dir-path? target)) (complain (string-append "bookmark '" ch "' is not a directory anymore"))]
      [else
       (set! *marks* (hash-insert *marks* "'" (focused-dir)))
       (goto-dir! target)])))

(define (toggle-hidden!)
  (set! *show-hidden?* (not *show-hidden?*))
  ;; Re-read every listing without pending edits; edited ones keep their text.
  (for-each (lambda (v)
              (unless (view-modified? v)
                (remember-cursor! v)
                (load-view! (view-dir v))))
            (hash-values->list *views*))
  (sync-branch!)
  (say (if *show-hidden?* "showing dotfiles" "hiding dotfiles")))

(define (set-cwd!)
  (let ([dir (focused-dir)])
    (with-handler (lambda (_) (complain (string-append "cannot cd to " dir)))
                  (helix.change-current-directory dir)
                  (say (string-append "cwd: " (path-shorten dir (home)))))))

;;; --- opening files -----------------------------------------------------------------------

;; `how` is 'current, 'vsplit or 'hsplit.
(define (open-file! path how)
  (with-handler (lambda (e) (complain (string-append "cannot open " path)))
                (case how
                  [(vsplit) (helix.vsplit path)]
                  [(hsplit) (helix.hsplit path)]
                  [else (helix.open path)])))

(define (open-in-split! how close?)
  (let ([line (current-line (focused-view))])
    (when (and line (hash-ref line 'src) (not (hash-ref line 'dir?)))
      (open-file! (hash-ref line 'src) how)
      (when close? (request-close!)))))

;;; --- editing -----------------------------------------------------------------------------

(define (snapshot! v)
  (set! *undo* (cons (list (view-dir v) (view-lines v) (view-cursor v)) *undo*)))

(define (undo!)
  (if (null? *undo*)
      (say "already at oldest change")
      (let* ([s (car *undo*)]
             [v (get-view (list-ref s 0))])
        (set! *undo* (cdr *undo*))
        (set-view-lines! v (list-ref s 1))
        (set-cursor! v (list-ref s 2)))))

(define (start-insert! caret-fn)
  (let ([line (current-line (focused-view))])
    (when line
      (set! *insert-text* (hash-ref line 'text))
      (set! *insert-caret* (caret-fn *insert-text*))
      (set! *mode* 'insert))))

(define (change-line!)
  (when (current-line (focused-view))
    (set! *insert-text* "")
    (set! *insert-caret* 0)
    (set! *mode* 'insert)))

(define (open-line! below?)
  (let* ([v (focused-view)]
         [at (if (or (null? (view-lines v)) (not below?)) (view-cursor v) (+ (view-cursor v) 1))])
    (snapshot! v)
    (set-view-lines! v (list-insert (view-lines v) at (list (hash 'text "" 'src #f 'dir? #f))))
    (set-cursor! v at)
    (set! *insert-text* "")
    (set! *insert-caret* 0)
    (set! *mode* 'insert)))

;; Write the insert text into the line. A new line left blank is dropped.
(define (commit-insert!)
  (let* ([v (focused-view)]
         [line (current-line v)])
    (set! *mode* 'normal)
    (when line
      (cond
        [(and (not (hash-ref line 'src)) (equal? (trim *insert-text*) ""))
         (set-view-lines! v (list-remove-range (view-lines v) (view-cursor v) (view-cursor v)))
         (set-cursor! v (view-cursor v))]
        [(not (equal? *insert-text* (hash-ref line 'text)))
         ;; open-line! already took a snapshot for new lines
         (when (hash-ref line 'src) (snapshot! v))
         (set-view-lines! v (list-set (view-lines v) (view-cursor v) (hash-insert line 'text *insert-text*)))
         (sync-branch!)]
        [else void]))))

(define (yank-range! from to)
  (let ([v (focused-view)])
    (unless (null? (view-lines v))
      (set! *register* (slice (view-lines v) from to))
      (say (string-append "yanked " (number->string (length *register*)) " entr" (if (= 1 (length *register*)) "y" "ies"))))))

(define (delete-range! from to)
  (let ([v (focused-view)])
    (unless (null? (view-lines v))
      (snapshot! v)
      (set! *register* (slice (view-lines v) from to))
      (set-view-lines! v (list-remove-range (view-lines v) from to))
      (set-cursor! v from))))

(define (paste! below?)
  (if (null? *register*)
      (say "nothing to paste (dd or yy first)")
      (let* ([v (focused-view)]
             [at (if (or (null? (view-lines v)) (not below?)) (view-cursor v) (+ (view-cursor v) 1))])
        (snapshot! v)
        (set-view-lines! v (list-insert (view-lines v) at *register*))
        (set-cursor! v at))))

(define (visual-bounds)
  (let ([c (view-cursor (focused-view))])
    (cons (min c *visual-start*) (max c *visual-start*))))

;;; --- synchronize -----------------------------------------------------------------------

(define (remember-cursor! v)
  (let ([line (current-line v)])
    (when line
      (set! *cursor-memory* (hash-insert *cursor-memory* (view-dir v) (trim-end-matches (trim (hash-ref line 'text)) "/"))))))

;; Throw away every listing and read them again, keeping cursors on the same names.
(define (reload-all!)
  (for-each remember-cursor! (hash-values->list *views*))
  (set! *views* (hash))
  (set! *preview-cache* (hash))
  (set! *undo* '())
  (let ([kept (let loop ([bs *branch*] [acc '()])
                (cond
                  [(null? bs) (reverse acc)]
                  [(and (null? acc) (not (dir-path? (car bs)))) (reverse acc)]
                  [(path-exists? (car bs)) (loop (cdr bs) (cons (car bs) acc))]
                  [else (reverse acc)]))])
    (set! *branch* (if (null? kept) (list (path-normalize (helix.static.get-helix-cwd))) kept))
    (set! *depth* (min *depth* (- (length *branch*) 1)))
    ;; The focused column must be a directory.
    (let loop ()
      (when (and (> *depth* 0) (not (dir-path? (list-ref *branch* *depth*))))
        (set! *depth* (- *depth* 1))
        (loop)))
    (sync-branch!)))

(define (synchronize!)
  (let ([actions (compute-fs-actions (map view->model (hash-values->list *views*)) dir-path?)])
    (if (null? actions)
        (reload-all!)
        (begin
          (set! *confirm-actions* actions)
          (set! *mode* 'confirm)))))

;; Run `program` with `args`, output discarded. #t on exit code 0.
(define (run! program args)
  (with-handler (lambda (_) #f)
                (let* ([c (command "sh" (append (list "-c" "exec \"$@\" >/dev/null 2>&1 </dev/null" "sh" program) args))]
                       [r (wait (Ok->value (spawn-process c)))])
                  (and (Ok? r) (equal? (Ok->value r) 0)))))

(define (ensure-parent! p)
  (let ([parent (path-parent p)])
    (when (and parent (not (path-exists? parent)))
      (create-directory! parent))))

(define (exists-warning p what)
  (complain (string-append "can't " what ": " (path-shorten p (home)) " already exists"))
  #f)

;; One action; #t when it worked. Like mini.files, nothing is ever overwritten.
(define (do-action! a)
  (let* ([kind (hash-ref a 'action)]
         [from (hash-ref a 'from)]
         [to-raw (hash-ref a 'to)]
         [to (and to-raw (path-normalize to-raw))])
    (with-handler
     (lambda (e)
       (complain (string-append (symbol->string kind) " failed: " (path-shorten (or to from) (home))))
       #f)
     (case kind
       [(create)
        (cond
          [(path-exists? to) (exists-warning to "create")]
          [else
           (ensure-parent! to)
           (if (ends-with? to-raw "/")
               (create-directory! to)
               (call-with-output-file to (lambda (_) #t)))
           #t])]
       [(copy)
        (cond
          [(path-exists? to) (exists-warning to "copy")]
          [else
           (ensure-parent! to)
           (run! "cp" (list "-R" "--" from to))])]
       [(move rename)
        (cond
          [(path-exists? to) (exists-warning to "move or rename")]
          [else
           (ensure-parent! to)
           (run! "mv" (list "--" from to))])]
       [(delete)
        (let ([h (home)])
          (if (or (equal? from "/") (and h (equal? from h)) (< (length (split-many from "/")) 3))
              (begin
                (complain (string-append "refusing to delete " from))
                #f)
              (run! "rm" (list "-rf" "--" from))))]
       [else #f]))))

(define (apply-actions! actions)
  (let loop ([as actions] [done 0])
    (if (null? as)
        done
        (let* ([a (car as)]
               [ok (do-action! a)]
               [kind (hash-ref a 'action)]
               [rest (if (and ok (memq kind '(move rename)))
                         (let ([from (hash-ref a 'from)]
                               [to (path-normalize (hash-ref a 'to))])
                           ;; Columns and bookmarks follow moved directories.
                           (set! *branch* (map (lambda (p) (path-replace-prefix p from to)) *branch*))
                           (adjust-after-move from to (cdr as)))
                         (cdr as))])
          (loop rest (if ok (+ done 1) done))))))

(define (confirm-actions!)
  (let* ([actions *confirm-actions*]
         [done (apply-actions! actions)])
    (set! *confirm-actions* '())
    (set! *mode* 'normal)
    (reload-all!)
    (say (string-append (number->string done) " of " (number->string (length actions)) " actions applied"))))

;;; --- open / close ------------------------------------------------------------------------

(define (request-close!)
  (if (any-modified?)
      (set! *mode* 'discard)
      (close!)))

(define (close!)
  (when *open?*
    (for-each remember-cursor! (hash-values->list *views*))
    (let ([dirs (filter dir-path? *branch*)])
      (for-each (lambda (p) (set! *history* (hash-insert *history* p (cons *branch* *depth*)))) dirs))
    (set! *open?* #f)
    (set! *views* (hash))
    (set! *preview-cache* (hash))
    (set! *undo* '())
    (set! *mode* 'normal)
    (set! *pending* #f)
    (pop-last-component-by-name! COMPONENT-NAME)))

;; Open on `path`. A file opens its directory with the cursor on it. With `use-latest`, the
;; last branch that showed this directory comes back (mini.files' `use_latest`).
(define (open-at! path use-latest)
  (let* ([full (path-normalize path)]
         [file? (and (path-exists? full) (not (is-dir? full)))]
         [dir (if file? (path-parent full) full)]
         [entry (and file? (path-basename full))])
    (cond
      [(not (dir-path? dir)) (complain (string-append "not a directory: " path))]
      [else
       (when *open?* (close!))
       (set! *views* (hash))
       (set! *mode* 'normal)
       (set! *pending* #f)
       (let ([latest (and use-latest (hash-try-get *history* dir))])
         (if (and latest (andmap path-exists? (filter (lambda (p) (not (equal? p ""))) (car latest))))
             (begin
               (set! *branch* (car latest))
               (set! *depth* (cdr latest)))
             (begin
               (set! *branch* (list dir))
               (set! *depth* 0))))
       (when entry
         (let ([i (index-where (lambda (p) (equal? p dir)) *branch*)])
           (if i
               (set! *depth* i)
               (begin
                 (set! *branch* (list dir))
                 (set! *depth* 0))))
         (focus-on-entry! dir entry))
       (sync-branch!)
       (set! *anchor* (list *branch* *depth* dir entry))
       (set! *open?* #t)
       (push-component! (new-component! COMPONENT-NAME
                                        (box #f)
                                        render
                                        (hash "handle_event"
                                              handle-event
                                              "cursor"
                                              (lambda (_ _r) #f)
                                              "required_size"
                                              (lambda (_ size) size))))])))

(define (andmap pred lst)
  (or (null? lst) (and (pred (car lst)) (andmap pred (cdr lst)))))

(define (current-buffer-path)
  (let ([p (editor-document->path (editor->doc-id (editor-focus)))])
    (and (string? p) (path-exists? p) p)))

;;@doc
;; Open mini-files. Default: the current file, focused on it (mini.files' `<leader>e`).
(define (mini-files-open . args)
  (open-at! (cond
              [(pair? args) (car args)]
              [(current-buffer-path) => (lambda (p) p)]
              [else (helix.static.get-helix-cwd)])
            #t))

;;@doc
;; Open mini-files at the workspace root (mini.files' `<leader>E`).
(define (mini-files-open-root)
  (open-at! (with-handler (lambda (_) (helix.static.get-helix-cwd)) (helix-find-workspace)) #t))

;;@doc
;; Close mini-files.
(define (mini-files-close)
  (when *open?* (request-close!)))

;;; --- keys ----------------------------------------------------------------------------------

;; A key as a string: "j", "G", "C-d", "esc", "ret", "bs", ...
(define (key-name event)
  (let ([m (key-event-modifier event)]
        [ch (key-event-char event)])
    (cond
      [(key-event-escape? event) "esc"]
      [(key-event-enter? event) "ret"]
      [(key-event-backspace? event) (if (or (equal? m key-modifier-ctrl) (equal? m key-modifier-alt)) "C-bs" "bs")]
      [(key-event-delete? event) "del"]
      [(key-event-left? event) "left"]
      [(key-event-right? event) "right"]
      [(key-event-up? event) "up"]
      [(key-event-down? event) "down"]
      [(key-event-home? event) "home"]
      [(key-event-end? event) "end"]
      [(key-event-page-up? event) "pgup"]
      [(key-event-page-down? event) "pgdn"]
      [(key-event-tab? event) "tab"]
      [ch
       (cond
         [(equal? m key-modifier-ctrl) (string-append "C-" (string ch))]
         [(equal? m key-modifier-alt) (string-append "A-" (string ch))]
         [else (string ch)])]
      [else #f])))

(define (chord-first) (and (= (string-length *close-chord*) 2) (substring *close-chord* 0 1)))
(define (chord-second) (and (= (string-length *close-chord*) 2) (substring *close-chord* 1 2)))

(define (chord-hit? k)
  (and *chord-at* (equal? k (chord-second)) (< (duration->millis (instant/elapsed *chord-at*)) *chord-ms*)))

(define (half-page) (max 1 (quotient (max-lines) 2)))

(define (handle-event _state event)
  (cond
    [(not (key-event? event))
     (if (and (eq? *mode* 'insert) (paste-event? event))
         (begin
           (insert-string! (paste-event-string event))
           event-result/consume)
         event-result/consume)]
    [else
     (let ([k (key-name event)])
       (when k
         (case *mode*
           [(insert) (insert-key! k)]
           [(confirm)
            (cond
              [(member k '("y" "Y" "ret")) (confirm-actions!)]
              [(member k '("n" "N" "q" "esc")) (set! *mode* 'normal)]
              [else void])]
           [(discard)
            (cond
              [(member k '("y" "Y")) (close!)]
              [(member k '("n" "N" "q" "esc")) (set! *mode* 'normal)]
              [else void])]
           [(help) (set! *mode* 'normal)]
           [else (normal-key! k)]))
       event-result/consume)]))

(define (insert-string! s)
  (set! *insert-text*
        (string-append (substring *insert-text* 0 *insert-caret*)
                       s
                       (substring *insert-text* *insert-caret* (string-length *insert-text*))))
  (set! *insert-caret* (+ *insert-caret* (string-length s))))

(define (apply-edit! result)
  (set! *insert-text* (car result))
  (set! *insert-caret* (cdr result)))

(define (insert-key! k)
  (cond
    [(equal? k "esc") (commit-insert!)]
    [(equal? k "ret")
     (commit-insert!)
     (open-line! #t)]
    [(equal? k "bs") (apply-edit! (line-delete-back *insert-text* *insert-caret*))]
    [(member k '("C-w" "C-bs")) (apply-edit! (line-delete-word-back *insert-text* *insert-caret*))]
    [(equal? k "del") (apply-edit! (line-delete-forward *insert-text* *insert-caret*))]
    [(equal? k "C-u")
     (set! *insert-text* (substring *insert-text* *insert-caret* (string-length *insert-text*)))
     (set! *insert-caret* 0)]
    [(equal? k "left") (set! *insert-caret* (line-move-char *insert-text* *insert-caret* -1))]
    [(equal? k "right") (set! *insert-caret* (line-move-char *insert-text* *insert-caret* 1))]
    [(member k '("home" "C-a")) (set! *insert-caret* (line-boundary *insert-text* 'start))]
    [(member k '("end" "C-e")) (set! *insert-caret* (line-boundary *insert-text* 'end))]
    [(= (string-length k) 1) (insert-string! k)]
    [else void]))

;; Second key of a two-key mapping.
(define (pending-key! first k)
  (set! *pending* #f)
  (cond
    [(equal? first "g")
     (cond
       [(equal? k "g") (set-cursor! (focused-view) 0)]
       [(equal? k "?") (set! *mode* 'help)]
       [(equal? k ".") (toggle-hidden!)]
       [(equal? k "c") (set-cwd!)]
       [else void])]
    [(equal? first "d")
     (when (equal? k "d")
       (let ([c (view-cursor (focused-view))]) (delete-range! c c)))]
    [(equal? first "y")
     (when (equal? k "y")
       (let ([c (view-cursor (focused-view))]) (yank-range! c c)))]
    [(equal? first "c") (when (member k '("c" "w")) (change-line!))]
    [(equal? first "m") (when (= (string-length k) 1) (mark-set! k))]
    [(equal? first "'") (when (= (string-length k) 1) (mark-goto! k))]
    [(equal? first "C-w")
     (cond
       [(equal? k "s") (open-in-split! 'hsplit #f)]
       [(equal? k "v") (open-in-split! 'vsplit #f)]
       [(equal? k "S") (open-in-split! 'hsplit #t)]
       [(equal? k "V") (open-in-split! 'vsplit #t)]
       [else void])]
    [else void]))

(define (normal-key! k)
  (let ([chord? (chord-hit? k)])
    ;; Any key but the chord's first one ends a chord in progress.
    (unless (equal? k (chord-first))
      (set! *chord-at* #f))
    (cond
      [chord?
       (set-cursor! (focused-view) *chord-cursor*)
       (set! *chord-at* #f)
       (request-close!)]
      [*pending* (pending-key! *pending* k)]
      [(eq? *mode* 'visual) (visual-key! k)]
      [else
       (when (equal? k (chord-first))
         (set! *chord-at* (instant/now))
         (set! *chord-cursor* (view-cursor (focused-view))))
       (cond
         [(member k '("j" "down")) (move-cursor! 1)]
         [(member k '("k" "up")) (move-cursor! -1)]
         [(member k '("G" "end")) (set-cursor! (focused-view) (length (view-lines (focused-view))))]
         [(equal? k "home") (set-cursor! (focused-view) 0)]
         [(member k '("C-d" "pgdn")) (move-cursor! (half-page))]
         [(member k '("C-u" "pgup")) (move-cursor! (- (half-page)))]
         [(member k '("h" "left")) (go-out!)]
         [(equal? k "H")
          (go-out!)
          (trim-right!)]
         [(member k '("l" "right")) (go-in!)]
         [(member k '("L" "ret"))
          (let ([r (go-in!)])
            (cond
              [(eq? r 'file) (request-close!)]
              [r (trim-right!)]
              [else void]))]
         [(member k '("q" "esc")) (request-close!)]
         [(equal? k "<") (trim-left!)]
         [(equal? k ">") (trim-right!)]
         [(equal? k "bs") (reset!)]
         [(equal? k "@") (reveal-cwd!)]
         [(equal? k "=") (synchronize!)]
         [(member k '("g" "d" "y" "c" "m" "'" "C-w")) (set! *pending* k)]
         [(member k '("i" "I")) (start-insert! (lambda (_) 0))]
         [(equal? k "a") (start-insert! (lambda (t) (min 1 (string-length t))))]
         [(equal? k "A") (start-insert! (lambda (t) (string-length t)))]
         [(member k '("S" "C")) (change-line!)]
         [(equal? k "o") (open-line! #t)]
         [(equal? k "O") (open-line! #f)]
         [(equal? k "p") (paste! #t)]
         [(equal? k "P") (paste! #f)]
         [(equal? k "u") (undo!)]
         [(equal? k "V")
          (unless (null? (view-lines (focused-view)))
            (set! *visual-start* (view-cursor (focused-view)))
            (set! *mode* 'visual))]
         [else void])])))

(define (visual-key! k)
  (cond
    [(member k '("j" "down")) (move-cursor! 1)]
    [(member k '("k" "up")) (move-cursor! -1)]
    [(member k '("G" "end")) (set-cursor! (focused-view) (length (view-lines (focused-view))))]
    [(equal? k "home") (set-cursor! (focused-view) 0)]
    [(member k '("d" "x"))
     (let ([b (visual-bounds)])
       (set! *mode* 'normal)
       (delete-range! (car b) (cdr b)))]
    [(equal? k "y")
     (let ([b (visual-bounds)])
       (set! *mode* 'normal)
       (yank-range! (car b) (cdr b))
       (set-cursor! (focused-view) (car b)))]
    [(member k '("esc" "V" "q")) (set! *mode* 'normal)]
    [else void]))

;;; --- drawing ---------------------------------------------------------------------------------

(define *screen-height* 24)
(define (max-lines) (max 1 (- *screen-height* 4)))

(define (fit-right s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [else (string-append (substring s 0 (- w 1)) "…")]))

(define (fit-left s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [else (string-append "…" (substring s (- (string-length s) (- w 1)) (string-length s)))]))

(define (pad s w)
  (let ([s (fit-right s w)])
    (string-append s (make-string (max 0 (- w (string-length s))) #\space))))

(define (scope s) (theme-scope-ref s))

(define (bg-of st) (style->bg st))

;; Text style over the popup background, with an optional background from `line-st`.
(define (with-bg st line-st)
  (if line-st
      (let ([b (style->bg line-st)])
        (if b (style-bg st b) st))
      st))

(define (popup-style) (scope "ui.popup"))

(define (frame-block border-st)
  (make-block (popup-style) border-st "all" "plain"))

(define (draw-box! buffer x y w h title title-st border-st)
  (let ([r (area x y w h)])
    (buffer/clear buffer r)
    (block/render buffer r (frame-block border-st))
    (when (and title (> w 4))
      (frame-set-string! buffer (+ x 1) y (fit-left (string-append " " title " ") (- w 2)) title-st))))

(define (icon-for line)
  (let ([name (trim-end-matches (trim (hash-ref line 'text)) "/")])
    (if (line-dir? line)
        (cons (glyph-dir-icon name) (glyph-dir-color name))
        (cons (glyph-icon name) (glyph-color name)))))

(define (draw-dir-column! buffer x y w v focused? title)
  (let* ([lines (view-lines v)]
         [n (length lines)]
         [height (clamp n 1 (max-lines))]
         [cursor (view-cursor v)]
         [scroll (let ([s (view-scroll v)])
                   (cond
                     [(< cursor s) cursor]
                     [(>= cursor (+ s height)) (+ (- cursor height) 1)]
                     [else (min s (max 0 (- n height)))]))]
         [modified? (view-modified? v)]
         [border-st (if modified? (style-fg (popup-style) (style->fg (scope "warning"))) (popup-style))]
         [title-st (if focused? (style-with-bold (popup-style)) (scope "ui.text.inactive"))]
         [text-st (scope "ui.text")]
         [dir-st (scope "ui.text.directory")]
         [cursor-st (scope "ui.menu.selected")]
         [selection-st (scope "ui.selection")]
         [vb (and focused? (eq? *mode* 'visual) (visual-bounds))])
    (set-view-scroll! v scroll)
    (draw-box! buffer x y (+ w 2) (+ height 2) title title-st border-st)
    (let loop ([i scroll])
      (when (and (< i n) (< i (+ scroll height)))
        (let* ([line (list-ref lines i)]
               [row (+ y 1 (- i scroll))]
               [on-cursor? (= i cursor)]
               [line-bg (cond
                          [(and vb (>= i (car vb)) (<= i (cdr vb))) selection-st]
                          [on-cursor? cursor-st]
                          [else #f])]
               [editing? (and focused? on-cursor? (eq? *mode* 'insert))]
               [text (if editing? *insert-text* (hash-ref line 'text))]
               [icon (icon-for (if editing? (hash-insert line 'text text) line))]
               [name-st (with-bg (if (line-dir? line) dir-st text-st) line-bg)])
          (when line-bg
            (frame-set-string! buffer (+ x 1) row (make-string w #\space) (with-bg text-st line-bg)))
          (frame-set-string! buffer (+ x 1) row (car icon) (with-bg (glyph-style (cdr icon)) line-bg))
          (frame-set-string! buffer (+ x 3) row (pad text (- w 2)) name-st)
          (when editing?
            (let* ([col (min *insert-caret* (- w 3))]
                   [under (if (< *insert-caret* (string-length text))
                              (substring text *insert-caret* (+ *insert-caret* 1))
                              " ")])
              (frame-set-string! buffer (+ x 3 col) row under (style-with-reversed name-st))))
          (loop (+ i 1)))))))

(define (read-preview path n)
  (or (hash-try-get *preview-cache* path)
      (let ([lines (with-handler
                    (lambda (_) (list "-Non-text file-"))
                    (let ([p (open-input-file path)])
                      (let loop ([acc '()] [i 0])
                        (if (>= i n)
                            (begin
                              (close-input-port p)
                              (reverse acc))
                            (let ([l (read-line-from-port p)])
                              (cond
                                [(eof-object? l)
                                 (close-input-port p)
                                 (reverse acc)]
                                [(string-contains? l (string (integer->char 0)))
                                 (close-input-port p)
                                 (list "-Non-text file-")]
                                [else
                                 (loop (cons (string-replace (trim-end-matches (trim-end-matches l "\n") "\r") "\t" "  ") acc)
                                       (+ i 1))]))))))])
        (set! *preview-cache* (hash-insert *preview-cache* path lines))
        lines)))

(define (draw-file-column! buffer x y w path title)
  (let* ([lines (if (path-exists? path) (read-preview path (max-lines)) '())]
         [height (clamp (length lines) 1 (max-lines))]
         [text-st (scope "ui.text")])
    (draw-box! buffer x y (+ w 2) (+ height 2) title (scope "ui.text.inactive") (popup-style))
    (let loop ([ls lines] [i 0])
      (when (and (pair? ls) (< i height))
        (frame-set-string! buffer (+ x 1) (+ y 1 i) (fit-right (car ls) w) text-st)
        (loop (cdr ls) (+ i 1))))))

(define (render _state rect buffer)
  (when *open?*
    (set! *screen-height* (area-height rect))
    (let* ([cols (area-width rect)]
           [range (visible-depth-range (length *branch*)
                                       *depth*
                                       cols
                                       *width-focus*
                                       *width-nofocus*
                                       *width-preview*
                                       *preview?*)]
           [y (area-y rect)])
      (let loop ([d (car range)] [x (area-x rect)])
        (when (<= d (cdr range))
          (let* ([p (list-ref *branch* d)]
                 [focused? (= d *depth*)]
                 [w0 (cond
                       [focused? *width-focus*]
                       [(and *preview?* (= d (+ *depth* 1))) *width-preview*]
                       [else *width-nofocus*])]
                 [w (max 1 (min w0 (- cols (- x (area-x rect)) 2)))]
                 [title (if (= d (car range)) (path-shorten p (home)) (path-basename p))])
            (when (> w 2)
              (if (dir-path? p)
                  (draw-dir-column! buffer x y w (get-view p) focused? title)
                  (draw-file-column! buffer x y w p title)))
            (loop (+ d 1) (+ x w 2)))))
      (case *mode*
        [(help) (draw-lines-box! buffer rect help-lines " mini-files help " #f)]
        [(confirm)
         (draw-lines-box! buffer
                          rect
                          (append (actions->lines *confirm-actions* (home)) (list "[y]es / [n]o"))
                          " confirm "
                          #t)]
        [(discard)
         (draw-lines-box! buffer
                          rect
                          (list "There are pending file system actions." "" "Close without synchronizing? [y]es / [n]o")
                          " mini-files "
                          #t)]
        [else void])
      (when *pending*
        (frame-set-string! buffer
                           (area-x rect)
                           (- (+ (area-y rect) (area-height rect)) 1)
                           (string-append " " *pending* " ")
                           (scope "ui.text.focus"))))))

;; A box of plain lines: at the top left (help, like mini.files) or centred (prompts).
(define (draw-lines-box! buffer rect lines title centred?)
  (let* ([w (min (- (area-width rect) 2) (+ 2 (apply max (map string-length (cons title lines)))))]
         [h (min (- (area-height rect) 2) (+ 2 (length lines)))]
         [x (if centred? (+ (area-x rect) (quotient (- (area-width rect) w) 2)) (area-x rect))]
         [y (if centred? (+ (area-y rect) (quotient (- (area-height rect) h) 2)) (area-y rect))]
         [text-st (scope "ui.text")])
    (draw-box! buffer x y w h (trim title) (style-with-bold (popup-style)) (popup-style))
    (let loop ([ls lines] [i 0])
      (when (and (pair? ls) (< i (- h 2)))
        (frame-set-string! buffer (+ x 1) (+ y 1 i) (fit-right (car ls) (- w 2)) text-st)
        (loop (cdr ls) (+ i 1))))))

(define help-lines
  (list "Close            │ q  Esc  jk"
        "Go in            │ l"
        "Go in plus       │ L  Enter (opens a file and closes)"
        "Go out           │ h"
        "Go out plus      │ H"
        "Mark goto        │ '<char>  ('' jumps back)"
        "Mark set         │ m<char>"
        "Reset            │ Backspace"
        "Reveal cwd       │ @"
        "Show help        │ g?"
        "Synchronize      │ ="
        "Trim left        │ <"
        "Trim right       │ >"
        "Toggle dotfiles  │ g."
        "Set cwd          │ gc"
        "Open in split    │ Ctrl-w s / v  (S / V: and close)"
        ""
        "Edit name        │ i  a  I  A  cc  S"
        "New entry        │ o  O  (end with / for a directory)"
        "Delete, yank     │ dd  yy, or V then d / y"
        "Paste            │ p  P  (after dd: move, after yy: copy)"
        "Undo             │ u"
        ""
        "Press any key to close this help"))
