;; Headless tests for model.scm. Run: plugins/mini-diff/tests/run.sh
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

(define diff-text
  (string-append "--- a\t2026\n+++ b\t2026\n"
                 "@@ -3,0 +4,2 @@\n+x\n+y\n"
                 "@@ -10,2 +12 @@\n-a\n-b\n+c\n"
                 "@@ -20 +21,3 @@\n-a\n+b\n+c\n+d\n"
                 "@@ -30,2 +32,0 @@\n-a\n-b\n"))
(define hunks (parse-hunks diff-text))
(check "hunk count" (length hunks) 4)
(check "add" (map (lambda (k) (hash-ref (car hunks) k)) '(kind start count)) '(add 4 2))
(check "change" (map (lambda (k) (hash-ref (cadr hunks) k)) '(kind start count old-count)) '(change 12 1 2))
(check "delete" (map (lambda (k) (hash-ref (cadddr hunks) k)) '(kind start count)) '(delete 33 0))
(check "no diff" (parse-hunks "") '())

(define lines (hunks->lines hunks 40))
(check "added lines" (list (hash-ref lines 4) (hash-ref lines 5)) '(add add))
(check "changed line" (hash-ref lines 12) 'change)
(check "grown change" (list (hash-ref lines 21) (hash-ref lines 22) (hash-ref lines 23)) '(change add add))
(check "deletion marks line below" (hash-ref lines 33) 'delete)
(check "deletion at end of file" (hash-ref (hunks->lines (parse-hunks "@@ -5,2 +4,0 @@\n") 4) 4) 'delete)

(check "next" (next-hunk-start hunks 40 4 1) 12)
(check "next wraps" (next-hunk-start hunks 40 33 1) 4)
(check "prev" (next-hunk-start hunks 40 12 -1) 4)
(check "prev wraps" (next-hunk-start hunks 40 1 -1) 33)
(check "none" (next-hunk-start '() 40 1 1) #f)

(check "removed text of a change" (hash-ref (cadr hunks) 'removed) '("a" "b"))
(check "removed text of a deletion" (hash-ref (cadddr hunks) 'removed) '("a" "b"))
(check "an add removes nothing" (hash-ref (car hunks) 'removed) '())
(check "header is not removed text" (hash-ref (car (parse-hunks "--- a\n+++ b\n@@ -1 +1 @@\n--x\n+y\n")) 'removed) '("-x"))
(check "hunk at a deleted marker line" (hash-ref (hunk-at-line hunks 33) 'kind) 'delete)
(check "hunk at a changed line" (hash-ref (hunk-at-line hunks 12) 'kind) 'change)
(check "no hunk on an added line" (hunk-at-line hunks 4) #f)
(check "no hunk elsewhere" (hunk-at-line hunks 8) #f)

(if (> failures 0) (error "tests failed") (displayln "all passed"))
