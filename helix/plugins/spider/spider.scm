;; spider: a port of nvim-spider (chrisgrieser/nvim-spider) to Helix's Steel plugin system.
;;
;; w / e / b / ge that select by subwords (camelCase, SNAKE_CASE, kebab-case, digits) and skip
;; insignificant punctuation. See README.md.
;;
;; Load it from init.scm (with the cog installed by forge, or from this config directory):
;;
;;   (require "spider/spider.scm")         ; installed with forge
;;   (require "plugins/spider/spider.scm") ; copied into ~/.config/helix/plugins
;;
;; Commands: :spider-w, :spider-e, :spider-b, :spider-ge. Bind them in helix.scm:
;;
;;   (keymap (global)
;;           (normal (W ":spider-w") (e ":spider-e") (b ":spider-b"))
;;           (select (W ":spider-w") (e ":spider-e") (b ":spider-b")))

(require "helix/editor.scm")
(require "helix/misc.scm")
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)
(require "model.scm")

(provide spider-w
         spider-e
         spider-b
         spider-ge)

;;; --- document -------------------------------------------------------------------------

(define (trim-line-end s)
  (let loop ([n (string-length s)])
    (if (and (> n 0) (or (equal? (string-ref s (- n 1)) #\newline) (equal? (string-ref s (- n 1)) #\return)))
        (loop (- n 1))
        (substring s 0 n))))

;; The model's view of a rope (see `doc` in model.scm).
(define (rope->doc rope)
  (let ([lines (text.rope-len-lines rope)]
        [len (text.rope-len-chars rope)])
    (doc (lambda () lines)
         (lambda (n) (text.rope-line->char rope n))
         (lambda (n)
           (let ([from (text.rope-line->char rope n)]
                 [to (if (< (+ n 1) lines) (text.rope-line->char rope (+ n 1)) len)])
             (trim-line-end (text.rope->string (text.rope->slice rope from to))))))))

;;; --- motion -----------------------------------------------------------------------------

;; The char the cursor is on: a forward range has its head one past it.
(define (range-cursor r)
  (let ([a (helix.static.range-anchor r)]
        [h (helix.static.range-head r)])
    (if (> h a) (- h 1) h)))

(define (cursor-of pair) (if (> (cdr pair) (car pair)) (- (cdr pair) 1) (cdr pair)))

(define (select-mode?) (equal? (editor-mode) (string->editor-mode "select")))

;; Normal mode: select like Helix's own w / e / b (doc-step). A count repeats the motion and
;; keeps the last selection, like Helix's 3w.
(define (normal-range d key r count)
  (let loop ([s (range-cursor r)] [n count] [last #f])
    (let ([step (and (> n 0) (doc-step d key s))])
      (cond
        [step (loop (cursor-of step) (- n 1) step)]
        [last (helix.static.range (car last) (cdr last))]
        [else r]))))

;; Select mode: keep the anchor and extend to the stop, including it when moving forward.
(define (select-range d key r count)
  (let loop ([idx (range-cursor r)] [n count] [moved? #f])
    (let ([next (and (> n 0) (doc-move d key idx))])
      (cond
        [next (loop next (- n 1) #t)]
        [(not moved?) r]
        [else
         (let ([anchor (helix.static.range-anchor r)])
           (helix.static.range anchor (if (>= idx anchor) (+ idx 1) idx)))]))))

(define (spider-move key)
  (let* ([d (rope->doc (editor->text (editor->doc-id (editor-focus))))]
         [count (max 1 (editor-count))]
         [one (if (select-mode?) select-range normal-range)]
         [sel (helix.static.current-selection-object)]
         [primary (helix.static.selection->primary-index sel)]
         [moved (map (lambda (r) (one d key r count)) (helix.static.selection->ranges sel))])
    ;; push-range-to-selection! adds to the current selection, so start from the first range.
    ;; Overlapping ranges are merged by Helix, which can leave fewer ranges than before.
    (helix.static.set-current-selection-object! (helix.static.range->selection (car moved)))
    (for-each helix.static.push-range-to-selection! (cdr moved))
    (when (= (length (helix.static.selection->ranges (helix.static.current-selection-object))) (length moved))
      (helix.static.set-current-selection-primary-index! primary))))

;;@doc
;; Select to the start of the next subword (Helix's w, by subwords).
(define (spider-w) (spider-move 'w))

;;@doc
;; Select to the end of the current or next subword (Helix's e).
(define (spider-e) (spider-move 'e))

;;@doc
;; Select back to the start of the current or previous subword (Helix's b).
(define (spider-b) (spider-move 'b))

;;@doc
;; Move to the end of the previous subword (no selection).
(define (spider-ge) (spider-move 'ge))
