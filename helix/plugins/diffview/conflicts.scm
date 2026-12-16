;; conflicts.scm: merge conflicts in the buffer: a tint over the marker regions (ours, base,
;; theirs), jumping between them and resolving the one under the cursor.
;; Part of diffview, see diffview.scm.
;;
;; The tint is painted by a transparent component, like mini-diff's: `block/render` patches the
;; style of every cell in its area and keeps the text, so syntax colors stay.
;; Resolving rewrites the file on disk from the buffer's text and reloads the buffer.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (only-in "helix/keymaps.scm"
                  merge-keybindings
                  deep-copy-global-keybindings
                  set-global-buffer-or-extension-keymap
                  *reverse-buffer-map-insert*))
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)
(require "model.scm")
(require "state.scm")
(require "actions.scm")

(provide conflict-resolve!
         conflict-jump!
         conflicts-configure!
         focused-path)

;;; --- options ---------------------------------------------------------------------------

(define *ours-bg* '(31 61 43))
(define *theirs-bg* '(31 50 80))
(define *base-bg* '(61 52 31))
(define *marker-bg* '(74 36 48))

;;@doc
;; Change the conflict tint colors. All keywords are optional. Colors are (r g b) lists.
(define (conflicts-configure! #:ours-bg [ours *ours-bg*]
                              #:theirs-bg [theirs *theirs-bg*]
                              #:base-bg [base *base-bg*]
                              #:marker-bg [marker *marker-bg*])
  (set! *ours-bg* ours)
  (set! *theirs-bg* theirs)
  (set! *base-bg* base)
  (set! *marker-bg* marker))

;;; --- state -----------------------------------------------------------------------------

(define OVERLAY-NAME "diffview-conflicts")
(define *pushed?* #f)
;; doc key -> 1-based line -> 'marker / 'ours / 'base / 'theirs; only for documents with conflicts.
(define *kinds* (hash))

(define (doc-key doc-id) (doc-id->usize doc-id))
(define (focused-doc) (editor->doc-id (editor-focus)))

(define (focused-path)
  (let ([p (with-handler (lambda (_) #f) (editor-document->path (focused-doc)))])
    (and (string? p) p)))

(define (buffer-text doc) (text.rope->string (editor->text doc)))

;;; --- keys in conflicted buffers --------------------------------------------------------

;; Keys that exist only in buffers with conflict markers: a buffer keymap (labeled keymap
;; mapped to the document) layered on a copy of the global one, so every other key still works.
(define CONFLICT-KEYS
  (hash "normal"
        (hash "space" (hash "c" (hash "o" ":diffview-conflict-ours"
                                      "t" ":diffview-conflict-theirs"
                                      "b" ":diffview-conflict-both"
                                      "n" ":diffview-conflict-none"
                                      "B" ":diffview-conflict-base"))
              "]" (hash "x" ":diffview-conflict-next")
              "[" (hash "x" ":diffview-conflict-prev"))))

(define KEYMAP-LABEL "diffview-conflicts")
;; Never registered: a document mapped to it falls back to the global keymap (mappings can't be removed).
(define NO-KEYMAP-LABEL "diffview-no-conflicts")

;; Rebuilt each time a buffer gains conflicts, so keys bound since then are inherited too.
(define (register-conflict-keymap!)
  (set-global-buffer-or-extension-keymap
   (hash KEYMAP-LABEL (merge-keybindings (deep-copy-global-keybindings) CONFLICT-KEYS))))

(define (set-conflict-keys! key on?)
  (with-handler (lambda (e) (set-error! (string-append "diffview: conflict keys: " (to-string e))))
    (when on? (register-conflict-keymap!))
    (*reverse-buffer-map-insert* key (if on? KEYMAP-LABEL NO-KEYMAP-LABEL))))

;;; --- scanning --------------------------------------------------------------------------

(define (scan! doc)
  (with-handler
   (lambda (_) void)
   (let* ([key (doc-key doc)]
          [text (buffer-text doc)]
          [regions (if (string-contains? text "<<<<<<<") (parse-conflicts text) '())])
     (let ([had? (hash-contains? *kinds* key)])
       (if (null? regions)
           (begin
             (set! *kinds* (hash-remove *kinds* key))
             (when had? (set-conflict-keys! key #f)))
           (begin
             (set! *kinds* (hash-insert *kinds* key (conflict-line-kinds regions)))
             (unless had? (set-conflict-keys! key #t))
             (ensure-overlay!))))
     (helix.redraw))))

;; Scan once edits stop for 150 ms: a later request for the same document supersedes this one.
(define *scan-gens* (hash))

(define (scan-soon! doc)
  (let* ([key (doc-key doc)]
         [mark (+ 1 (or (hash-try-get *scan-gens* key) 0))])
    (set! *scan-gens* (hash-insert *scan-gens* key mark))
    (enqueue-thread-local-callback-with-delay
     150
     (lambda ()
       (when (equal? mark (hash-try-get *scan-gens* key))
         (scan! doc))))))

;;; --- drawing ---------------------------------------------------------------------------

(define (rgb->block c)
  (make-block (style-bg (style) (Color/rgb (car c) (cadr c) (caddr c))) (style) "none" "plain"))

(define (kind-block kind)
  (rgb->block (cond [(equal? kind 'ours) *ours-bg*]
                    [(equal? kind 'theirs) *theirs-bg*]
                    [(equal? kind 'base) *base-bg*]
                    [else *marker-bg*])))

(define (normal-mode?) (equal? (editor-mode) (string->editor-mode "normal")))

(define (gutter-width total-lines) (+ 4 (max 3 (string-length (number->string total-lines)))))

;; The screen row of the cursor pins down which line is on which row (no soft wrap, no virtual rows).
(define (render _state _rect buffer)
  (with-handler
   (lambda (_) void)
   (when (normal-mode?)
     (let* ([kinds (hash-try-get *kinds* (doc-key (focused-doc)))]
            [view (editor-focused-buffer-area)]
            [cur (current-cursor)]
            [pos (and cur (car cur))])
       (when (and kinds view pos)
         (let* ([total (text.rope-len-lines (editor->text (focused-doc)))]
                [top (- (helix.static.get-current-line-number) (- (position-row pos) (area-y view)))]
                [right (+ (area-x view) (area-width view))]
                [x (min right (+ (area-x view) (gutter-width total)))]
                [width (- right x)])
           (when (and (>= top 0) (> width 0))
             (let loop ([row (area-y view)])
               (when (< row (+ (area-y view) (area-height view)))
                 (let* ([ln (+ top (- row (area-y view)))]
                        [kind (and (< ln total) (hash-try-get kinds (+ ln 1)))])
                   (when kind (block/render buffer (area x row width 1) (kind-block kind))))
                 (loop (+ row 1)))))))))))

(define (ensure-overlay!)
  (unless *pushed?*
    (set! *pushed?* #t)
    (push-component! (new-component! OVERLAY-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event"
                                           (lambda (_ e) event-result/ignore)
                                           "cursor"
                                           (lambda (_ r) #f)
                                           "required_size"
                                           (lambda (_ size) size))))))

;;; --- hooks -----------------------------------------------------------------------------

(register-hook 'document-opened (lambda (doc-id) (scan-soon! doc-id)))
(register-hook 'document-changed (lambda (doc-id _old) (scan-soon! doc-id)))
(register-hook 'document-saved (lambda (doc-id) (scan-soon! doc-id)))
;; Loaded lazily (plugins/lazy): tint conflicts in documents that were already open.
(enqueue-thread-local-callback (lambda () (for-each scan! (editor-all-documents))))

;;; --- commands --------------------------------------------------------------------------

(define (write-file! path contents)
  (let ([port (open-output-file path #:exists 'truncate)])
    (write-string contents port)
    (close-output-port port)))

(define (cursor-line) (helix.static.get-current-line-number))

(define (goto-line! n)
  (helix.goto (number->string n))
  (helix.static.align_view_center))

;; Replace the conflict under the cursor (or the next one) by `choice`: 'ours 'theirs 'both 'none 'base.
(define (conflict-resolve! choice)
  (let ([path (focused-path)])
    (if (not path)
        (set-error! "diffview: this buffer has no file")
        (let ([res (resolve-text (buffer-text (focused-doc)) (cursor-line) choice)])
          (cond
            [(not res)
             (set-status! (if (equal? choice 'base)
                              "diffview: no base section (set merge.conflictStyle diff3)"
                              "diffview: no conflict in this buffer"))]
            [else
             (let* ([new-text (car res)]
                    [start (hash-ref (cdr res) 'start)]
                    [left (count-conflicts new-text)])
               (write-file! path new-text)
               (helix.reload)
               (goto-line! (+ start 1))
               (merge-sync!)
               (scan-soon! (focused-doc))
               (when (unbox *open?*) (refresh! #f))
               (set-status! (string-append "diffview: kept " (symbol->string choice)
                                           (if (= left 0)
                                               ", no conflicts left (stage with :diffview-stage-file)"
                                               (string-append ", " (number->string left) " left")))))])))))

;; Jump to the next (dir 1) or previous (dir -1) conflict, wrapping around.
(define (conflict-jump! dir)
  (let* ([regions (parse-conflicts (buffer-text (focused-doc)))]
         [r (next-region regions (cursor-line) dir)])
    (if r
        (begin (goto-line! (+ 1 (hash-ref r 'start))) (merge-sync!))
        (set-status! "diffview: no conflicts in this buffer"))))
