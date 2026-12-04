;; Headless tests for model.scm. Run: plugins/git-blame/tests/run.sh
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

(define porcelain
  (string-append "1234567890abcdef1234567890abcdef12345678 3 3 1\n"
                 "author Jane Doe\n"
                 "author-mail <jane@example.com>\n"
                 "author-time 1700000000\n"
                 "author-tz +0000\n"
                 "committer John Roe\n"
                 "committer-time 1700003600\n"
                 "summary Fix the thing\n"
                 "filename src/main.rs\n"
                 "\tfn main() {}\n"))
(define info (parse-porcelain porcelain))
(check "sha" (hash-ref info 'sha) "1234567890abcdef1234567890abcdef12345678")
(check "author" (hash-ref info 'author) "Jane Doe")
(check "author-time" (hash-ref info 'author-time) 1700000000)
(check "committer" (hash-ref info 'committer) "John Roe")
(check "summary" (hash-ref info 'summary) "Fix the thing")
(check "empty output" (parse-porcelain "") #f)
(check "committed" (uncommitted? info) #f)
(check "uncommitted"
       (uncommitted? (parse-porcelain (string-append (make-string 40 #\0) " 1 1 1\nauthor Not Committed Yet\n")))
       #t)

(check "tz +0530" (parse-tz-offset "+0530") 19800)
(check "tz -0100" (parse-tz-offset "-0100") -3600)

;; 1700000000 = 2023-11-14 22:13:20 UTC, a Tuesday
(define now 1700000000)
(check "nvim config format" (format-date "%m-%d-%Y %H:%M:%S" 1700000000 0 now) "11-14-2023 22:13:20")
(check "offset rolls the day" (format-date "%F %T" 1700000000 7200 now) "2023-11-15 00:13:20")
(check "%c" (format-date "%c" 1700000000 0 now) "Tue Nov 14 22:13:20 2023")
(check "12 hour" (format-date "%I:%M %p" 1700000000 0 now) "10:13 PM")
(check "epoch 0" (format-date "%F %a" 0 0 now) "1970-01-01 Thu")
(check "leap day" (format-date "%F" 951782400 0 now) "2000-02-29")
(check "before 1970" (format-date "%F %T" -1 0 now) "1969-12-31 23:59:59")
(check "%r" (format-date "%r" (- now 7200) 0 now) "2 hours ago")
(check "relative: now" (relative-time now now) "just now")
(check "relative: 1 day" (relative-time (- now 86400) now) "1 day ago")
(check "relative: years" (relative-time (- now (* 3 31536000)) now) "3 years ago")

(define date-of (lambda (t) (format-date "%m-%d-%Y %H:%M:%S" t 0 now)))
(check "template"
       (render-message " <summary> • <date> • <author> • <<sha>>" "  Not Committed Yet" info date-of)
       " Fix the thing • 11-14-2023 22:13:20 • Jane Doe • <1234567>")
(check "template: committer fields"
       (render-message "<committer> <committer-date>" "x" info date-of)
       "John Roe 11-14-2023 23:13:20")
(check "not committed"
       (render-message "<summary>" "  Not Committed Yet"
                       (hash 'sha (make-string 40 #\0) 'author "Not Committed Yet" 'author-time 0 'committer ""
                             'committer-time 0 'summary "")
                       date-of)
       "  Not Committed Yet")

(displayln (if (= failures 0) "all passed" (string-append (number->string failures) " failed")))
(when (> failures 0) (error "tests failed"))
