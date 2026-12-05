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

(define lines (hunks->lines hunks))
(check "added lines" (list (hash-ref lines 4) (hash-ref lines 5)) '(add add))
(check "changed line" (hash-ref lines 12) 'change)
(check "grown change" (list (hash-ref lines 21) (hash-ref lines 22) (hash-ref lines 23)) '(change add add))
(check "deletion marks no line" (hash-try-get lines 33) #f)

(check "next" (next-hunk-start hunks 40 4 1) 12)
(check "next wraps" (next-hunk-start hunks 40 33 1) 4)
(check "prev" (next-hunk-start hunks 40 12 -1) 4)
(check "prev wraps" (next-hunk-start hunks 40 1 -1) 33)
(check "none" (next-hunk-start '() 40 1 1) #f)

(check "removed text of a change" (hash-ref (cadr hunks) 'removed) '("a" "b"))
(check "removed text of a deletion" (hash-ref (cadddr hunks) 'removed) '("a" "b"))
(check "an add removes nothing" (hash-ref (car hunks) 'removed) '())
(check "header is not removed text" (hash-ref (car (parse-hunks "--- a\n+++ b\n@@ -1 +1 @@\n--x\n+y\n")) 'removed) '("-x"))
;; removed-blocks: 0-based line -> old lines shown above it
(define blocks (removed-blocks hunks 40))
(check "change text above its first new line" (hash-ref blocks 11) '("a" "b"))
(check "grown change text above its first line" (hash-ref blocks 20) '("a"))
(check "deletion text above the line below" (hash-ref blocks 32) '("a" "b"))
(check "adds have no block" (hash-try-get blocks 3) #f)
(check "deletion at end of file goes above the last line"
       (hash-ref (removed-blocks (parse-hunks "@@ -5,2 +4,0 @@\n-x\n-y\n") 5) 4) '("x" "y"))

;; layout-rows: (line content-row virtual-rows), cursor on line 5 at row 5, block of 2 above line 7
(define lay (layout-rows 5 5 (hash 7 2) 0 12 40))
(check "lines above the cursor" (car lay) '(0 0 0))
(check "cursor line" (list-ref lay 5) '(5 5 0))
(check "line before the block" (list-ref lay 6) '(6 6 0))
(check "line with the block" (list-ref lay 7) '(7 9 2))
(check "line after the block" (list-ref lay 8) '(8 10 0))
(check "stops at the bottom" (car (list-ref lay (- (length lay) 1))) 9)
;; a block above the cursor line pushes the lines above it up
(define lay2 (layout-rows 5 5 (hash 5 2) 0 8 40))
(check "cursor line with a block" (assoc 5 lay2) '(5 5 2))
(check "line above a block" (assoc 4 lay2) '(4 2 0))
(check "top line" (car lay2) '(2 0 0))
(check "stops at the end of the file" (length (layout-rows 0 0 (hash) 0 50 3)) 3)

(if (> failures 0) (error "tests failed") (displayln "all passed"))
