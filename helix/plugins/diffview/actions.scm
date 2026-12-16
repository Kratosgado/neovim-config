;; actions.scm: what the panel does: refresh the status, stage / unstage / restore, open a
;; file's diff, show a file's history. Git runs on worker threads (git.scm).
;; Part of diffview, see diffview.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require "model.scm")
(require "state.scm")
(require "git.scm")
(require "plugins/mini-diff/mini-diff.scm")
(require-builtin helix/core/text as text.)

(provide current-dir
         visible-rows
         current-row
         message!
         refresh!
         refresh-quiet!
         row-entries
         abs-path
         stage-rows!
         unstage-rows!
         restore-rows!
         checkout-side!
         stage-all!
         unstage-all!
         commit!
         open-row!
         open-history!
         open-commit!
         open-since-commit!
         close-history!
         first-conflict-line
         file-conflicts?
         read-file
         ask!
         move!
         open-merge!
         merge-sync!
         merge-close!
         merge-file)

;;; --- small helpers ---------------------------------------------------------------------

(define (read-file path)
  (with-handler
   (lambda (_) "")
   (let* ([port (open-input-file path)]
          [text (read-port-to-string port)])
     (close-input-port port)
     text)))

(define (message! level text)
  (set-box! *message* (cons level text))
  (if (equal? level 'error) (set-error! text) (set-status! text)))

(define (first-line s)
  (let ([ls (filter (lambda (l) (not (equal? (trim l) ""))) (split-many s "\n"))])
    (if (pair? ls) (car ls) "")))

;; The directory git runs in: the repository once known, else the focused file's, else the workspace.
(define (current-dir)
  (or (unbox *root*)
      (let ([path (with-handler (lambda (_) #f) (editor-document->path (editor->doc-id (editor-focus))))])
        (if (string? path) (file-parent path) (helix-find-workspace)))))

(define (abs-path rel) (string-append (unbox *root*) "/" rel))

(define (contains-ci? s sub)
  (or (equal? sub "") (and (string-contains? (string-downcase s) (string-downcase sub)) #t)))

;; Panel rows with the filter applied.
(define (visible-rows)
  (let ([f (unbox *filter*)])
    (panel-rows (filter (lambda (e) (contains-ci? (hash-ref e 'path) f)) (unbox *entries*)) (unbox *collapsed*))))

(define (current-row rows)
  (and (pair? rows) (list-ref rows (max 0 (min (unbox *cursor*) (- (length rows) 1))))))

(define (move! d count)
  (set-box! *cursor* (max 0 (min (- count 1) (+ (unbox *cursor*) d)))))

;; A confirmation prompt: `action` runs on y / enter.
(define (ask! message action)
  (set-box! *confirm* (hash 'message message 'action action))
  (set-box! *mode* 'confirm))

;;; --- status ----------------------------------------------------------------------------

;; Read the repository's status again. `then` runs once the entries are in.
(define (refresh! then) (refresh-status! then #t))

;; The same, without the "loading…" header or error messages: for the background poll.
(define (refresh-quiet!) (refresh-status! #f #f))

(define (refresh-status! then loud?)
  (let ([g (+ 1 (unbox *gen*))]
        [dir (current-dir)])
    (set-box! *gen* g)
    (when loud? (set-box! *loading?* #t))
    (git-async dir '("rev-parse" "--show-toplevel") #f
               (lambda (res)
                 (cond
                   [(not (equal? g (unbox *gen*))) void]
                   [(not (car res))
                    (set-box! *loading?* #f)
                    (when loud?
                      (set-box! *entries* '())
                      (message! 'error "diffview: not inside a git repository"))
                    (helix.redraw)]
                   [else
                    (let ([root (trim (cdr res))])
                      (set-box! *root* root)
                      (git-async root '("status" "--porcelain=v2" "-z" "--branch" "--untracked-files=all") #f
                                 (lambda (st)
                                   (when (equal? g (unbox *gen*))
                                     (set-box! *loading?* #f)
                                     (when (car st)
                                       (set-box! *entries* (parse-status (cdr st)))
                                       (set-box! *branch* (parse-branch (cdr st))))
                                     (when (and loud? (not (car st)))
                                       (message! 'error (string-append "diffview: " (first-line (cdr st)))))
                                     (set-box! *cursor* (max 0 (min (unbox *cursor*) (- (length (visible-rows)) 1))))
                                     (when then (then))
                                     (helix.redraw)))))])))))

;;; --- stage, unstage, restore -----------------------------------------------------------

;; The entries a row stands for: a file row its entry, a header row all entries of its group.
(define (row-entries row)
  (cond
    [(not row) '()]
    [(equal? (hash-ref row 'kind) 'file) (list (hash-ref row 'entry))]
    [else (let ([g (hash-ref row 'group)])
            (filter (lambda (e) (equal? (hash-ref e 'group) g)) (unbox *entries*)))]))

(define (paths-of entries) (map (lambda (e) (hash-ref e 'path)) entries))

;; Run git in the repository, say `done` on success or git's first error line, then refresh.
(define (git-then! args done)
  (git-async (unbox *root*) args #t
             (lambda (res)
               (if (car res)
                   (message! 'info done)
                   (message! 'error (string-append "diffview: " (first-line (cdr res)))))
               (refresh! #f))))

(define (file-conflicts? rel) (> (count-conflicts (read-file (abs-path rel))) 0))

(define (do-stage! paths)
  (git-then! (append '("add" "--") paths) (string-append "staged " (number->string (length paths)) " file(s)")))

(define (stage-rows! row)
  (let* ([es (row-entries row)]
         [paths (paths-of es)])
    (cond
      [(null? paths) void]
      [(equal? (hash-ref (car es) 'group) 'staged) (message! 'info "diffview: already staged")]
      [(pair? (filter file-conflicts? paths))
       (ask! "A file still has conflict markers. Stage anyway?" (lambda () (do-stage! paths)))]
      [else (do-stage! paths)])))

(define (unstage-rows! row)
  (let* ([es (row-entries row)]
         [paths (paths-of es)])
    (cond
      [(null? paths) void]
      [(not (equal? (hash-ref (car es) 'group) 'staged)) (message! 'info "diffview: not staged")]
      [else (git-then! (append '("reset" "-q" "--") paths) (string-append "unstaged " (number->string (length paths)) " file(s)"))])))

(define (restore-rows! row)
  (let* ([es (row-entries row)]
         [paths (paths-of es)]
         [g (and (pair? es) (hash-ref (car es) 'group))])
    (cond
      [(null? paths) void]
      [(equal? g 'staged) (message! 'error "diffview: unstage first, then restore")]
      [else
       (let ([what (cond [(equal? g 'untracked) "Delete"] [(equal? g 'conflict) "Re-create the conflict markers of"] [else "Discard the changes of"])]
             [args (cond [(equal? g 'untracked) (append '("clean" "-fdq" "--") paths)]
                         [(equal? g 'conflict) (append '("checkout" "--merge" "--") paths)]
                         [else (append '("checkout" "--") paths)])])
         (ask! (string-append what " " (if (= (length paths) 1) (car paths) (string-append (number->string (length paths)) " files")) "?")
               (lambda () (git-then! args "restored"))))])))

;; Take a whole side of a conflicted file: `git checkout --ours|--theirs`.
(define (checkout-side! row side)
  (let ([es (filter (lambda (e) (equal? (hash-ref e 'group) 'conflict)) (row-entries row))])
    (if (null? es)
        (message! 'error "diffview: not a conflicted file")
        (let ([paths (paths-of es)])
          (ask! (string-append "Take " side " for " (if (= (length paths) 1) (car paths) (string-append (number->string (length paths)) " files")) "?")
                (lambda ()
                  (git-then! (append (list "checkout" (string-append "--" side) "--") paths) (string-append "took " side))))))))

(define (stage-all!) (git-then! '("add" "-A") "staged everything"))
(define (unstage-all!) (git-then! '("reset" "-q") "unstaged everything"))

(define (commit! msg)
  (if (equal? (trim msg) "")
      (message! 'error "diffview: empty commit message")
      (git-then! (list "commit" "-m" msg) "committed")))

;;; --- opening diffs ---------------------------------------------------------------------

;; The line (1-based) of the first conflict of a file, or #f.
(define (first-conflict-line rel)
  (let ([rs (parse-conflicts (read-file (abs-path rel)))])
    (and (pair? rs) (+ 1 (hash-ref (car rs) 'start)))))

(define SHOW-SCRIPT
  (string-append "root=$1; shift; "
                 "while [ $# -gt 1 ]; do mkdir -p \"$(dirname \"$1\")\"; "
                 "git -C \"$root\" show \"$2\" >\"$1\" 2>/dev/null || : >\"$1\"; shift 2; done"))

(define (snapshot-path label rel)
  (string-append (tmp-dir) "/hx-diffview/" label "/" rel))

;; Write `spec` versions of files to scratch files and call `then` when done.
;; `pairs`: list of (out . spec).
(define (snapshots! pairs then)
  (sh-async SHOW-SCRIPT
            (cons (unbox *root*) (apply append (map (lambda (p) (list (car p) (cdr p))) pairs)))
            (lambda (res) (then))))

(define (focus-editor!) (set-box! *focused?* #f))

;; Open `file` with mini-diff's overlay comparing it with `base` (#f: the git index): removed lines
;; are shown again in red, added lines green, changed lines blue. Only the focused view can be painted,
;; so a diff is one view rather than two side by side.
(define (show-diff! file base)
  (focus-editor!)
  (helix.open file)
  ;; the focused document changes once the open went through, so find the buffer by its path
  (enqueue-thread-local-callback
   (lambda ()
     (let ([doc (doc-for-path file)])
       (when doc
         (with-handler (lambda (_) void) (mini-diff-compare! doc base)))))))

(define (doc-for-path path)
  (let ([hit (filter (lambda (d) (equal? (editor-document->path d) path)) (editor-all-documents))])
    (and (pair? hit) (car hit))))

;;; --- merge layout --------------------------------------------------------------------

;; A conflicted file opens as three views, like diffview.nvim's diff3_horizontal:
;;   ours (git stage 2) | the working file with its markers | theirs (stage 3)
;; The sides are snapshot files. Only the focused view can be tinted, so the conflict tint and
;; the resolve keys work in the middle view; the sides follow the conflict under the cursor.
;; (hash 'work path 'ours path 'theirs path 'views (hash 'ours id 'work id 'theirs id)), or #f.
(define *merge* (box #f))

;; The working file of the open merge layout, or #f.
(define (merge-file) (let ([m (unbox *merge*)]) (and m (hash-ref m 'work))))

;; The view still exists and shows `path`.
(define (view-shows? view path)
  (with-handler (lambda (_) #f) (equal? (editor-document->path (editor->doc-id view)) path)))

(define (merge-view role)
  (let ([m (unbox *merge*)])
    (and m
         (let ([v (hash-ref (hash-ref m 'views) role)])
           (and (view-shows? v (hash-ref m role)) v)))))

(define (goto-center! line)
  (helix.goto (number->string line))
  (helix.static.align_view_center))

;; Scroll the side views to the conflict under the cursor of the middle view (or the next one).
;; Does nothing unless the middle view is focused.
(define (merge-sync!)
  (let* ([m (unbox *merge*)]
         [work-view (merge-view 'work)])
    (when (and work-view (equal? (editor-focus) work-view))
      (let* ([regions (parse-conflicts (text.rope->string (editor->text (editor->doc-id work-view))))]
             [line (helix.static.get-current-line-number)]
             [r (or (region-at regions line) (next-region regions line 1))])
        (when r
          (with-handler
           (lambda (_) void)
           (for-each (lambda (role)
                       (let ([v (merge-view role)])
                         (when v
                           (editor-set-focus! v)
                           (goto-center! (+ 1 (side-line regions r role (read-file (hash-ref m role))))))))
                     '(ours theirs)))
          (editor-set-focus! work-view))))))

;; Close the side views of the merge layout (and their snapshot buffers), keeping the middle one.
(define (merge-close!)
  (let ([m (unbox *merge*)])
    (when m
      (for-each (lambda (role)
                  (let ([v (merge-view role)])
                    (when v
                      (with-handler (lambda (_) void)
                        (editor-set-focus! v)
                        (helix.buffer-close)
                        (when (equal? (editor-focus) v) (helix.static.wclose))))))
                '(ours theirs))
      (let ([w (merge-view 'work)]) (when w (editor-set-focus! w)))
      (set-box! *merge* #f))))

;; Open the merge layout for the conflicted file `rel` and put the cursor on its first conflict.
(define (open-merge! rel)
  (let* ([work (abs-path rel)]
         [regions (parse-conflicts (read-file work))]
         [label (lambda (key) (if (pair? regions) (hash-ref (car regions) key) ""))]
         [ours-name (side-name (label 'ours-label) (unbox *branch*))]
         [theirs-name (side-name (label 'theirs-label) #f)]
         [ours (snapshot-path (side-dir "ours" ours-name) rel)]
         [theirs (snapshot-path (side-dir "theirs" theirs-name) rel)]
         [named (lambda (side name) (if name (string-append side " " name) side))])
    (snapshots!
     (list (cons ours (string-append ":2:" rel)) (cons theirs (string-append ":3:" rel)))
     (lambda ()
       (merge-close!)
       (focus-editor!)
       ;; vsplit puts the new view right of the focused one and focuses it
       (helix.open ours)
       (with-handler (lambda (_) void) (helix.reload))
       (let ([ours-view (editor-focus)])
         (helix.vsplit work)
         (let ([work-view (editor-focus)])
           (helix.vsplit theirs)
           (with-handler (lambda (_) void) (helix.reload))
           (let ([theirs-view (editor-focus)])
             (set-box! *merge* (hash 'work work 'ours ours 'theirs theirs
                                     'views (hash 'ours ours-view 'work work-view 'theirs theirs-view)))
             (editor-set-focus! work-view)
             (let ([l (first-conflict-line rel)])
               (when l (goto-center! l)))
             (merge-sync!)
             (message! 'info (string-append "diffview: " (named "ours" ours-name) " | result | "
                                            (named "theirs" theirs-name))))))))))

(define (open-row! row)
  (when (and row (equal? (hash-ref row 'kind) 'file))
    (let* ([e (hash-ref row 'entry)]
           [rel (hash-ref e 'path)]
           [orig (or (hash-ref e 'orig) rel)]
           [g (hash-ref e 'group)]
           [letter (hash-ref e 'letter)]
           [work (abs-path rel)])
      (cond
        [(equal? g 'conflict) (open-merge! rel)]
        [(equal? g 'untracked)
         (merge-close!)
         (focus-editor!)
         (helix.open work)]
        [(and (equal? g 'unstaged) (equal? letter "D"))
         (let ([index (snapshot-path "index" rel)])
           (snapshots! (list (cons index (string-append ":" rel))) (lambda () (merge-close!) (focus-editor!) (helix.open index))))]
        [(equal? g 'unstaged) (merge-close!) (show-diff! work #f)]
        [else
         (let ([head (snapshot-path "head" orig)]
               [index (snapshot-path "index" rel)])
           (snapshots! (list (cons head (string-append "HEAD:" orig)) (cons index (string-append ":" rel)))
                       (lambda () (merge-close!) (show-diff! index head))))]))))

;;; --- file history ----------------------------------------------------------------------

(define LOG-FORMAT "--format=%h%x1f%H%x1f%an%x1f%ar%x1f%s")

;; Show the commits that touched `rel` (a path relative to the repository), following renames.
(define (open-history! rel)
  (set-box! *history-path* rel)
  (set-box! *history* '())
  (set-box! *mode* 'history)
  (set-box! *cursor* 0)
  (set-box! *scroll* 0)
  (set-box! *loading?* #t)
  (git-async (unbox *root*) (list "log" "--follow" "-n" "300" LOG-FORMAT "--" rel) #f
             (lambda (res)
               (set-box! *loading?* #f)
               (if (car res)
                   (set-box! *history* (parse-log (cdr res)))
                   (message! 'error "diffview: git log failed"))
               (helix.redraw))))

(define (close-history!)
  (set-box! *mode* 'files)
  (set-box! *history-path* #f)
  (set-box! *history* '())
  (set-box! *cursor* 0)
  (set-box! *scroll* 0))

;; What the commit changed: its version of the file, compared with its parent's.
(define (open-commit! commit)
  (let* ([rel (unbox *history-path*)]
         [h (hash-ref commit 'hash)]
         [short (hash-ref commit 'short)]
         [before (snapshot-path (string-append short "^") rel)]
         [after (snapshot-path short rel)])
    (snapshots! (list (cons before (string-append h "^:" rel)) (cons after (string-append h ":" rel)))
                (lambda ()
                  (show-diff! after before)
                  (message! 'info (string-append "diffview: changes made by " short " (" (hash-ref commit 'subject) ")"))))))

;; The working file compared with the commit's version: what changed since that commit.
(define (open-since-commit! commit)
  (let* ([rel (unbox *history-path*)]
         [h (hash-ref commit 'hash)]
         [short (hash-ref commit 'short)]
         [at (snapshot-path short rel)])
    (snapshots! (list (cons at (string-append h ":" rel)))
                (lambda ()
                  (show-diff! (abs-path rel) at)
                  (message! 'info (string-append "diffview: changes since " short "; <space>go turns the overlay off"))))))
