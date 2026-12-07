;; Minimal JSON reader for Steel (no JSON library ships with the Helix fork).
;;
;;   (json-parse "{\"a\": [1, true]}")  =>  (hash "a" '(1 #true))
;;
;; objects -> immutable hash with string keys, arrays -> lists,
;; true/false -> #true/#false, null -> 'null, numbers -> numbers.
;; Raises an error (string) on malformed input.

(provide json-parse
         json-ref)

(define (ws? c)
  (or (char=? c #\space) (char=? c #\newline) (char=? c #\tab) (char=? c #\return)))

(define (skip-ws cs)
  (if (and (pair? cs) (ws? (car cs))) (skip-ws (cdr cs)) cs))

(define (fail msg cs)
  (error! (string-append "json: " msg " near '" (list->string (if (> (length cs) 12) (take cs 12) cs)) "'")))

;; Each reader returns (cons value remaining-chars).

(define (read-value cs)
  (let ([cs (skip-ws cs)])
    (cond
      [(null? cs) (fail "unexpected end" cs)]
      [else
       (let ([c (car cs)])
         (cond
           [(char=? c #\{) (read-object (cdr cs))]
           [(char=? c #\[) (read-array (cdr cs))]
           [(char=? c #\") (read-string (cdr cs))]
           [(literal? cs "true") (cons #true (list-tail cs 4))]
           [(literal? cs "false") (cons #false (list-tail cs 5))]
           [(literal? cs "null") (cons 'null (list-tail cs 4))]
           [else (read-number cs)]))])))

(define (literal? cs word)
  (let loop ([cs cs] [w (string->list word)])
    (cond
      [(null? w) #true]
      [(null? cs) #false]
      [(char=? (car cs) (car w)) (loop (cdr cs) (cdr w))]
      [else #false])))

(define (number-char? c)
  (or (and (char>=? c #\0) (char<=? c #\9)) (char=? c #\-) (char=? c #\+) (char=? c #\.) (char=? c #\e) (char=? c #\E)))

(define (read-number cs)
  (let loop ([cs cs] [acc '()])
    (if (and (pair? cs) (number-char? (car cs)))
        (loop (cdr cs) (cons (car cs) acc))
        (let ([n (string->number (list->string (reverse acc)))])
          (if n (cons n cs) (fail "bad value" cs))))))

(define (hex-value c)
  (cond
    [(and (char>=? c #\0) (char<=? c #\9)) (- (char->integer c) 48)]
    [(and (char>=? c #\a) (char<=? c #\f)) (+ 10 (- (char->integer c) 97))]
    [(and (char>=? c #\A) (char<=? c #\F)) (+ 10 (- (char->integer c) 65))]
    [else 0]))

(define (read-string cs)
  (let loop ([cs cs] [acc '()])
    (cond
      [(null? cs) (fail "unterminated string" cs)]
      [(char=? (car cs) #\") (cons (list->string (reverse acc)) (cdr cs))]
      [(char=? (car cs) #\\)
       (let ([n (if (pair? (cdr cs)) (cadr cs) #\\)])
         (cond
           [(char=? n #\n) (loop (cddr cs) (cons #\newline acc))]
           [(char=? n #\t) (loop (cddr cs) (cons #\tab acc))]
           [(char=? n #\r) (loop (cddr cs) (cons #\return acc))]
           [(char=? n #\b) (loop (cddr cs) (cons #\backspace acc))]
           [(char=? n #\f) (loop (cddr cs) (cons #\space acc))]
           [(char=? n #\u)
            (let* ([h (take (cddr cs) 4)]
                   [code (foldl (lambda (c a) (+ (* a 16) (hex-value c))) 0 h)])
              (loop (list-tail cs 6) (cons (integer->char code) acc)))]
           [else (loop (cddr cs) (cons n acc))]))]
      [else (loop (cdr cs) (cons (car cs) acc))])))

(define (read-array cs)
  (let ([cs (skip-ws cs)])
    (if (and (pair? cs) (char=? (car cs) #\]))
        (cons '() (cdr cs))
        (let loop ([cs cs] [acc '()])
          (let* ([r (read-value cs)]
                 [rest (skip-ws (cdr r))]
                 [acc (cons (car r) acc)])
            (cond
              [(null? rest) (fail "unterminated array" rest)]
              [(char=? (car rest) #\,) (loop (cdr rest) acc)]
              [(char=? (car rest) #\]) (cons (reverse acc) (cdr rest))]
              [else (fail "expected , or ]" rest)]))))))

(define (read-object cs)
  (let ([cs (skip-ws cs)])
    (if (and (pair? cs) (char=? (car cs) #\}))
        (cons (hash) (cdr cs))
        (let loop ([cs cs] [acc (hash)])
          (let ([cs (skip-ws cs)])
            (unless (and (pair? cs) (char=? (car cs) #\"))
              (fail "expected key" cs))
            (let* ([k (read-string (cdr cs))]
                   [after (skip-ws (cdr k))])
              (unless (and (pair? after) (char=? (car after) #\:))
                (fail "expected :" after))
              (let* ([v (read-value (cdr after))]
                     [rest (skip-ws (cdr v))]
                     [acc (hash-insert acc (car k) (car v))])
                (cond
                  [(null? rest) (fail "unterminated object" rest)]
                  [(char=? (car rest) #\,) (loop (cdr rest) acc)]
                  [(char=? (car rest) #\}) (cons acc (cdr rest))]
                  [else (fail "expected , or }" rest)]))))))))

(define (json-parse str)
  (car (read-value (string->list str))))

;; (json-ref obj "key" default): safe lookup that tolerates non-objects.
(define (json-ref obj key default)
  (if (hash? obj)
      (if (hash-contains? obj key)
          (let ([v (hash-ref obj key)])
            (if (equal? v 'null) default v))
          default)
      default))

;;; --- writer ---------------------------------------------------------------

(provide json-stringify)

(define (escape-string s)
  (list->string
   (let loop ([cs (string->list s)] [acc '()])
     (if (null? cs)
         (reverse acc)
         (let ([c (car cs)])
           (cond
             [(char=? c #\") (loop (cdr cs) (append (list #\" #\\) acc))]
             [(char=? c #\\) (loop (cdr cs) (append (list #\\ #\\) acc))]
             [(char=? c #\newline) (loop (cdr cs) (append (list #\n #\\) acc))]
             [(char=? c #\tab) (loop (cdr cs) (append (list #\t #\\) acc))]
             [(char=? c #\return) (loop (cdr cs) (append (list #\r #\\) acc))]
             [else (loop (cdr cs) (cons c acc))]))))))

(define (indent n) (make-string (* 2 n) #\space))

;; Keys listed in `first-keys` come first (in that order), the rest alphabetically,
;; so rewriting a workspace file keeps it readable.
(define (ordered-keys obj first-keys)
  (let* ([all (hash-keys->list obj)]
         [head (filter (lambda (k) (hash-contains? obj k)) first-keys)]
         [rest (sort (filter (lambda (k) (not (member k first-keys))) all) string<?)])
    (append head rest)))

(define (join-lines items sep)
  (if (null? items)
      ""
      (foldl (lambda (x acc) (string-append acc sep x)) (car items) (cdr items))))

(define (stringify v depth first-keys)
  (cond
    [(string? v) (string-append "\"" (escape-string v) "\"")]
    [(equal? v #true) "true"]
    [(equal? v #false) "false"]
    [(equal? v 'null) "null"]
    [(number? v) (number->string v)]
    [(hash? v)
     (if (= 0 (length (hash-keys->list v)))
         "{}"
         (string-append
          "{\n"
          (join-lines (map (lambda (k)
                             (string-append (indent (+ depth 1))
                                            "\"" (escape-string k) "\": "
                                            (stringify (hash-ref v k) (+ depth 1) '())))
                           (ordered-keys v first-keys))
                      ",\n")
          "\n" (indent depth) "}"))]
    [(list? v)
     (cond
       [(null? v) "[]"]
       ;; short lists of scalars stay on one line
       [(null? (filter (lambda (x) (not (or (string? x) (number? x) (boolean? x)))) v))
        (string-append "[" (join-lines (map (lambda (x) (stringify x 0 '())) v) ", ") "]")]
       [else
        (string-append
         "[\n"
         (join-lines (map (lambda (x) (string-append (indent (+ depth 1)) (stringify x (+ depth 1) '()))) v)
                     ",\n")
         "\n" (indent depth) "]")])]
    [else "null"]))

(define (json-stringify v . first-keys)
  (stringify v 0 (if (null? first-keys) '() (car first-keys))))
