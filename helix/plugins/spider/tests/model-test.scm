;; Headless tests for model.scm. Run: plugins/spider/tests/run.sh
(require "../model.scm")

(define failures 0)
(define (check name got want)
  (if (equal? got want)
      (displayln "ok   " name)
      (begin
        (set! failures (+ failures 1))
        (displayln "FAIL " name)
        (displayln "     got:  " got)
        (displayln "     want: " want))))

;; every stop of one motion, walking along the line
(define (walk line key from)
  (let loop ([cur from] [acc '()])
    (let ([t (line-target line key cur)])
      (if t (loop t (cons t acc)) (reverse acc)))))

;; README example: local myVariableName = FOO_BAR_BAZ
(define ex "local myVariableName = FOO_BAR_BAZ")
(check "w subwords" (walk ex 'w -1) '(0 6 8 16 21 23 27 31))
(check "e subwords" (walk ex 'e -1) '(4 7 15 19 21 25 29 33))
(check "b subwords" (walk ex 'b 100) '(31 27 23 21 16 8 6 0))

;; insignificant punctuation is skipped, significant is a stop
(check "w punct" (walk "foo == bar .. \"baz\"" 'w -1) '(0 4 7 11 15))
(check "w call" (walk "foo:find(\"a\")" 'w -1) '(0 4 10))
(check "w digits" (walk "a1b22" 'w -1) '(0 1 2 3))
(check "w snake" (walk "my_var_name" 'w -1) '(0 3 7))
(check "w kebab" (walk "my-var-name" 'w -1) '(0 3 7))
(check "w acronym" (walk "parseHTTPRequest" 'w -1) '(0 5 9))
(check "e acronym" (walk "parseHTTPRequest" 'e -1) '(4 8 15))
(check "e caps" (walk "FOO_BAR" 'e -1) '(2 6))
(check "punct only line" (walk "---" 'w -1) '(0))
(check "blank line" (walk "    " 'w -1) '())
(check "empty line" (walk "" 'b 0) '())
(check "ge" (walk "fooBar baz" 'ge 100) '(9 5 2))

;; --- selections (doc-step) -----------------------------------------------------------------
;; Each step starts from the cursor char of the previous selection, the way spider.scm does.
(define (cursor-of r) (if (> (cdr r) (car r)) (- (cdr r) 1) (cdr r)))
(define (steps text key from n)
  (let ([d (string->doc text)])
    (let loop ([s from] [n n] [acc '()])
      (let ([r (and (> n 0) (doc-step d key s))])
        (if r (loop (cursor-of r) (- n 1) (cons r acc)) (reverse acc))))))
;; the selected text of each step
(define (picked text key from n)
  (map (lambda (r) (substring text (min (car r) (cdr r)) (max (car r) (cdr r)))) (steps text key from n)))

(check "sel w" (picked ex 'w 0 7) '("local " "my" "Variable" "Name " "= " "FOO_" "BAR_"))
(check "sel e" (picked ex 'e 0 4) '("local" " my" "Variable" "Name"))
(check "sel b" (picked ex 'b 33 4) '("BAZ" "BAR_" "FOO_" "= "))
(check "sel w mid word" (picked "fooBar baz" 'w 1 1) '("oo"))
(check "sel e end of word" (picked "foo  bar" 'e 2 1) '("  bar"))
(check "sel w next line" (picked "foo\n  barBaz" 'w 0 2) '("foo" "bar"))
(check "sel e next line" (picked "foo\n  barBaz" 'e 2 1) '("bar"))
(check "sel b prev line" (picked "fooBar\nbaz" 'b 7 1) '("Bar"))
(check "sel w past line end" (picked "f(a)\nbar" 'w 0 3) '("(" "a)" "bar"))
(check "sel w end of doc" (steps "foo" 'w 2 1) '())
(check "ge" (steps "fooBar" 'ge 4 1) '((2 . 3)))

(if (> failures 0)
    (begin (displayln failures " failed") (error "tests failed"))
    (displayln "all passed"))
