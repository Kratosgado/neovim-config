;; spider model: where the subword motions stop on one line. No editor access, so it runs
;; headless (see tests/run.sh).
;;
;; Port of the pattern logic in nvim-spider (chrisgrieser/nvim-spider, lua/spider/*). A line
;; has "tokens" (a start and an end, 0-based, end inclusive):
;;
;;   digits                  123
;;   camelCase pieces        Foo  foo           (an uppercase letter plus the lowercase run after it)
;;   ALL CAPS runs           FOO                (two or more uppercase letters)
;;   lone uppercase pieces   A in A_B_C         (an uppercase run that is a whole alphanumeric run)
;;   significant punctuation ==  in `a == b`    (a punctuation run with whitespace or a line edge on both sides)
;;
;; Everything else (the `.` in `foo.bar`, the `(` in `f(x)`) is not a stop. Backward motions
;; use the same tokens, so w/e/b/ge always agree with each other.

(provide line-tokens
         line-target)

;;; --- character classes ------------------------------------------------------------------

(define (code c) (char->integer c))

(define (space? c) (char-whitespace? c))
(define (digit? c) (char-digit? c))
;; Cased letters. Characters without case outside ASCII (CJK, ...) count as lowercase so that a
;; run of them is a token.
(define (upper? c)
  (and (not (equal? c (char-downcase c))) #t))
(define (lower? c)
  (and (not (space? c))
       (not (digit? c))
       (not (upper? c))
       (let ([n (code c)])
         (or (and (>= n 97) (<= n 122)) (and (> n 127) #t)))))
;; ASCII punctuation, like Lua's %p (so `_` is punctuation)
(define (punct? c)
  (let ([n (code c)])
    (or (and (>= n 33) (<= n 47)) (and (>= n 58) (<= n 64)) (and (>= n 91) (<= n 96)) (and (>= n 123) (<= n 126)))))
(define (alnum? c) (or (digit? c) (upper? c) (lower? c)))

;;; --- token scanners ---------------------------------------------------------------------
;; Each returns a list of (start . end) pairs, scanning left to right without overlaps (the way
;; Lua's gmatch does). `v` is a vector of chars, `n` its length.

(define (run-end v n i pred)
  (let loop ([j i])
    (if (and (< j n) (pred (vector-ref v j))) (loop (+ j 1)) j)))

(define (scan-numbers v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(digit? (vector-ref v i))
       (let ([j (run-end v n i digit?)])
         (loop j (cons (cons i (- j 1)) acc)))]
      [else (loop (+ i 1) acc)])))

;; %u?%l+
(define (scan-camel v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(and (upper? (vector-ref v i)) (< (+ i 1) n) (lower? (vector-ref v (+ i 1))))
       (let ([j (run-end v n (+ i 1) lower?)])
         (loop j (cons (cons i (- j 1)) acc)))]
      [(lower? (vector-ref v i))
       (let ([j (run-end v n i lower?)])
         (loop j (cons (cons i (- j 1)) acc)))]
      [else (loop (+ i 1) acc)])))

;; %u%u+
(define (scan-all-caps v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(upper? (vector-ref v i))
       (let ([j (run-end v n i upper?)])
         (if (>= (- j i) 2)
             (loop j (cons (cons i (- j 1)) acc))
             (loop j acc)))]
      [else (loop (+ i 1) acc)])))

;; %f[%w][%u]+%f[^%w]: an uppercase run that has no other alphanumerics next to it
(define (scan-lone-upper v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(and (upper? (vector-ref v i)) (or (= i 0) (not (alnum? (vector-ref v (- i 1))))))
       (let ([j (run-end v n i upper?)])
         (if (or (= j n) (not (alnum? (vector-ref v j))))
             (loop j (cons (cons i (- j 1)) acc))
             (loop j acc)))]
      [else (loop (+ i 1) acc)])))

;; punctuation runs with whitespace or a line edge on both sides
(define (scan-punct v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(and (punct? (vector-ref v i)) (or (= i 0) (space? (vector-ref v (- i 1)))))
       (let ([j (run-end v n i punct?)])
         (if (or (= j n) (space? (vector-ref v j)))
             (loop j (cons (cons i (- j 1)) acc))
             (loop j acc)))]
      [else (loop (+ i 1) acc)])))

;;; --- tokens and targets -----------------------------------------------------------------

;;@doc
;; (line-tokens line) -> (list starts ends): sorted, de-duplicated 0-based char indexes.
(define (line-tokens line)
  (let* ([v (list->vector (string->list line))]
         [n (vector-length v)]
         [all (append (scan-numbers v n) (scan-camel v n) (scan-all-caps v n) (scan-lone-upper v n) (scan-punct v n))])
    (list (sort-unique (map car all)) (sort-unique (map cdr all)))))

(define (sort-unique xs)
  (let loop ([sorted (sort xs <)] [acc '()])
    (cond
      [(null? sorted) (reverse acc)]
      [(and (pair? acc) (= (car acc) (car sorted))) (loop (cdr sorted) acc)]
      [else (loop (cdr sorted) (cons (car sorted) acc))])))

;;@doc
;; (line-target line key cur) -> index or #f.
;; `key` is 'w (next start), 'e (next end), 'b (previous start) or 'ge (previous end).
;; `cur` is the 0-based column to move from: -1 to count a token at column 0 when coming from
;; the line above, the line length when coming from the line below.
(define (line-target line key cur)
  (let* ([tokens (line-tokens line)]
         [starts (car tokens)]
         [ends (cadr tokens)])
    (cond
      [(equal? key 'w) (first-above starts cur)]
      [(equal? key 'e) (first-above ends cur)]
      [(equal? key 'b) (last-below starts cur)]
      [(equal? key 'ge) (last-below ends cur)]
      [else #f])))

(define (first-above xs cur)
  (cond
    [(null? xs) #f]
    [(> (car xs) cur) (car xs)]
    [else (first-above (cdr xs) cur)]))

(define (last-below xs cur)
  (let loop ([xs xs] [best #f])
    (cond
      [(null? xs) best]
      [(< (car xs) cur) (loop (cdr xs) (car xs))]
      [else best])))
