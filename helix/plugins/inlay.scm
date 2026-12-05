;; inlay.scm: inlay hints shared by the plugins that put text in the editor (git-blame, mini-diff).
;;
;; Steel's `add-inlay-hint` appends to a view's list of hints, but Helix requires that list to be
;; sorted by position: a hint added after one further down the buffer is skipped when drawing
;; (helix-core/src/text_annotations.rs, `add_inline_annotations`). So the plugins don't add hints
;; themselves. Each one hands this module its hints for the focused view, and the module takes all
;; of them out and puts them back in order.
;;
;; It also follows the hints through edits (Helix moves them, so their indexes change), and removes
;; hints left in views that weren't focused when their plugin cleared them, once those views are
;; focused again.
;;
;;   (inlay-set! owner doc-id entries)  ; entries: list of (char-index . text), for the focused view
;;   (inlay-entries owner doc-id)       ; the owner's entries in the focused view, at their current indexes
;;   (inlay-clear-owner! owner)         ; the owner's hints go from every view
;;   (inlay-reassert! doc-id)           ; put the focused view's hints back (an LSP reply replaced them)
;;   (inlay-wait-for-lsp! doc-id)       ; add nothing to the view until its language server sent hints
;;   (inlay-forget-live!)               ; Helix dropped every hint (an inlay-hints option changed)

(require "helix/editor.scm")
(require "helix/misc.scm")
(require-builtin helix/core/text as text.)

(provide inlay-set!
         inlay-entries
         inlay-clear-owner!
         inlay-reassert!
         inlay-wait-for-lsp!
         inlay-forget-live!)

