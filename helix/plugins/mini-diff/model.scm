;; model.scm: the parts of mini-diff that don't need Helix, tested with the `steel` CLI
;; (tests/run.sh): turning `diff -U0` output into hunks and per-line states.

(provide parse-hunks
         hunks->lines
         removed-blocks
         layout-rows
         next-hunk-start)

;; "-12,3" or "+14" -> (start . count). A missing count means 1.
(define (parse-range s)
  (let* ([parts (split-many (substring s 1 (string-length s)) ",")]
         [start (string->number (car parts))]
         [count (if (pair? (cdr parts)) (string->number (cadr parts)) 1)])
    (and start count (cons start count))))

;; Hunks of `diff -U0 old new` as a list of
;; (hash 'kind 'add|'change|'delete 'start line 'count lines 'old-start n 'old-count n 'removed lines),
;; lines being 1-based lines of the new text. For a deletion, 'start is the line after the
;; removed text (the first line below it), and 'count is 0. 'removed is the old text of the hunk,
;; one string per removed line.
(define (parse-hunks text)
  (let loop ([ls (split-many text "\n")] [acc '()])
    (cond
      [(null? ls) (reverse acc)]
      [(starts-with? (car ls) "@@ ")
       (let* ([f (split-many (car ls) " ")]
              [old (and (> (length f) 2) (parse-range (list-ref f 1)))]
              [new (and (> (length f) 2) (parse-range (list-ref f 2)))])
         (if (and old new)
             (loop (cdr ls)
                   (cons (hash 'kind (cond [(= (cdr old) 0) 'add] [(= (cdr new) 0) 'delete] [else 'change])
                               'start (if (= (cdr new) 0) (+ (car new) 1) (car new))
                               'count (cdr new)
                               'old-start (car old)
                               'old-count (cdr old)
                               'removed '())
                         acc))
             (loop (cdr ls) acc)))]
      ;; Body of the latest hunk: "-old text". Before the first "@@" a "--- file" header is skipped.
      [(and (pair? acc) (starts-with? (car ls) "-"))
       (let ([h (car acc)])
         (loop (cdr ls)
               (cons (hash-insert h 'removed (append (hash-ref h 'removed) (list (substring (car ls) 1 (string-length (car ls))))))
                     (cdr acc))))]
      [else (loop (cdr ls) acc)])))

;; line (1-based) -> 'add | 'change. A change that grew marks its first old-count lines
;; 'change and the rest 'add. Deletions mark nothing: their text is shown as virtual rows, see
;; removed-blocks.
(define (hunks->lines hunks)
  (let loop ([hs hunks] [acc (hash)])
    (if (null? hs)
        acc
        (let* ([h (car hs)]
               [kind (hash-ref h 'kind)]
               [start (hash-ref h 'start)]
               [count (hash-ref h 'count)]
               [old-count (hash-ref h 'old-count)])
          (loop (cdr hs)
                (let fill ([i 0] [acc acc])
                  (if (>= i count)
                      acc
                      (fill (+ i 1)
                            (hash-insert acc (+ start i) (if (and (equal? kind 'change) (< i old-count)) 'change 'add))))))))))

;; The removed text to show as virtual rows: a hash of 0-based line -> list of old lines, shown
;; above that line. A deletion's text goes above the line below it, a change's above its new lines.
;; `total` is the buffer's line count (Helix's, which counts the empty line after a final newline),
;; so a deletion at the end of the file goes above that last line.
(define (removed-blocks hunks total)
  (let loop ([hs hunks] [acc (hash)])
    (if (null? hs)
        acc
        (let* ([h (car hs)]
               [removed (hash-ref h 'removed)]
               [line (max 0 (min (- total 1) (- (hash-ref h 'start) 1)))])
          (loop (cdr hs)
                (if (null? removed)
                    acc
                    (hash-insert acc line (append (or (hash-try-get acc line) '()) removed))))))))

;; Where lines land on screen when `blocks` (line -> number of rows) add rows above them. The cursor's
;; line `cur` is on screen row `cur-row`; rows run from `top` to `bottom` (exclusive). Returns a list
;; of (line content-row virtual-rows) for every line with a row in view, top to bottom, where the
;; line's virtual rows are the `virtual-rows` rows right above `content-row`.
(define (layout-rows cur cur-row blocks top bottom total)
  (define (n-of line) (or (hash-try-get blocks line) 0))
  (let* ([below (let loop ([line cur] [row cur-row] [acc '()])
                  (if (or (>= line total) (>= (- row (n-of line)) bottom))
                      (reverse acc)
                      (loop (+ line 1) (+ row 1 (n-of (+ line 1))) (cons (list line row (n-of line)) acc))))]
         [above (let loop ([line (- cur 1)] [row (- cur-row 1 (n-of cur))] [acc '()])
                  (if (or (< line 0) (< row top))
                      acc
                      (loop (- line 1) (- row 1 (n-of line)) (cons (list line row (n-of line)) acc))))])
    (append above below)))

;; The first line of the next (dir 1) or previous (dir -1) hunk relative to `line`, wrapping
;; around; #f when there are none.
(define (next-hunk-start hunks total line dir)
  (let ([starts (map (lambda (h) (max 1 (min total (hash-ref h 'start)))) hunks)])
    (cond
      [(null? starts) #f]
      [(= dir 1) (let ([after (filter (lambda (s) (> s line)) starts)]) (if (pair? after) (car after) (car starts)))]
      [else (let ([before (filter (lambda (s) (< s line)) starts)])
              (if (pair? before) (list-ref before (- (length before) 1)) (list-ref starts (- (length starts) 1))))])))
