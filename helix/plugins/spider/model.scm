;; spider model: where the subword motions stop on one line. No editor access, so it runs
;; headless (see tests/run.sh).
;;
;; Port of the pattern logic in nvim-spider (chrisgrieser/nvim-spider, lua/spider/*). A line
;; has "tokens" (a start and an end, 0-based, end inclusive):
;;
;;   digits                  123
;;   camelCase pieces        Foo  foo           (an uppercase letter plus the lowercase run after it)
;;   ALL CAPS runs           FOO  HTTP          (two or more uppercase letters; HTTP in HTTPRequest)
;;   lone uppercase pieces   A in A_B_C         (an uppercase run that is a whole alphanumeric run)
;;   significant punctuation ==  in `a == b`    (a punctuation run with whitespace or a line edge on both sides)
;;
;; Everything else (the `.` in `foo.bar`, the `(` in `f(x)`) is not a stop. Backward motions
;; use the same tokens, so w/e/b/ge always agree with each other.
;;
;; The second half works on a whole document (see `doc`) and decides the selection each
;; motion makes, the way Helix's own w / e / b do.

(provide line-tokens
         line-target
         doc
         string->doc
         doc-move
         doc-step)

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

;; %u%u+, except that a run followed by a lowercase letter gives its last capital to the
;; camelCase word after it: HTTPRequest is HTTP + Request (nvim-spider would end it at R).
(define (scan-all-caps v n)
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [(upper? (vector-ref v i))
       (let* ([j (run-end v n i upper?)]
              [end (if (and (< j n) (lower? (vector-ref v j))) (- j 1) j)])
         (if (>= (- end i) 2)
             (loop j (cons (cons i (- end 1)) acc))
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
;;; --- documents ---------------------------------------------------------------------------
;; A document as three procedures, so the same code runs on a Helix rope and on a test string.
;;   (lines) -> number of lines
;;   (start n) -> char index where line n starts
;;   (text n) -> line n without its line ending

(struct doc (lines start text))

;;@doc
;; A doc over a plain string with \n line endings, for tests.
(define (string->doc str)
  (let* ([texts (list->vector (split-lines str))]
         [starts (list->vector (line-starts (vector->list texts)))])
    (doc (lambda () (vector-length texts))
         (lambda (n) (vector-ref starts n))
         (lambda (n) (vector-ref texts n)))))

(define (split-lines str)
  (let loop ([chars (string->list str)] [cur '()] [acc '()])
    (cond
      [(null? chars) (reverse (cons (list->string (reverse cur)) acc))]
      [(equal? (car chars) #\newline) (loop (cdr chars) '() (cons (list->string (reverse cur)) acc))]
      [else (loop (cdr chars) (cons (car chars) cur) acc)])))

(define (line-starts texts)
  (let loop ([texts texts] [at 0] [acc '()])
    (if (null? texts)
        (reverse acc)
        (loop (cdr texts) (+ at (string-length (car texts)) 1) (cons at acc)))))

;; The line holding char index `idx`: the last line that starts at or before it.
(define (doc-line-of d idx)
  (let loop ([lo 0] [hi (- ((doc-lines d)) 1)])
    (if (>= lo hi)
        lo
        (let ([mid (quotient (+ lo hi 1) 2)])
          (if (<= ((doc-start d) mid) idx) (loop mid hi) (loop lo (- mid 1)))))))

(define (forward? key) (or (equal? key 'w) (equal? key 'e)))

;;@doc
;; Char index the motion `key` lands on from char index `idx`, or #f at the start or end of
;; the document. Moves across lines when the current one has no more stops; blank lines are
;; skipped, like nvim-spider.
(define (doc-move d key idx)
  (let* ([lines ((doc-lines d))]
         [start (doc-start d)]
         [text (doc-text d)]
         [line (doc-line-of d idx)])
    (let loop ([line line] [cur (- idx (start line))])
      (let ([target (line-target (text line) key cur)])
        (cond
          [target (+ (start line) target)]
          [(forward? key) (and (< (+ line 1) lines) (loop (+ line 1) -1))]
          [else (and (> line 0) (loop (- line 1) (string-length (text (- line 1)))))])))))

;; Is char index `idx` the start (or end) of a token? #f for line endings and out of range.
(define (token-edge? d edge idx)
  (and (>= idx 0)
       (let* ([line (doc-line-of d idx)]
              [col (- idx ((doc-start d) line))]
              [tokens (line-tokens ((doc-text d) line))])
         (and (member col (if (equal? edge 'start) (car tokens) (cadr tokens))) #t))))

(define (same-line? d a b) (= (doc-line-of d a) (doc-line-of d b)))

;;@doc
;; (doc-step d key s) -> (cons anchor head) or #f: the selection Helix's own motion would make
;; from cursor char `s`, with spider's stops. Ranges are Helix's: `head` is exclusive when it
;; is after `anchor`.
;;   w   from the cursor to just before the next start      (foo|Bar -> select "Bar" on the next w)
;;   e   from the cursor to the end of the subword
;;   b   from the cursor back to the start of the subword
;;   ge  the cursor moves back to the end of the previous subword (no selection)
;; When the cursor is on the last char of a subword, w and e start on the next char, and b
;; leaves the cursor char out, so repeating a motion selects one subword at a time. When the
;; motion crosses a line, w first selects the rest of the line, then the subword it lands on;
;; e and b select the subword they land on.
(define (doc-step d key s)
  (cond
    [(equal? key 'w)
     (let* ([a (if (shift-forward? d s) (+ s 1) s)]
            [t (doc-move d 'w (- a 1))]
            [t (and t (if (= t a) (doc-move d 'w a) t))])
       (cond
         [(not t) #f]
         [(same-line? d a t) (cons a t)]
         ;; the rest of the line first, like Helix's w on the last word of a line
         [(< a (doc-line-end d a)) (cons a (doc-line-end d a))]
         [else (cons t (+ (doc-word-end d t) 1))]))]
    [(equal? key 'e)
     (let* ([a (if (shift-forward? d s) (+ s 1) s)]
            [t (doc-move d 'e s)])
       (cond
         [(not t) #f]
         [(same-line? d a t) (cons a (+ t 1))]
         [else (cons (doc-word-start d t) (+ t 1))]))]
    [(equal? key 'b)
     (let* ([a (if (or (token-edge? d 'start s) (token-edge? d 'end (- s 1))) s (+ s 1))]
            [t (doc-move d 'b s)])
       (cond
         [(not t) #f]
         [(same-line? d s t) (cons a t)]
         [else (cons (+ (doc-word-end d t) 1) t)]))]
    [else
     (let ([t (doc-move d 'ge s)])
       (and t (cons t (+ t 1))))]))

;; w and e start after the cursor char when it ends a subword, sits just before one, or is the
;; last char of its line.
(define (shift-forward? d s)
  (or (token-edge? d 'end s) (token-edge? d 'start (+ s 1)) (= (+ s 1) (doc-line-end d s))))

;; Char index of the line ending of idx's line (one past its last char).
(define (doc-line-end d idx)
  (let ([line (doc-line-of d idx)])
    (+ ((doc-start d) line) (string-length ((doc-text d) line)))))

;; The end of the token starting at `t`, and the start of the token ending at `t`, staying on
;; t's line.
(define (doc-word-end d t)
  (let ([e (doc-move d 'e (- t 1))])
    (if (and e (same-line? d e t))
        e
        (let ([line (doc-line-of d t)])
          (max t (- (+ ((doc-start d) line) (string-length ((doc-text d) line))) 1))))))

(define (doc-word-start d t)
  (let ([b (doc-move d 'b (+ t 1))])
    (if (and b (same-line? d b t)) b ((doc-start d) (doc-line-of d t)))))
