;; mini-diff: a port of the overlay of mini.diff (nvim-mini/mini.diff) to Helix's Steel plugin system.
;;
;; Toggles an overlay of the changes against git's index: added lines green, changed lines blue, and
;; removed lines shown again, in red, as virtual rows where they were. Unsaved buffers are compared
;; as they are, and untracked files show as all added.
;;
;; The removed rows are inlay hints whose text ends in a newline: Helix lays such a hint out as rows
;; of its own. The colors are painted by a transparent component, like coverage; see README.md.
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
;;                         #:delete-fg #f               ; text color of removed rows; #f: the theme's text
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
(require "plugins/inlay.scm")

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
(define *delete-fg* #f)
(define *delay* 150)
(define *gutter-width* #f)
(define *hide-inline-diagnostics?* #t)

;;@doc
;; Change mini-diff options. All keywords are optional. Colors are (r g b) lists.
(define (mini-diff-configure! #:add-bg [add *add-bg*]
                              #:change-bg [change *change-bg*]
                              #:delete-bg [delete *delete-bg*]
                              #:delete-fg [delete-fg *delete-fg*]
                              #:delay [delay *delay*]
                              #:gutter-width [gutter-width *gutter-width*]
                              #:hide-inline-diagnostics? [hide? *hide-inline-diagnostics?*])
  (set! *add-bg* add)
  (set! *change-bg* change)
  (set! *delete-bg* delete)
  (set! *delete-fg* delete-fg)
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
;; doc key -> file: compare the buffer with that file instead of the git index, see mini-diff-compare!.
(define *bases* (hash))
;; Bumped on every event after which the rows are put back, see resync-later!.
(define *sync-gen* 0)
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
         [base-file (hash-try-get *bases* key)])
    (set! *gens* (hash-insert *gens* key g))
    (when (string? path)
      (let* ([rope (editor->text doc)]
             [contents (text.rope->string rope)]
             [total (max 1 (text.rope-len-lines rope))]
             ;; one name per diff: several can run at once for a buffer
             [tmp (string-append (tmp-dir) "/hx-mini-diff-" (number->string key) "-" (number->string g))])
        (spawn-native-thread
         (lambda ()
           (let ([out (diff-job path contents tmp base-file)])
             (hx.with-context (lambda () (finish! key g out total))))))))))

(define (finish! key g out total)
  (when (equal? g (hash-try-get *gens* key))
    (let ([hunks (if out (parse-hunks out) '())])
      (set! *results* (hash-insert *results* key (hash 'hunks hunks
                                                       'lines (hunks->lines hunks)
                                                       'blocks (removed-blocks hunks total)
                                                       'total total)))
      (when (and *visible?* (equal? key (doc-key (focused-doc))))
        (place! (focused-doc)))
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
      (when (not (equal? (option-text (get-config-option-value k)) v))
        (with-handler (lambda (_) void) (helix.set-option k v)))
      (when (pair? (cdr pairs))
        (enqueue-thread-local-callback-with-delay 30 (lambda () (set-options! (cdr pairs))))))))

;; Options turned off while the overlay is on, with their "off" value. LSP inlay hints go too: an LSP
;; reply replaces every hint in the view, which would drop the removed rows.
(define (overlay-options)
  (append (list (cons "lsp.display-inlay-hints" "false"))
          (if *hide-inline-diagnostics?*
              (list (cons "inline-diagnostics.cursor-line" "disable") (cons "inline-diagnostics.other-lines" "disable"))
              '())))

(define (option-text v)
  (cond
    [(equal? v #t) "true"]
    [(equal? v #f) "false"]
    [else (to-string v)]))

(define (hide-inline-diagnostics!)
  (unless *saved-diagnostics*
    (let ([current (with-handler (lambda (_) #f)
                                 (map (lambda (p) (cons (car p) (option-text (get-config-option-value (car p))))) (overlay-options)))])
      (when current
        (let ([changed (filter (lambda (p) (not (equal? (cdr p) (cdr (assoc (car p) (overlay-options)))))) current)])
          (when (pair? changed)
            (set! *saved-diagnostics* changed)
            (set-options! (filter (lambda (p) (assoc (car p) changed)) (overlay-options)))))))))

(define (restore-inline-diagnostics!)
  (when *saved-diagnostics*
    (set-options! *saved-diagnostics*)
    (set! *saved-diagnostics* #f)))

(define (show!)
  (let ([was? *visible?*])
    (set! *visible?* #t)
    (hide-inline-diagnostics!)
    (ensure-overlay!)
    (refresh-doc! (focused-doc))
    (unless was? (tick!))
    ;; turning LSP inlay hints off drops every hint once the config change lands
    (inlay-forget-live!)
    (resync-later!)
    (helix.redraw)))

(define (hide!)
  (set! *visible?* #f)
  (set! *bases* (hash))
  (inlay-clear-owner! 'mini-diff)
  ;; Helix asks a language server for inlay hints only while the view has none, and only drops all
  ;; hints when the option is set to false. So set it to false again (removing every hint set),
  ;; restore the options, and with a server attached let it reply before plugins add hints again.
  (with-handler (lambda (_) void) (helix.set-option "lsp.display-inlay-hints" "false"))
  (inlay-forget-live!)
  (if (null? (get-active-lsp-clients))
      (enqueue-thread-local-callback-with-delay 400 (lambda () (inlay-reassert! (focused-doc)) (helix.redraw)))
      (inlay-wait-for-lsp! (focused-doc)))
  (enqueue-thread-local-callback-with-delay 30 restore-inline-diagnostics!)
  (helix.redraw))

;;; --- removed rows ----------------------------------------------------------------------

(define (strip-cr s)
  (let ([n (string-length s)])
    (if (and (> n 0) (equal? (string-ref s (- n 1)) #\return)) (substring s 0 (- n 1)) s)))

;; Character index of the end of `line` (before its line break).
(define (line-end rope line)
  (if (>= (+ line 1) (text.rope-len-lines rope))
      (text.rope-len-chars rope)
      (let ([end (- (text.rope-line->char rope (+ line 1)) 1)])
        (if (and (> end 0) (equal? (text.rope-char-ref rope (- end 1)) #\return)) (- end 1) end))))

;; Hand the latest diff's rows to inlay.scm, which keeps every plugin's hints in order.
;;
;; The rows that go above a line are a hint at the end of the line before it, its text starting
;; with a newline: Helix then lays them out like the wrapped rows of that line, which its scrolling
;; and gutters handle. (A hint at the start of the line, ending in a newline, draws the same but
;; Helix can't scroll up past it.) Helix draws nothing above the first line, so rows that belong
;; there go under it.
(define (place! doc)
  (let* ([result (hash-try-get *results* (doc-key doc))]
         [blocks (if (and *visible?* result) (hash-ref result 'blocks) (hash))]
         [rope (editor->text doc)]
         [last (max 0 (- (text.rope-len-lines rope) 1))])
    (inlay-set! 'mini-diff
                doc
                (map (lambda (line)
                       (cons (line-end rope (max 0 (- (min line last) 1)))
                             (string-append "\n" (string-join (map strip-cr (hash-ref blocks line)) "\n"))))
                     (hash-keys->list blocks)))))

;; The rows in the focused view now, as 0-based line -> number of rows above it. The hints move
;; with edits, so this stays right between an edit and the next diff. Rows of a hint starting with a
;; newline are under its line, so above the next one.
(define (placed-rows doc)
  (let ([rope (editor->text doc)])
    (foldl (lambda (e acc)
             (let ([line (+ (text.rope-char->line rope (min (car e) (text.rope-len-chars rope)))
                            (if (starts-with? (cdr e) "\n") 1 0))]
                   [n (length (filter (lambda (c) (equal? c #\newline)) (string->list (cdr e))))])
               (hash-insert acc line (+ n (or (hash-try-get acc line) 0)))))
           (hash)
           (inlay-entries 'mini-diff doc))))

;; An LSP inlay-hint reply replaces the whole hint set, ours included, some time after a key press
;; or a scroll. Put the rows back a few times after each event, and every 2 s while the overlay is on.
(define (resync-later!)
  (set! *sync-gen* (+ *sync-gen* 1))
  (let ([g *sync-gen*])
    (for-each (lambda (ms)
                (enqueue-thread-local-callback-with-delay ms (lambda () (when (= g *sync-gen*) (resync!)))))
              '(300 1000 2500))))

(define (resync!)
  (when *visible?*
    (inlay-reassert! (focused-doc))
    (helix.redraw)))

(define (tick!)
  (when *visible?*
    (resync!)
    (enqueue-thread-local-callback-with-delay 2000 tick!)))

;;; --- drawing ---------------------------------------------------------------------------

;; The tint is painted with a borderless block: `block/render` patches the style of every cell in
;; its area and leaves the cell's text alone, so syntax colors and inlay hints stay as they are.

(define (gutter-width total-lines)
  (or *gutter-width* (+ 4 (line-number-width total-lines))))

(define (line-number-width total-lines) (max 3 (string-length (number->string total-lines))))

(define (rgb c) (Color/rgb (car c) (cadr c) (caddr c)))

(define (rgb->block c) (make-block (style-bg (style) (rgb c)) (style) "none" "plain"))

(define (kind-block kind)
  (if (equal? kind 'change) (rgb->block *change-bg*) (rgb->block *add-bg*)))

;; Removed rows: red background, and the text in the theme's text color instead of the inlay-hint
;; color Helix gives them.
(define (removed-block)
  (let* ([text-fg (with-handler (lambda (_) #f) (style->fg (theme-scope-ref "ui.text")))]
         [fg (if *delete-fg* (rgb *delete-fg*) text-fg)]
         [st (style-bg (style) (rgb *delete-bg*))])
    (make-block (if fg (style-fg st fg) st) (style) "none" "plain")))

(define (theme-fg scope)
  (with-handler (lambda (_) #f) (style->fg (theme-scope-ref scope))))

(define (fg-style scope)
  (let ([c (theme-fg scope)]) (if c (style-fg (style) c) (style))))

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
   (when *visible?*
     (let* ([view (editor-focused-buffer-area)]
            [cur (current-cursor)]
            [pos (and cur (car cur))]
            [doc (focused-doc)]
            [result (hash-try-get *results* (doc-key doc))])
       (when (and view pos result)
         (paint! buffer view pos doc (hash-ref result 'lines) (placed-rows doc)))))))

;; Rows are laid out from the cursor's screen row (see layout-rows in model.scm), counting the
;; removed rows above lines. That holds while no other rows are added, and soft wrap is off.
;;
;; The cursor on the line break of a line with removed rows under it is drawn after them, on the
;; last removed row, so the line's own row is that many rows up.
(define (cursor-content-row doc pos cur-line blocks)
  (let* ([rope (editor->text doc)]
         [n (or (hash-try-get blocks (+ cur-line 1)) 0)]
         [at (with-handler (lambda (_) #f) (cursor-position))])
    (if (and (> n 0) at (>= at (line-end rope cur-line)) (< cur-line (- (text.rope-len-lines rope) 1)))
        (- (position-row pos) n)
        (position-row pos))))

(define (paint! buffer view pos doc lines blocks)
  (let* ([total (text.rope-len-lines (editor->text doc))]
         [cur-line (helix.static.get-current-line-number)]
         [sel (selection-lines cur-line)]
         [top (area-y view)]
         [bottom (+ top (area-height view))]
         [gx (area-x view)]
         [gw (gutter-width total)]
         [right (+ gx (area-width view))]
         [x (min right (+ gx gw))]
         [width (- right x)]
         [removed (removed-block)]
         [blank-gutter (make-string gw #\space)])
    (when (> width 0)
      (for-each
       (lambda (entry)
         (let ([ln (car entry)] [row (cadr entry)] [n (caddr entry)])
           ;; removed rows above the line
           (let loop ([r (- row n)])
             (when (< r row)
               (when (and (>= r top) (< r bottom))
                 (frame-set-string! buffer gx r blank-gutter (style))
                 (frame-set-string! buffer (+ gx gw -1) r "▍" (fg-style "diff.minus"))
                 (block/render buffer (area x r width 1) removed))
               (loop (+ r 1))))
           (when (and (>= row top) (< row bottom))
             (let ([kind (hash-try-get lines (+ ln 1))])
               (when (and kind (not (and (>= ln (car sel)) (<= ln (cdr sel)))))
                 (block/render buffer (area x row width 1) (kind-block kind)))))))
       (layout-rows cur-line (cursor-content-row doc pos cur-line blocks) blocks top bottom total)))))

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

;; Compare the buffer of `doc-id` with the file `base-path` instead of the git index (#f: the index
;; again), and turn the overlay on. Used by diffview to show a commit's changes. Turning the overlay
;; off goes back to the index for every buffer.
(define (mini-diff-compare! doc-id base-path)
  (set! *bases* (if base-path (hash-insert *bases* (doc-key doc-id) base-path) (hash-remove *bases* (doc-key doc-id))))
  (unless *visible?* (show!))
  (refresh-doc! doc-id))

;;; --- hooks -----------------------------------------------------------------------------

(register-hook 'document-changed (lambda (doc-id _old) (refresh-soon! doc-id)))
(register-hook 'selection-did-change (lambda (_view) (when *visible?* (resync-later!))))
(register-hook 'on-mode-switch (lambda (_event) (when *visible?* (resync-later!))))
(register-hook 'document-saved (lambda (doc-id) (enqueue-thread-local-callback (lambda () (when *visible?* (refresh-doc! doc-id))))))
(register-hook 'document-opened (lambda (doc-id) (enqueue-thread-local-callback (lambda () (when *visible?* (refresh-doc! doc-id))))))
;; Focus moved to another buffer: diff it (it may never have been, or changed behind our back).
(register-hook 'document-focus-lost
               (lambda (_doc)
                 (enqueue-thread-local-callback (lambda ()
                                                  (when *visible?* (refresh-doc! (focused-doc)))))))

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
