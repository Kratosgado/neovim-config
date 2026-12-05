;; mini-diff: a port of the overlay of mini.diff (nvim-mini/mini.diff) to Helix's Steel plugin system.
;;
;; Toggles a tint on the lines that differ from git's index: added lines green, changed lines
;; blue, and the line below removed text red. Helix has no virtual lines, so the removed text is
;; shown in a small box under the line while the cursor is on that hunk. Unsaved buffers are compared as they are, and untracked files show as all added.
;; Like coverage, the tint is painted by a transparent component; see README.md.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/mini-diff/mini-diff.scm")
;;
;; Commands: :mini-diff-toggle, :mini-diff-next, :mini-diff-prev, :mini-diff-refresh
;;
;; Options (all optional), with the defaults:
;;
;;   (mini-diff-configure! #:add-bg '(31 61 43)
;;                         #:change-bg '(31 50 80)
;;                         #:delete-bg '(74 36 48)
;;                         #:delete-fg '(255 160 170)   ; text color of the removed lines box
;;                         #:peek-removed? #t           ; show removed text under the cursor's hunk
;;                         #:delay 150                  ; ms to wait after an edit before diffing
;;                         #:gutter-width #f            ; #f: 4 + the line-number width (default gutters)
;;                         #:hide-inline-diagnostics? #t)

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require "helix/configuration.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)
(require "plugins/mini-diff/model.scm")

(provide mini-diff-toggle
         mini-diff-next
         mini-diff-prev
         mini-diff-refresh
         mini-diff-configure!
         mini-diff-compare!)

;;; --- options ---------------------------------------------------------------------------

(define *add-bg* '(31 61 43))
(define *change-bg* '(31 50 80))
(define *delete-bg* '(74 36 48))
(define *delete-fg* '(255 160 170))
(define *peek-removed?* #t)
(define *delay* 150)
(define *gutter-width* #f)
(define *hide-inline-diagnostics?* #t)

;;@doc
;; Change mini-diff options. All keywords are optional. Colors are (r g b) lists.
(define (mini-diff-configure! #:add-bg [add *add-bg*]
                              #:change-bg [change *change-bg*]
                              #:delete-bg [delete *delete-bg*]
                              #:delete-fg [delete-fg *delete-fg*]
                              #:peek-removed? [peek? *peek-removed?*]
                              #:delay [delay *delay*]
                              #:gutter-width [gutter-width *gutter-width*]
                              #:hide-inline-diagnostics? [hide? *hide-inline-diagnostics?*])
  (set! *add-bg* add)
  (set! *change-bg* change)
  (set! *delete-bg* delete)
  (set! *delete-fg* delete-fg)
  (set! *peek-removed?* peek?)
  (set! *delay* delay)
  (set! *gutter-width* gutter-width)
  (set! *hide-inline-diagnostics?* hide?))

;;; --- state -----------------------------------------------------------------------------

(define *visible?* #f)
(define *pushed?* #f)
;; doc key -> (hash 'hunks hunks 'lines line->kind 'total n), from the last finished diff.
(define *results* (hash))
;; doc key -> generation; a diff that finishes under an older generation is dropped.
(define *gens* (hash))
;; doc key -> (hash 'path file 'reverse? bool): compare the buffer with that file instead of the
;; git index. 'reverse? swaps the colors (the buffer is the old side), see mini-diff-compare!.
(define *bases* (hash))
(define *saved-diagnostics* #f)

(define COMPONENT-NAME "mini-diff-overlay")

(define (doc-key doc-id) (doc-id->usize doc-id))
(define (focused-doc) (editor->doc-id (editor-focus)))

;;; --- diffing ---------------------------------------------------------------------------

;; Run a program and return its stdout, or #f when it can't start or exits non-zero.
(define (capture program args)
  (with-handler
   (lambda (_)
     #f)
   (let* ([child (Ok->value (~> (command "sh" (append (list "-c" "exec \"$@\" 2>/dev/null </dev/null" "sh" program) args))
                                with-stdout-piped
                                spawn-process))]
          [out (read-port-to-string (child-stdout child))]
          [status (wait child)])
     (and (Ok? status) (equal? (Ok->value status) 0) out))))

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; Fails (#f) outside a repository and for ignored files. A file the index doesn't have is
;; compared with an empty one. `diff` exits 1 when the files differ, which is not a failure.
(define DIFF-SCRIPT
  (string-append "dir=$1; name=$2; base=$3; buf=$4; "
                 "git -C \"$dir\" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 2; "
                 "git -C \"$dir\" check-ignore -q -- \"$name\" && exit 2; "
                 "git -C \"$dir\" show \":./$name\" >\"$base\" 2>/dev/null || : >\"$base\"; "
                 "diff -U0 \"$base\" \"$buf\"; [ $? -le 1 ]"))

;; Runs on a worker thread: only reads its arguments. Returns the diff text, or #f.
;; Compare with a given file instead of the index. `diff` exits 1 when the files differ.
(define COMPARE-SCRIPT "diff -U0 \"$1\" \"$2\"; [ $? -le 1 ]")

(define (diff-job path contents tmp base-file)
  (with-handler
   (lambda (_) #f)
   (let ([buf (string-append tmp ".buf")]
         [base (string-append tmp ".base")])
     (let ([port (open-output-file buf #:exists 'truncate)])
       (write-string contents port)
       (close-output-port port))
     (let ([out (if base-file
                    (capture "sh" (list "-c" COMPARE-SCRIPT "sh" base-file buf))
                    (capture "sh" (list "-c" DIFF-SCRIPT "sh" (parent-name path) (file-name path) base buf)))])
       (with-handler (lambda (_) void) (begin (delete-file! buf) (delete-file! base)))
       out))))

(define (file-name path)
  (let ([parts (split-many path "/")]) (list-ref parts (- (length parts) 1))))

(define (refresh-doc! doc)
  (let* ([key (doc-key doc)]
         [path (editor-document->path doc)]
         [g (+ 1 (or (hash-try-get *gens* key) 0))]
         [override (hash-try-get *bases* key)]
         [base-file (and override (hash-ref override 'path))])
    (set! *gens* (hash-insert *gens* key g))
    (when (string? path)
      (let* ([rope (editor->text doc)]
             [contents (text.rope->string rope)]
             [total (max 1 (text.rope-len-lines rope))]
             [tmp (string-append (tmp-dir) "/hx-mini-diff-" (number->string key))])
        (spawn-native-thread
         (lambda ()
           (let ([out (diff-job path contents tmp base-file)])
             (hx.with-context (lambda () (finish! key g out total))))))))))

(define (finish! key g out total)
  (when (equal? g (hash-try-get *gens* key))
    (let ([hunks (if out (parse-hunks out) '())])
      (set! *results* (hash-insert *results* key (hash 'hunks hunks 'lines (hunks->lines hunks total) 'total total)))
      (when *visible?* (helix.redraw)))))

;; Diff the focused document once edits stop for *delay* ms.
(define (refresh-soon! doc)
  (when *visible?*
    (let* ([key (doc-key doc)]
           [mark (+ 1 (or (hash-try-get *gens* key) 0))])
      (set! *gens* (hash-insert *gens* key mark))
      (enqueue-thread-local-callback-with-delay
       *delay*
       (lambda ()
         (when (and *visible?* (equal? mark (hash-try-get *gens* key)))
           (refresh-doc! doc)))))))

;;; --- showing and hiding ----------------------------------------------------------------

;; Same reason and method as coverage.scm: inline diagnostics add screen rows, which would shift
;; the tint. If they are already off (coverage did it), nothing is saved or restored here.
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
    (let ([current (with-handler (lambda (_) #f)
                                 (map (lambda (k) (cons k (to-string (get-config-option-value k)))) DIAGNOSTIC-OPTIONS))])
      (when (and current (pair? (filter (lambda (p) (not (equal? (cdr p) "disable"))) current)))
        (set! *saved-diagnostics* current)
        (set-options! (map (lambda (k) (cons k "disable")) DIAGNOSTIC-OPTIONS))))))

(define (restore-inline-diagnostics!)
  (when *saved-diagnostics*
    (set-options! *saved-diagnostics*)
    (set! *saved-diagnostics* #f)))

(define (show!)
  (set! *visible?* #t)
  (hide-inline-diagnostics!)
  (ensure-overlay!)
  (refresh-doc! (focused-doc))
  (helix.redraw))

(define (hide!)
  (set! *visible?* #f)
  (restore-inline-diagnostics!)
  (helix.redraw))

;;; --- drawing ---------------------------------------------------------------------------

;; The tint is painted with a borderless block: `block/render` patches the style of every cell in
;; its area and leaves the cell's text alone, so syntax colors and inlay hints stay as they are.

(define (normal-mode?) (equal? (editor-mode) (string->editor-mode "normal")))

(define (gutter-width total-lines)
  (or *gutter-width* (+ 4 (max 3 (string-length (number->string total-lines))))))

(define (rgb->block c)
  (make-block (style-bg (style) (Color/rgb (car c) (cadr c) (caddr c))) (style) "none" "plain"))

;; In a reversed comparison the buffer is the old side: what it has extra is what the other side
;; removed (red), and what it lacks is what the other side added (green).
(define (kind-block kind reverse?)
  (cond
    [(equal? kind 'change) (rgb->block *change-bg*)]
    [(equal? kind (if reverse? 'delete 'add)) (rgb->block *add-bg*)]
    [else (rgb->block *delete-bg*)]))

;; Lines of the primary selection that must keep Helix's own colors: (first . last).
(define (selection-lines cur-line)
  (let* ([sel (helix.static.current-highlighted-text!)]
         [n (if (string? sel)
                (- (length (filter (lambda (c) (equal? c #\newline)) (string->list sel))) (if (ends-with? sel "\n") 1 0))
                0)]
         [n (max 0 n)])
    (cons (- cur-line n) (+ cur-line n))))

(define (render _state _rect buffer)
  (with-handler
   (lambda (_) void)
   (when (and *visible?* (normal-mode?))
     (let* ([view (editor-focused-buffer-area)]
            [cur (current-cursor)]
            [pos (and cur (car cur))]
            [doc (focused-doc)]
            [result (hash-try-get *results* (doc-key doc))])
       (when (and view pos result)
         (let ([override (hash-try-get *bases* (doc-key doc))])
           (paint! buffer view pos doc (hash-ref result 'lines) (and override (hash-ref override 'reverse?)))
           (when (and *peek-removed?* (not (and override (hash-ref override 'reverse?))))
             (peek-removed! buffer view pos (hash-ref result 'hunks)))))))))

;; The removed text of the hunk under the cursor, in a box under the hunk's last line. Helix cannot
;; insert rows, so the box covers the rows below it while the cursor stays on the hunk.
(define MAX-PEEK 12)

(define (peek-removed! buffer view pos hunks)
  (let* ([cur-line (+ 1 (helix.static.get-current-line-number))]
         [h (hunk-at-line hunks cur-line)])
    (when h
      (let* ([cur-row (position-row pos)]
             [last-line (+ (hash-ref h 'start) (max 0 (- (hash-ref h 'count) 1)))]
             [first-row (+ cur-row 1 (- last-line cur-line))]
             [bottom (+ (area-y view) (area-height view))]
             [lines (hash-ref h 'removed)]
             [shown (take lines (min (length lines) MAX-PEEK))]
             [right (+ (area-x view) (area-width view))]
             [x (min right (+ (area-x view) (gutter-width (text.rope-len-lines (editor->text (focused-doc))))))]
             [width (- right x)]
             [fg-style (style-fg (style-bg (style) (Color/rgb (car *delete-bg*) (cadr *delete-bg*) (caddr *delete-bg*)))
                                 (Color/rgb (car *delete-fg*) (cadr *delete-fg*) (caddr *delete-fg*)))])
        (when (> width 2)
          (let loop ([ls shown] [row first-row])
            (when (and (pair? ls) (>= row (area-y view)) (< row bottom))
              (let* ([text (string-append "- " (string-join (split-many (car ls) "\t") "    "))]
                     [text (if (> (string-length text) width) (substring text 0 width) text)]
                     [pad (make-string (- width (string-length text)) #\space)])
                (frame-set-string! buffer x row (string-append text pad) fg-style))
              (loop (cdr ls) (+ row 1)))))))))

;; The screen row of the cursor pins down which line is on which row: row r shows line
;; cursor-line - (cursor-row - r). That holds while no virtual rows are added, and soft wrap is off.
(define (paint! buffer view pos doc lines reverse?)
  (let* ([total (text.rope-len-lines (editor->text doc))]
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
              (let ([kind (hash-try-get lines (+ ln 1))])
                (when kind
                  (block/render buffer (area x row width 1) (kind-block kind reverse?))))))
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

;; Compare the buffer of `doc-id` with the file `base-path` instead of the git index, and turn the
;; overlay on. `reverse?` says the buffer is the old side (so its extra lines show red). Used by
;; diffview to highlight the two sides of a commit.
(define (mini-diff-compare! doc-id base-path reverse?)
  (set! *bases* (hash-insert *bases* (doc-key doc-id) (hash 'path base-path 'reverse? reverse?)))
  (unless *visible?* (show!))
  (refresh-doc! doc-id))

;;; --- hooks -----------------------------------------------------------------------------

(register-hook 'document-changed (lambda (doc-id _old) (refresh-soon! doc-id)))
(register-hook 'document-saved (lambda (doc-id) (enqueue-thread-local-callback (lambda () (when *visible?* (refresh-doc! doc-id))))))
(register-hook 'document-opened (lambda (doc-id) (enqueue-thread-local-callback (lambda () (when *visible?* (refresh-doc! doc-id))))))
;; Focus moved to another buffer: diff it (it may never have been, or changed behind our back).
(register-hook 'document-focus-lost
               (lambda (_doc)
                 (enqueue-thread-local-callback (lambda () (when *visible?* (refresh-doc! (focused-doc)))))))

;;; --- commands --------------------------------------------------------------------------

;;@doc
;; Toggle the git diff overlay
(define (mini-diff-toggle)
  (if *visible?* (hide!) (show!)))

;;@doc
;; Diff the focused buffer again
(define (mini-diff-refresh)
  (if *visible?* (refresh-doc! (focused-doc)) (show!)))

(define (jump-hunk! dir)
  (let* ([result (hash-try-get *results* (doc-key (focused-doc)))]
         [hunks (if result (hash-ref result 'hunks) '())]
         [total (text.rope-len-lines (editor->text (focused-doc)))]
         [target (next-hunk-start hunks (max 1 total) (+ 1 (helix.static.get-current-line-number)) dir)])
    (cond
      [(not result) (set-error! "mini-diff: not diffed yet, :mini-diff-toggle shows the overlay")]
      [(not target) (set-status! "mini-diff: no changes against the index")]
      [else
       (helix.goto (number->string target))
       (helix.static.align_view_center)])))

;;@doc
;; Jump to the next changed hunk
(define (mini-diff-next) (jump-hunk! 1))

;;@doc
;; Jump to the previous changed hunk
(define (mini-diff-prev) (jump-hunk! -1))
