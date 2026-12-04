;; coverage: a port of nvim-coverage (andythigpen/nvim-coverage) to Helix's Steel plugin system.
;;
;; Runs your tests with coverage (or reads the report they already wrote: lcov, cobertura xml,
;; go cover profile) and tints covered, uncovered and partly covered lines like IntelliJ does.
;; Helix has no line-highlight API, so a transparent component patches the row backgrounds; see
;; README.md.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/coverage/coverage.scm")
;;
;; Commands: :coverage-run, :coverage-stop, :coverage-load [file], :coverage-toggle,
;;           :coverage-clear, :coverage-summary, :coverage-next, :coverage-prev
;;
;; Options (all optional), with the defaults:
;;
;;   (coverage-configure! #:auto-reload? #t
;;                        #:covered-bg '(31 61 43)
;;                        #:uncovered-bg '(74 36 48)
;;                        #:partial-bg '(74 63 31)
;;                        #:show-covered? #t
;;                        #:gutter-width #f              ; #f: 4 + the line-number width (default gutters)
;;                        #:hide-inline-diagnostics? #t)

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require "helix/configuration.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)
(require-builtin steel/time)
(require "model.scm")
(require "summary.scm")

(provide coverage-run
         coverage-stop
         coverage-next
         coverage-prev
         coverage-load
         coverage-toggle
         coverage-clear
         coverage-summary
         coverage-statusline
         coverage-configure!)

;;; --- options ---------------------------------------------------------------------------

(define *auto-reload?* #t)
(define *covered-bg* '(31 61 43))
(define *uncovered-bg* '(74 36 48))
(define *partial-bg* '(74 63 31))
(define *show-covered?* #t)
(define *gutter-width* #f)
(define *hide-inline-diagnostics?* #t)

;;@doc
;; Change coverage options. All keywords are optional. Colors are (r g b) lists.
(define (coverage-configure! #:auto-reload? [auto-reload? *auto-reload?*]
                             #:covered-bg [covered *covered-bg*]
                             #:uncovered-bg [uncovered *uncovered-bg*]
                             #:partial-bg [partial *partial-bg*]
                             #:show-covered? [show-covered? *show-covered?*]
                             #:gutter-width [gutter-width *gutter-width*]
                             #:hide-inline-diagnostics? [hide? *hide-inline-diagnostics?*])
  (set! *auto-reload?* auto-reload?)
  (set! *covered-bg* covered)
  (set! *uncovered-bg* uncovered)
  (set! *partial-bg* partial)
  (set! *show-covered?* show-covered?)
  (set! *gutter-width* gutter-width)
  (set! *hide-inline-diagnostics?* hide?))

;;; --- state -----------------------------------------------------------------------------

;; The parsed report: file key -> (hash line status), or #f before the first load.
(define *report* #f)
(define *report-path* #f)
(define *report-mtime* #f)
(define *root* #f)
(define *visible?* #f)
(define *pushed?* #f)
;; doc path -> report key, or 'none. Cleared whenever the report changes.
(define *lookup* (hash))
;; Bumped on every load and clear, so a stale poll or parse ends.
(define *gen* 0)
(define *running?* #f)
(define *run-child* #f)
(define *run-started* #f)
(define *run-stopped?* #f)
;; The inline-diagnostics settings saved while the tint hides them: (cursor-line other-lines)
(define *saved-diagnostics* #f)

(define COMPONENT-NAME "coverage-overlay")

;;; --- files and processes ---------------------------------------------------------------

;; Run a program and return its stdout, or #f when it can't start or exits non-zero.
(define (capture program args)
  (with-handler
   (lambda (_) #f)
   (let* ([child (Ok->value (~> (command "sh" (append (list "-c" "exec \"$@\" 2>/dev/null </dev/null" "sh" program) args))
                                with-stdout-piped
                                spawn-process))]
          [out (read-port-to-string (child-stdout child))]
          [status (wait child)])
     (and (Ok? status) (equal? (Ok->value status) 0) out))))

(define (read-file path)
  (with-handler
   (lambda (_) #f)
   (let* ([p (open-input-file path)]
          [s (read-port-to-string p)])
     s)))

(define (workspace-root)
  (with-handler (lambda (_) (helix.static.get-helix-cwd)) (helix-find-workspace)))

(define (focused-path)
  (let ([p (editor-document->path (editor->doc-id (editor-focus)))])
    (and (string? p) p)))

;; The nearest directory at or above the focused file (or the working directory) that is a
;; project: holds Cargo.toml, go.mod, package.json, pyproject.toml, pubspec.yaml, ...
;; Returns (cons dir kind), or (cons workspace-root #f).
(define (project)
  (let ([start (let ([p (focused-path)]) (if p (parent-name p) (helix.static.get-helix-cwd)))])
    (let loop ([d start])
      (let ([kind (project-kind (lambda (f) (path-exists? (join-path d f))))])
        (cond
          [kind (cons d kind)]
          [else
           (let ([p (parent-name d)])
             (if (or (not (string? p)) (equal? p d) (equal? p "")) (cons (workspace-root) #f) (loop p)))])))))

(define (mtime-of path)
  (let ([out (capture "stat" (list "-c" "%Y" path))])
    (and out (trim out))))

;; The newest report that exists under `root`, or #f.
(define (discover root)
  (let ([found (filter path-exists? (map (lambda (c) (join-path root c)) (report-candidates)))])
    (cond
      [(null? found) #f]
      [(null? (cdr found)) (car found)]
      [else
       (let ([out (capture "ls" (cons "-t" found))])
         (if out (car (split-many (trim out) "\n")) (car found)))])))

(define (path-relative path root)
  (if (starts-with? path (string-append root "/")) (substring path (+ (string-length root) 1) (string-length path)) path))

;;; --- loading ---------------------------------------------------------------------------

;; Runs on a worker thread: reads and parses, returns a hash.
(define (load-job path root)
  (let ([text (read-file path)])
    (if (not text)
        (hash 'error (string-append "cannot read " path))
        (let* ([mod (read-file (join-path root "go.mod"))]
               [module (and mod (go-module-name mod))]
               [report (with-handler (lambda (e) #f) (parse-report text module))])
          (if report
              (hash 'report report 'mtime (mtime-of path))
              (hash 'error (string-append "unrecognised coverage format in " path)))))))

(define (load! path root quiet?)
  (set! *gen* (+ *gen* 1))
  (let ([g *gen*])
    (spawn-native-thread
     (lambda ()
       (let ([result (load-job path root)])
         (hx.with-context (lambda () (finish-load! g path root result quiet?))))))))

(define (finish-load! g path root result quiet?)
  (when (= g *gen*)
    (cond
      [(hash-contains? result 'error)
       (unless quiet? (set-error! (string-append "coverage: " (hash-ref result 'error))))]
      [else
       (set! *report* (hash-ref result 'report))
       (set! *report-path* path)
       (set! *report-mtime* (hash-ref result 'mtime))
       (set! *root* root)
       (set! *lookup* (hash))
       (show!)
       (unless quiet?
         (let* ([t (coverage-totals *report*)]
                [here (current-file-stats)])
           (set-status! (string-append "coverage: " (percent-text (car t) (cdr t)) " of " (number->string (cdr t)) " lines"
                                       (if here (string-append ", this file " (percent-text (car here) (cdr here))) "")
                                       " (" (path-relative path root) ")"))))
       (when *auto-reload?* (schedule-poll! g))])))

;; Reload quietly when the report file changes on disk.
(define (schedule-poll! g)
  (enqueue-thread-local-callback-with-delay
   2000
   (lambda ()
     (when (and (= g *gen*) *report-path* *auto-reload?*)
       (let ([m (mtime-of *report-path*)])
         (if (and m (not (equal? m *report-mtime*)))
             (load! *report-path* *root* #t)
             (schedule-poll! g)))))))

;;; --- showing and hiding ----------------------------------------------------------------

;; Inline diagnostics add screen rows under a line, which would shift the tint on every row
;; below. While the tint is on they're turned off; end-of-line diagnostics still show.
;;
;; Each :set sends the whole editor config, read before the previous :set landed, so two in a
;; row would undo each other. Options are set one at a time, and only those that change.
(define (set-options! pairs)
  (when (pair? pairs)
    (let ([k (car (car pairs))] [v (cdr (car pairs))])
      (when (not (equal? (to-string (get-config-option-value k)) v))
        (with-handler (lambda (_) void) (helix.set-option k v)))
      (when (pair? (cdr pairs))
        (enqueue-thread-local-callback-with-delay 30 (lambda () (set-options! (cdr pairs))))))))

(define DIAGNOSTIC-OPTIONS '("inline-diagnostics.cursor-line" "inline-diagnostics.other-lines"))

(define (hide-inline-diagnostics!)
  (when (and *hide-inline-diagnostics?* (not *saved-diagnostics*))
    (set! *saved-diagnostics*
          (with-handler (lambda (_) #f)
                        (map (lambda (k) (cons k (to-string (get-config-option-value k)))) DIAGNOSTIC-OPTIONS)))
    (when *saved-diagnostics*
      (set-options! (map (lambda (k) (cons k "disable")) DIAGNOSTIC-OPTIONS)))))

(define (restore-inline-diagnostics!)
  (when *saved-diagnostics*
    (set-options! *saved-diagnostics*)
    (set! *saved-diagnostics* #f)))

(define (show!)
  (set! *visible?* #t)
  (hide-inline-diagnostics!)
  (ensure-overlay!)
  (helix.redraw))

(define (hide!)
  (set! *visible?* #f)
  (restore-inline-diagnostics!)
  (helix.redraw))

;;; --- drawing ---------------------------------------------------------------------------

;; The tint is painted with a borderless block: `block/render` patches the style of every cell in
;; its area and leaves the cell's text alone, so syntax colors and inlay hints stay as they are.

(define (normal-mode?) (equal? (editor-mode) (string->editor-mode "normal")))

;; Width of the gutters (diagnostics, spacer, line numbers, spacer, diff) of Helix's default layout.
(define (gutter-width total-lines)
  (or *gutter-width* (+ 4 (max 3 (string-length (number->string total-lines))))))

(define (rgb->block c)
  (make-block (style-bg (style) (Color/rgb (car c) (cadr c) (caddr c))) (style) "none" "plain"))

(define (status-block status)
  (cond
    [(equal? status 'uncovered) (rgb->block *uncovered-bg*)]
    [(equal? status 'partial) (rgb->block *partial-bg*)]
    [*show-covered?* (rgb->block *covered-bg*)]
    [else #f]))

;; The report entry for `path`, or #f.
(define (coverage-for path)
  (and *report*
       (string? path)
       (let ([key (let ([c (hash-try-get *lookup* path)])
                    (if c
                        c
                        (let ([k (or (find-file-coverage *report* path *root*) 'none)])
                          (set! *lookup* (hash-insert *lookup* path k))
                          k)))])
         (and (not (equal? key 'none)) (hash-ref *report* key)))))

;; (covered . total) for the focused file, or #f.
(define (current-file-stats)
  (let ([lines (coverage-for (focused-path))])
    (and lines (file-stats lines))))

;; Lines of the primary selection that must keep Helix's own colors: (first . last).
(define (selection-lines cur-line)
  (let* ([sel (helix.static.current-highlighted-text!)]
         ;; line breaks inside the selection; one at its very end belongs to its last line
         [n (if (string? sel)
                (- (length (filter (lambda (c) (equal? c #\newline)) (string->list sel))) (if (ends-with? sel "\n") 1 0))
                0)]
         [n (max 0 n)])
    (cons (- cur-line n) (+ cur-line n))))

(define (render _state _rect buffer)
  (with-handler
   (lambda (_) void)
   (when (and *visible?* *report* (normal-mode?))
     (let* ([view (editor-focused-buffer-area)]
            [cur (current-cursor)]
            [pos (and cur (car cur))])
       (when (and view pos)
         (let* ([doc (editor->doc-id (editor-focus))]
                [lines (coverage-for (editor-document->path doc))])
           (when lines
             (paint! buffer view pos doc lines))))))))

;; The screen row of the cursor pins down which line is on which row: row r shows line
;; cursor-line - (cursor-row - r). That holds while no virtual rows are added, and soft wrap is off.
(define (paint! buffer view pos doc lines)
  (let* ([rope (editor->text doc)]
         [total (text.rope-len-lines rope)]
         [cur-line (helix.static.get-current-line-number)]
         [top (- cur-line (- (position-row pos) (area-y view)))]
         [sel (selection-lines cur-line)]
         [right (+ (area-x view) (area-width view))]
         [x (min right (+ (area-x view) (gutter-width total)))]
         [width (- right x)])
    (when (and (>= top 0) (> width 0))
      (let loop ([row (area-y view)])
        (when (< row (+ (area-y view) (area-height view)))
          (let ([ln (+ top (- row (area-y view)))])
            (when (and (< ln total) (not (and (>= ln (car sel)) (<= ln (cdr sel)))))
              (let* ([status (hash-try-get lines (+ ln 1))]
                     [blk (and status (status-block status))])
                (when blk
                  (block/render buffer (area x row width 1) blk)))))
          (loop (+ row 1)))))))

(define (ensure-overlay!)
  (unless *pushed?*
    (set! *pushed?* #t)
    (push-component! (new-component! COMPONENT-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event"
                                           (lambda (_ e) event-result/ignore)
                                           "cursor"
                                           (lambda (_ r) #f)
                                           "required_size"
                                           (lambda (_ size) size))))))

;;; --- running ---------------------------------------------------------------------------

(define (python-argv root)
  (cond
    [(path-exists? (join-path root ".venv/bin/python")) (list (join-path root ".venv/bin/python") "-m" "pytest")]
    [(path-exists? (join-path root "uv.lock")) (list "uv" "run" "pytest")]
    [else (list "python" "-m" "pytest")]))

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; Runs on a worker thread: picks the command, starts it and waits. `ctx` has 'kind 'root.
;; `started` is called (through the editor thread) with the child, so it can be stopped.
(define (run-job ctx started)
  (let* ([root (hash-ref ctx 'root)]
         [cmd (coverage-command (hash 'kind (hash-ref ctx 'kind) 'root root
                                      'package-json (read-file (join-path root "package.json"))
                                      'pubspec (read-file (join-path root "pubspec.yaml"))
                                      'python (python-argv root)
                                      'has-tool? (lambda (t) (and (which t) #t))))])
    (if (hash-contains? cmd 'error)
        (hash 'error (hash-ref cmd 'error))
        (let* ([argv (hash-ref cmd 'argv)]
               [report (hash-ref cmd 'report)]
               [before (mtime-of report)]
               [log (string-append (tmp-dir) "/hx-coverage-run.txt")]
               [child (with-handler
                       (lambda (_) #f)
                       (Ok->value
                        (spawn-process
                         (command "env"
                                  ;; color on, for the output window
                                  (append (list "-u" "NO_COLOR" "FORCE_COLOR=1" "CLICOLOR_FORCE=1" "CARGO_TERM_COLOR=always" "CI=true" "sh" "-c"
                                                "cd \"$1\" || exit 99; log=$2; mkdir -p \"$(dirname \"$3\")\"; shift 3; exec \"$@\" >\"$log\" 2>&1 </dev/null"
                                                "sh" root log report)
                                          argv)))))])
          (if (not child)
              (hash 'cmd cmd 'exit 127 'log (string-append "cannot start " (car argv)) 'fresh? #f)
              (begin
                (hx.with-context (lambda () (started child (hash-ref cmd 'label))))
                (let* ([status (wait child)]
                       [after (mtime-of report)])
                  (hash 'cmd cmd
                        'exit (if (Ok? status) (Ok->value status) 1)
                        'log (or (read-file log) "")
                        'fresh? (and after (not (equal? after before)))))))))))

(define (elapsed-text)
  (if *run-started*
      (let ([secs (quotient (duration->millis (instant/elapsed *run-started*)) 1000)])
        (string-append (number->string (quotient secs 60)) ":" (let ([s (remainder secs 60)]) (if (< s 10) (string-append "0" (number->string s)) (number->string s)))))
      ""))

;; While a run is going, keep the statusline's clock moving.
(define (run-tick!)
  (when *running?*
    (helix.redraw)
    (enqueue-thread-local-callback-with-delay 1000 run-tick!)))

(define (run-finished! root result)
  (set! *running?* #f)
  (set! *run-child* #f)
  (cond
    [*run-stopped?* (set-status! "coverage: stopped")]
    [(hash-contains? result 'error) (set-error! (string-append "coverage: " (hash-ref result 'error)))]
    [else
     (let ([cmd (hash-ref result 'cmd)])
       (cond
         [(hash-ref result 'fresh?)
          (unless (equal? (hash-ref result 'exit) 0)
            (set-warning! "coverage: some tests failed; showing the coverage they produced"))
          (load! (hash-ref cmd 'report) root #f)]
         [else
          (set-error! (string-append "coverage: " (hash-ref cmd 'label) " wrote no report (exit "
                                     (number->string (hash-ref result 'exit)) ")"))
          (show-log! (string-append (hash-ref cmd 'label) " output")
                     (string-append "$ " (string-join (hash-ref cmd 'argv) " ") "\n\n" (hash-ref result 'log)))]))])
  (helix.redraw))

;;@doc
;; Run the tests with coverage
(define (coverage-run)
  (cond
    [*running?* (set-error! "coverage: a run is already in progress, :coverage-stop cancels it")]
    [else
     (let* ([p (project)] [root (car p)] [ctx (hash 'kind (cdr p) 'root root)])
       (let ([doc (editor->doc-id (editor-focus))])
         (when (editor-document-dirty? doc) (helix.write)))
       (set! *running?* #t)
       (set! *run-stopped?* #f)
       (set! *run-started* (instant/now))
       (set-status! (string-append "coverage: starting in " root " ..."))
       (run-tick!)
       (spawn-native-thread
        (lambda ()
          (let ([result (run-job ctx (lambda (child label)
                                       (set! *run-child* child)
                                       (set-status! (string-append "coverage: running " label " in " root " ..."))))])
            (hx.with-context (lambda () (run-finished! root result)))))))]))

;;@doc
;; Stop the coverage run
(define (coverage-stop)
  (if (and *running?* *run-child*)
      (begin
        (set! *run-stopped?* #t)
        (with-handler (lambda (_) void) (kill *run-child*)))
      (set-status! "coverage: nothing is running")))

;;; --- commands --------------------------------------------------------------------------

;;@doc
;; Load a coverage report
(define (coverage-load . args)
  (let* ([root (car (project))]
         [path (cond
                 [(and (pair? args) (string? (car args)) (not (equal? (car args) "")))
                  (let ([a (car args)]) (if (starts-with? a "/") a (join-path root a)))]
                 [else (or (discover root) (discover (workspace-root)))])])
    (cond
      [(not path) (set-error! "coverage: no report found; :coverage-run runs the tests with coverage")]
      [(not (path-exists? path)) (set-error! (string-append "coverage: no such file " path))]
      [else (load! path root #f)])))

;;@doc
;; Toggle the coverage tint
(define (coverage-toggle)
  (cond
    [(not *report*) (coverage-load)]
    [*visible?* (hide!)]
    [else (show!)]))

;;@doc
;; Clear the loaded coverage
(define (coverage-clear)
  (set! *gen* (+ *gen* 1))
  (set! *report* #f)
  (set! *report-path* #f)
  (set! *lookup* (hash))
  (hide!))

(define (counts-of lines)
  (let loop ([vs (hash-values->list lines)] [c 0] [u 0] [p 0])
    (cond
      [(null? vs) (list c u p)]
      [(equal? (car vs) 'uncovered) (loop (cdr vs) c (+ u 1) p)]
      [(equal? (car vs) 'partial) (loop (cdr vs) c u (+ p 1))]
      [else (loop (cdr vs) (+ c 1) u p)])))

(define (row name path lines-counts)
  (let* ([c (car lines-counts)] [u (cadr lines-counts)] [p (caddr lines-counts)])
    (hash 'name name 'path path 'covered (+ c p) 'total (+ c u p) 'missed u 'partial p)))

;; Open `path` at `line` (1-based, or #f) in the focused view or a split.
(define (open-at! path line how)
  (cond
    [(not (path-exists? path)) (set-error! (string-append "coverage: file not found " path))]
    [else
     (cond
       [(equal? how 'vsplit) (helix.vsplit path)]
       [(equal? how 'hsplit) (helix.hsplit path)]
       [else (helix.open path)])
     (when line
       (helix.goto (number->string line))
       (helix.static.align_view_center))]))

;;@doc
;; Show coverage by file
(define (coverage-summary)
  (if (not *report*)
      (set-error! "coverage: nothing loaded; :coverage-run or :coverage-load")
      (let* ([root *root*]
             [report *report*]
             [rows (map (lambda (k)
                          (let* ([path (if (starts-with? k "/") k (join-path root k))]
                                 [lines (hash-ref report k)])
                            (hash-insert (row (path-relative path root) path (counts-of lines))
                                         'ranges (line-ranges lines '(uncovered partial)))))
                        (hash-keys->list report))]
             [total (let loop ([rs rows] [c 0] [u 0] [p 0])
                      (if (null? rs)
                          (hash-insert (row "TOTAL" #f (list (- c p) u p)) 'ranges '())
                          (loop (cdr rs) (+ c (hash-ref (car rs) 'covered)) (+ u (hash-ref (car rs) 'missed)) (+ p (hash-ref (car rs) 'partial)))))]
             [here (let ([fp (focused-path)]) (and fp (path-relative fp root)))]
             [here (and here (let loop ([rs rows]) (cond [(null? rs) #f] [(equal? (hash-ref (car rs) 'name) here) here] [else (loop (cdr rs))])))])
        (show-summary! (string-append "Coverage  " (percent-text (hash-ref total 'covered) (hash-ref total 'total))
                                      "  " (number->string (hash-ref total 'covered)) "/" (number->string (hash-ref total 'total)) " lines")
                       rows
                       total
                       here
                       open-at!
                       coverage-run
                       coverage-toggle)
        void)))

;; Jump to the next (1) or previous (-1) uncovered or partly covered range in the focused file.
(define (jump-range! dir)
  (let* ([lines (coverage-for (focused-path))]
         [ranges (and lines (line-ranges lines '(uncovered partial)))]
         [target (and ranges (next-range-start ranges (+ 1 (helix.static.get-current-line-number)) dir))])
    (cond
      [(not *report*) (set-error! "coverage: nothing loaded")]
      [(not lines) (set-error! "coverage: no coverage for this file")]
      [(not target) (set-status! "coverage: every line here is covered")]
      [else
       (helix.goto (number->string target))
       (helix.static.align_view_center)])))

;;@doc
;; Jump to the next uncovered lines
(define (coverage-next) (jump-range! 1))

;;@doc
;; Jump to the previous uncovered lines
(define (coverage-prev) (jump-range! -1))

;;@doc
;; Coverage of the focused file for a statusline, like "☂ 68.6%", or "" when there is none.
(define (coverage-statusline)
  (if (and *visible?* *report* (not *running?*))
      (let ([s (current-file-stats)])
        (if s (string-append "☂ " (percent-text (car s) (cdr s))) ""))
      (if *running?* (string-append "☂ running " (elapsed-text)) "")))
