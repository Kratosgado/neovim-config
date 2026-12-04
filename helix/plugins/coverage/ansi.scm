;; ansi.scm: ANSI color escapes in runner output. No editor access, so it runs headless.
;; Part of coverage, see coverage.scm (a copy of neotest's ansi.scm).
;;
;; Runners color their output when asked (cargo --color always, pytest --color=yes, jest
;; --colors, FORCE_COLOR). Parsers read the text with the escapes stripped; the output window
;; draws the colors from `ansi-segments`.

(provide strip-ansi
         ansi-plain
         ansi-segments)

(define ESC (integer->char 27))

;; The index after the escape sequence starting at `i` (s[i] is ESC).
(define (escape-end s i)
  (let ([n (string-length s)])
    (cond
      [(>= (+ i 1) n) n]
      [(equal? (string-ref s (+ i 1)) #\[)
       ;; CSI: parameters and intermediates, then a final byte in @..~
       (let loop ([j (+ i 2)])
         (cond
           [(>= j n) n]
           [(let ([c (char->integer (string-ref s j))]) (and (>= c 64) (<= c 126))) (+ j 1)]
           [else (loop (+ j 1))]))]
      [(equal? (string-ref s (+ i 1)) #\])
       ;; OSC: up to BEL or ESC \
       (let loop ([j (+ i 2)])
         (cond
           [(>= j n) n]
           [(equal? (char->integer (string-ref s j)) 7) (+ j 1)]
           [(and (equal? (string-ref s j) ESC) (< (+ j 1) n)) (+ j 2)]
           [else (loop (+ j 1))]))]
      [else (min n (+ i 2))])))

;; Control characters other than tab, newline and carriage return (shift-in, bell, ...) that
;; terminals swallow; libtest prints a shift-in after each color reset.
(define (junk? c)
  (let ([n (char->integer c)])
    (and (< n 32) (not (= n 9)) (not (= n 10)) (not (= n 13)) (not (= n 27)))))

(define (strip-ansi s)
  (let ([n (string-length s)])
    (let loop ([i 0] [from 0] [acc '()])
      (cond
        [(>= i n) (apply string-append (reverse (cons (substring s from n) acc)))]
        [(equal? (string-ref s i) ESC)
         (let ([j (escape-end s i)]) (loop j j (cons (substring s from i) acc)))]
        [(junk? (string-ref s i)) (loop (+ i 1) (+ i 1) (cons (substring s from i) acc))]
        [else (loop (+ i 1) from acc)]))))

;; Attributes: hash with 'fg 'bg (#f, (list 'idx n) or (list 'rgb r g b)) and 'bold 'dim
;; 'italic 'underline (booleans).
(define ansi-plain (hash 'fg #f 'bg #f 'bold #f 'dim #f 'italic #f 'underline #f))

(define (sgr-codes params)
  (if (equal? params "") (list 0) (map (lambda (p) (or (string->number p) 0)) (split-many params ";"))))

;; Apply SGR codes to attributes.
(define (apply-sgr attrs codes)
  (cond
    [(null? codes) attrs]
    [else
     (let ([c (car codes)] [rest (cdr codes)])
       (cond
         [(= c 0) (apply-sgr ansi-plain rest)]
         [(= c 1) (apply-sgr (hash-insert attrs 'bold #t) rest)]
         [(= c 2) (apply-sgr (hash-insert attrs 'dim #t) rest)]
         [(= c 3) (apply-sgr (hash-insert attrs 'italic #t) rest)]
         [(= c 4) (apply-sgr (hash-insert attrs 'underline #t) rest)]
         [(= c 22) (apply-sgr (hash-insert (hash-insert attrs 'bold #f) 'dim #f) rest)]
         [(= c 23) (apply-sgr (hash-insert attrs 'italic #f) rest)]
         [(= c 24) (apply-sgr (hash-insert attrs 'underline #f) rest)]
         [(and (>= c 30) (<= c 37)) (apply-sgr (hash-insert attrs 'fg (list 'idx (- c 30))) rest)]
         [(and (>= c 90) (<= c 97)) (apply-sgr (hash-insert attrs 'fg (list 'idx (+ 8 (- c 90)))) rest)]
         [(= c 39) (apply-sgr (hash-insert attrs 'fg #f) rest)]
         [(and (>= c 40) (<= c 47)) (apply-sgr (hash-insert attrs 'bg (list 'idx (- c 40))) rest)]
         [(and (>= c 100) (<= c 107)) (apply-sgr (hash-insert attrs 'bg (list 'idx (+ 8 (- c 100)))) rest)]
         [(= c 49) (apply-sgr (hash-insert attrs 'bg #f) rest)]
         [(or (= c 38) (= c 48))
          (let ([key (if (= c 38) 'fg 'bg)])
            (cond
              [(and (pair? rest) (= (car rest) 5) (pair? (cdr rest)))
               (apply-sgr (hash-insert attrs key (list 'idx (cadr rest))) (cddr rest))]
              [(and (pair? rest) (= (car rest) 2) (>= (length rest) 4))
               (apply-sgr (hash-insert attrs key (list 'rgb (list-ref rest 1) (list-ref rest 2) (list-ref rest 3))) (list-tail rest 4))]
              [else (apply-sgr attrs '())]))]
         [else (apply-sgr attrs rest)]))]))

;; One line -> (cons segments attrs-at-end), segments a list of (text . attrs). `attrs` carries
;; over from the previous line, as a terminal would.
(define (ansi-segments line attrs)
  (let ([n (string-length line)])
    (let loop ([i 0] [from 0] [attrs attrs] [acc '()])
      (define (flush) (if (> i from) (cons (cons (substring line from i) attrs) acc) acc))
      (cond
        [(>= i n) (cons (reverse (flush)) attrs)]
        [(equal? (string-ref line i) ESC)
         (let* ([j (escape-end line i)]
                [seq (substring line i j)]
                [sgr? (and (> (string-length seq) 2) (equal? (string-ref seq 1) #\[) (ends-with? seq "m"))]
                [attrs2 (if sgr? (apply-sgr attrs (sgr-codes (substring seq 2 (- (string-length seq) 1)))) attrs)])
           (loop j j attrs2 (flush)))]
        [(junk? (string-ref line i)) (loop (+ i 1) (+ i 1) attrs (flush))]
        [else (loop (+ i 1) from attrs acc)]))))
