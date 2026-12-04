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
(check "punct only line" (walk "---" 'w -1) '(0))
(check "blank line" (walk "    " 'w -1) '())
(check "empty line" (walk "" 'b 0) '())
(check "ge" (walk "fooBar baz" 'ge 100) '(9 5 2))

(if (> failures 0)
    (begin (displayln failures " failed") (error "tests failed"))
    (displayln "all passed"))
