;; model.scm: the parts of mini-diff that don't need Helix, tested with the `steel` CLI
;; (tests/run.sh): turning `diff -U0` output into hunks and per-line states.

(provide parse-hunks
         hunks->lines
         next-hunk-start)

;; "-12,3" or "+14" -> (start . count). A missing count means 1.
(define (parse-range s)
  (let* ([parts (split-many (substring s 1 (string-length s)) ",")]
         [start (string->number (car parts))]
         [count (if (pair? (cdr parts)) (string->number (cadr parts)) 1)])
    (and start count (cons start count))))

;; Hunks of `diff -U0 old new` as a list of
;; (hash 'kind 'add|'change|'delete 'start line 'count lines 'old-start n 'old-count n),
;; lines being 1-based lines of the new text. For a deletion, 'start is the line after the
;; removed text (the first line below it), and 'count is 0.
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
                               'old-count (cdr old))
                         acc))
             (loop (cdr ls) acc)))]
      [else (loop (cdr ls) acc)])))

;; line (1-based) -> 'add | 'change | 'delete. A change that grew marks its first old-count
;; lines 'change and the rest 'add. A deletion marks the line below it, or the last line.
(define (hunks->lines hunks total)
  (let loop ([hs hunks] [acc (hash)])
    (if (null? hs)
        acc
        (let* ([h (car hs)]
               [kind (hash-ref h 'kind)]
               [start (hash-ref h 'start)]
               [count (hash-ref h 'count)]
               [old-count (hash-ref h 'old-count)])
          (cond
            [(equal? kind 'delete)
             (let ([at (max 1 (min start total))])
               (loop (cdr hs) (if (hash-contains? acc at) acc (hash-insert acc at 'delete))))]
            [else
             (loop (cdr hs)
                   (let fill ([i 0] [acc acc])
                     (if (>= i count)
                         acc
                         (fill (+ i 1)
                               (hash-insert acc (+ start i) (if (and (equal? kind 'change) (< i old-count)) 'change 'add))))))])))))

;; The first line of the next (dir 1) or previous (dir -1) hunk relative to `line`, wrapping
;; around; #f when there are none.
(define (next-hunk-start hunks total line dir)
  (let ([starts (map (lambda (h) (max 1 (min total (hash-ref h 'start)))) hunks)])
    (cond
      [(null? starts) #f]
      [(= dir 1) (let ([after (filter (lambda (s) (> s line)) starts)]) (if (pair? after) (car after) (car starts)))]
      [else (let ([before (filter (lambda (s) (< s line)) starts)])
              (if (pair? before) (list-ref before (- (length before) 1)) (list-ref starts (- (length starts) 1))))])))