;; One record per (doc, view):
;; (hash 'key doc-key 'view view-id 'owners (hash owner entries) 'live indexes-in-helix
;;       'id hint-set-id 'scrambled? bool 'dirty? bool)
;; 'live are the indexes of the hints this module put in Helix. 'scrambled? is set when an edit made
;; them unsure; the next flush then clears the whole hint set instead. 'dirty? marks a record whose
;; owners changed while its view wasn't focused.
(define *records* '())

(define (doc-key doc-id) (doc-id->usize doc-id))

(define (same-place? r key view) (and (equal? (hash-ref r 'key) key) (equal? (hash-ref r 'view) view)))

(define (find-record key view)
  (let ([hit (filter (lambda (r) (same-place? r key view)) *records*)])
    (and (pair? hit) (car hit))))

(define (put-record! r)
  (let ([key (hash-ref r 'key)] [view (hash-ref r 'view)])
    (set! *records* (cons r (filter (lambda (r) (not (same-place? r key view))) *records*)))))

(define (drop-record! key view)
  (set! *records* (filter (lambda (r) (not (same-place? r key view))) *records*)))

(define (new-record key view)
  (hash 'key key 'view view 'owners (hash) 'live '() 'id #f 'scrambled? #f 'dirty? #f))

;; At the same index, rows above a line (text ending in a newline) go first and rows under a line
;; (text starting with one) last, so other text there stays on the line's own row.
(define (entry-rank e)
  (cond
    [(ends-with? (cdr e) "\n") 0]
    [(starts-with? (cdr e) "\n") 2]
    [else 1]))

(define (entry<? a b)
  (or (< (car a) (car b)) (and (= (car a) (car b)) (< (entry-rank a) (entry-rank b)))))

(define (all-entries r)
  (sort (apply append (hash-values->list (hash-ref r 'owners))) entry<?))

;; doc key -> tries left. Helix asks a language server for hints (on the idle timeout after a key
;; press) only while the view has no hint set for its current range, and adding a hint creates one.
;; So after Helix dropped every hint, nothing is added until the server's reply made a set, or the
;; tries (300 ms apart) run out.
(define *waits* (hash))
(define NO-HINT-INDEX 1099511627776)

;; #t when the focused view has a hint set. remove-inlay-hint returns #f only when there is none,
;; and removes nothing at an index no hint can have.
(define (hint-set-exists?) (remove-inlay-hint NO-HINT-INDEX ""))

(define (waiting? key)
  (and (hash-contains? *waits* key)
       ;; the first 600 ms, the set seen may still be the one the option change is about to drop
       (if (and (<= (hash-ref *waits* key) 28) (hint-set-exists?))
           (begin
             (set! *waits* (hash-remove *waits* key))
             #f)
           #t)))

(define (wait-tick! key)
  (enqueue-thread-local-callback-with-delay
   300
   (lambda ()
     (let ([left (hash-try-get *waits* key)])
       (when left
         (if (<= left 1)
             (set! *waits* (hash-remove *waits* key))
             (set! *waits* (hash-insert *waits* key (- left 1))))
         (let* ([view (editor-focus)]
                [focused (doc-key (editor->doc-id view))])
           (cond
             [(not (equal? focused key)) (when (hash-contains? *waits* key) (wait-tick! key))]
             [(waiting? key) (wait-tick! key)]
             [else
              (set! *waits* (hash-remove *waits* key))
              (let ([r (find-record key view)]) (when r (flush! r)))])))))))

;;@doc
;; Add nothing to `doc-id`'s focused view until its language server replied with inlay hints.
(define (inlay-wait-for-lsp! doc-id)
  (let ([key (doc-key doc-id)])
    (set! *waits* (hash-insert *waits* key 30))
    (wait-tick! key)))

;;@doc
;; Helix dropped every inlay hint (the inlay-hints option changed): none of ours are in it now.
(define (inlay-forget-live!)
  (set! *records* (map (lambda (r) (hash-insert (hash-insert r 'live '()) 'scrambled? #f)) *records*)))

;; Take the focused view's hints out of Helix and put them back in order. `r` must be the focused
;; view's record. While waiting for the language server, only the record is kept.
(define (flush! r)
  (if (waiting? (hash-ref r 'key))
      (put-record! r)
      (flush-now! r)))

(define (flush-now! r)
  (if (hash-ref r 'scrambled?)
      (let ([id (hash-ref r 'id)])
        (when id (remove-inlay-hint-by-id (car id) (cadr id))))
      (for-each (lambda (i) (remove-inlay-hint i "")) (hash-ref r 'live)))
  (let* ([len (text.rope-len-chars (editor->text (editor->doc-id (editor-focus))))]
         [entries (filter (lambda (e) (<= (car e) len)) (all-entries r))]
         [id (let loop ([es entries] [id #f])
               (if (null? es) id (loop (cdr es) (or (add-inlay-hint (car (car es)) (cdr (car es))) id))))])
    (if (null? entries)
        (drop-record! (hash-ref r 'key) (hash-ref r 'view))
        (put-record! (hash-insert (hash-insert (hash-insert (hash-insert r 'live (map car entries)) 'id id) 'scrambled? #f)
                                  'dirty?
                                  #f)))))

(define (focused-record doc-id)
  (let ([view (editor-focus)] [key (doc-key doc-id)])
    (and (equal? key (doc-key (editor->doc-id view))) (or (find-record key view) (new-record key view)))))

;;@doc
;; Set `owner`'s inlay hints in the focused view to `entries`, a list of (char-index . text).
(define (inlay-set! owner doc-id entries)
  (let ([r (focused-record doc-id)])
    (when r
      (flush! (hash-insert r 'owners (hash-insert (hash-ref r 'owners) owner entries))))))

;;@doc
;; `owner`'s inlay hints in the focused view, as (char-index . text) at their current indexes.
(define (inlay-entries owner doc-id)
  (let ([r (find-record (doc-key doc-id) (editor-focus))])
    (or (and r (hash-try-get (hash-ref r 'owners) owner)) '())))

;;@doc
;; Remove `owner`'s inlay hints from every view: now in the focused one, when focused in the others.
(define (inlay-clear-owner! owner)
  (set! *records*
        (map (lambda (r)
               (if (hash-contains? (hash-ref r 'owners) owner)
                   (hash-insert (hash-insert r 'owners (hash-remove (hash-ref r 'owners) owner)) 'dirty? #t)
                   r))
             *records*))
  (flush-focused!))

(define (flush-focused!)
  (let* ([view (editor-focus)]
         [r (find-record (doc-key (editor->doc-id view)) view)])
    (when (and r (hash-ref r 'dirty?)) (flush! r))))

;;@doc
;; Put the focused view's inlay hints back, for when an LSP reply replaced them.
(define (inlay-reassert! doc-id)
  (let ([r (find-record (doc-key doc-id) (editor-focus))])
    (when (and r (equal? (doc-key doc-id) (doc-key (editor->doc-id (editor-focus)))))
      (flush! r))))

;;; --- following edits -------------------------------------------------------------------

;; Longest k <= limit with (slice a 0 k) = (slice b 0 k), by bisection on native slices.
(define (common-prefix a b limit)
  (let loop ([lo 0] [hi limit])
    (if (>= lo hi)
        lo
        (let ([mid (quotient (+ lo hi 1) 2)])
          (if (equal? (text.rope->string (text.rope->slice a 0 mid)) (text.rope->string (text.rope->slice b 0 mid)))
              (loop mid hi)
              (loop lo (- mid 1)))))))

(define (common-suffix a b limit)
  (let ([la (text.rope-len-chars a)]
        [lb (text.rope-len-chars b)])
    (let loop ([lo 0] [hi limit])
      (if (>= lo hi)
          lo
          (let ([mid (quotient (+ lo hi 1) 2)])
            (if (equal? (text.rope->string (text.rope->slice a (- la mid) la))
                        (text.rope->string (text.rope->slice b (- lb mid) lb)))
                (loop mid hi)
                (loop lo (- mid 1))))))))

;; Helix moves each hint with Assoc::After. Treating the edit as one change between the common
;; prefix and suffix gives the same result for a single edit. Hints strictly inside the changed span
;; may have gone anywhere (several cursors), so their record is marked scrambled.
(define (on-document-changed doc-id old-text)
  (let ([key (doc-key doc-id)])
    (when (pair? (filter (lambda (r) (equal? (hash-ref r 'key) key)) *records*))
      (let* ([new-text (editor->text doc-id)]
             [lo (text.rope-len-chars old-text)]
             [ln (text.rope-len-chars new-text)]
             [p (common-prefix old-text new-text (min lo ln))]
             [sfx (common-suffix old-text new-text (- (min lo ln) p))]
             [del-end (- lo sfx)]
             [delta (- ln lo)]
             [move (lambda (i) (cond [(< i p) i] [(<= del-end i) (+ i delta)] [else (- ln sfx)]))]
             [inside? (lambda (i) (and (> i p) (< i del-end)))])
        (set! *records*
              (map (lambda (r)
                     (if (not (equal? (hash-ref r 'key) key))
                         r
                         (let* ([owners (hash-ref r 'owners)]
                                [moved (foldl (lambda (o acc)
                                                (hash-insert acc o (map (lambda (e) (cons (move (car e)) (cdr e))) (hash-ref owners o))))
                                              (hash)
                                              (hash-keys->list owners))]
                                [live (hash-ref r 'live)])
                           (hash-insert (hash-insert (hash-insert r 'owners moved) 'live (map move live))
                                        'scrambled?
                                        (or (hash-ref r 'scrambled?) (pair? (filter inside? live)))))))
                   *records*))))))

(register-hook 'document-changed (lambda (doc-id old) (on-document-changed doc-id old)))
;; Fires after focus moved: finish removals that waited for this view.
(register-hook 'document-focus-lost (lambda (_doc) (enqueue-thread-local-callback flush-focused!)))
