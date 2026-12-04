;; spider: a port of nvim-spider (chrisgrieser/nvim-spider) to Helix's Steel plugin system.
;;
;; w / e / b / ge that move by subwords (camelCase, SNAKE_CASE, kebab-case, digits) and skip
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

;;; --- text helpers -----------------------------------------------------------------------

(define (line-start rope line) (text.rope-line->char rope line))

;; The line holding char index `idx`: the last line that starts at or before it.
(define (line-of rope idx)
  (let loop ([lo 0] [hi (- (text.rope-len-lines rope) 1)])
    (if (>= lo hi)
        lo
        (let ([mid (quotient (+ lo hi 1) 2)])
          (if (<= (line-start rope mid) idx) (loop mid hi) (loop lo (- mid 1)))))))

;; Text of `line` without its line ending.
(define (line-text rope line)
  (let* ([lines (text.rope-len-lines rope)]
         [from (line-start rope line)]
         [to (if (< (+ line 1) lines) (line-start rope (+ line 1)) (text.rope-len-chars rope))]
         [raw (text.rope->string (text.rope->slice rope from to))])
    (trim-line-end raw)))

(define (trim-line-end s)
  (let loop ([n (string-length s)])
    (if (and (> n 0) (or (equal? (string-ref s (- n 1)) #\newline) (equal? (string-ref s (- n 1)) #\return)))
        (loop (- n 1))
        (substring s 0 n))))

;;; --- motion -----------------------------------------------------------------------------

(define (forward? key) (or (equal? key 'w) (equal? key 'e)))

;; Char index the motion `key` lands on when started from char index `idx`, or #f at the
;; start or end of the document. Moves across lines when the current one has no more stops;
;; blank lines are skipped, like nvim-spider.
(define (move-index rope key idx)
  (let* ([lines (text.rope-len-lines rope)]
         [line (line-of rope idx)])
    (let loop ([line line] [cur (- idx (line-start rope line))])
      (let ([target (line-target (line-text rope line) key cur)])
        (cond
          [target (+ (line-start rope line) target)]
          [(forward? key) (and (< (+ line 1) lines) (loop (+ line 1) -1))]
          [else (and (> line 0) (loop (- line 1) (string-length (line-text rope (- line 1)))))])))))

;; The char the cursor is on: a forward range has its head one past it.
(define (range-cursor r)
  (let ([a (helix.static.range-anchor r)]
        [h (helix.static.range-head r)])
    (if (> h a) (- h 1) h)))

(define (select-mode?) (equal? (editor-mode) (string->editor-mode "select")))

;; Normal mode puts the cursor on the target. Select mode keeps the anchor and extends to the
;; target, including the target char when moving forward.
;; `count` repeats the motion (3W). It stops early at the start or end of the document.
(define (move-index-n rope key idx count)
  (let loop ([idx idx] [n count] [moved? #f])
    (if (= n 0)
        idx
        (let ([next (move-index rope key idx)])
          (if next (loop next (- n 1) #t) (and moved? idx))))))

(define (moved-range rope key r select? count)
  (let ([target (move-index-n rope key (range-cursor r) count)])
    (cond
      [(not target) r]
      [select?
       (let ([anchor (helix.static.range-anchor r)])
         (helix.static.range anchor (if (>= target anchor) (+ target 1) target)))]
      [else (helix.static.range target (+ target 1))])))

;; One selection from `ranges`, with the range at `primary` as the primary one.
(define (selection-of ranges primary)
  (let loop ([sel (helix.static.range->selection (car ranges))] [rest (cdr ranges)])
    (if (null? rest)
        sel
        (let ([next (helix.static.push-range-to-selection! sel (car rest))])
          (loop (if (void? next) sel next) (cdr rest))))))

(define (spider-move key)
  (let* ([rope (editor->text (editor->doc-id (editor-focus)))]
         [select? (select-mode?)]
         [count (max 1 (editor-count))]
         [sel (helix.static.current-selection-object)]
         [primary (helix.static.selection->primary-index sel)]
         [moved (map (lambda (r) (moved-range rope key r select? count)) (helix.static.selection->ranges sel))])
    ;; push-range-to-selection! adds to the current selection, so start from the first range.
    ;; Overlapping ranges are merged by Helix, which can leave fewer ranges than before.
    (helix.static.set-current-selection-object! (helix.static.range->selection (car moved)))
    (for-each helix.static.push-range-to-selection! (cdr moved))
    (let ([count (length (helix.static.selection->ranges (helix.static.current-selection-object)))])
      (when (= count (length moved))
        (helix.static.set-current-selection-primary-index! primary)))))

;;@doc
;; Move to the start of the next subword.
(define (spider-w) (spider-move 'w))

;;@doc
;; Move to the end of the current or next subword.
(define (spider-e) (spider-move 'e))

;;@doc
;; Move to the start of the current or previous subword.
(define (spider-b) (spider-move 'b))

;;@doc
;; Move to the end of the previous subword.
(define (spider-ge) (spider-move 'ge))
