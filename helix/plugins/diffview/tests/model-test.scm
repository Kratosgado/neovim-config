;; Headless tests for model.scm. Run: plugins/diffview/tests/run.sh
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

(define NUL (string (integer->char 0)))
(define (nul . parts) (apply string-append (map (lambda (p) (string-append p NUL)) parts)))

;;; --- status ---
(define status
  (nul "1 M. N... 100644 100644 100644 aaa bbb staged.txt"
       "1 .M N... 100644 100644 100644 aaa bbb work.txt"
       "1 MM N... 100644 100644 100644 aaa bbb both.txt"
       "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt" "old name.txt"
       "u UU N... 100644 100644 100644 100644 aaa bbb ccc conflict file.txt"
       "u AA N... 100644 100644 100644 100644 aaa bbb ccc added.txt"
       "? new.txt"))
(define es (parse-status status))
(check "entry count" (length es) 8)
(define (field e k) (hash-ref e k))
(check "staged" (list (field (list-ref es 0) 'path) (field (list-ref es 0) 'group) (field (list-ref es 0) 'letter)) '("staged.txt" staged "M"))
(check "unstaged" (list (field (list-ref es 1) 'path) (field (list-ref es 1) 'group)) '("work.txt" unstaged))
(check "both sides" (map (lambda (i) (field (list-ref es i) 'group)) '(2 3)) '(staged unstaged))
(check "rename" (list (field (list-ref es 4) 'path) (field (list-ref es 4) 'orig) (field (list-ref es 4) 'letter)) '("new name.txt" "old name.txt" "R"))
(check "conflict path with space" (list (field (list-ref es 5) 'path) (field (list-ref es 5) 'group)) '("conflict file.txt" conflict))
(check "AA conflict" (field (list-ref es 6) 'group) 'conflict)
(check "untracked" (list (field (list-ref es 7) 'path) (field (list-ref es 7) 'group)) '("new.txt" untracked))
(check "branch" (parse-branch (nul "# branch.oid abc" "# branch.head main" "? x")) "main")
(check "no branch" (parse-branch (nul "? x")) #f)
(check "empty status" (parse-status "") '())
(check "conflict-xy" (list (conflict-xy? "UU") (conflict-xy? "MM")) '(#t #f))

(define rows (panel-rows es '()))
(check "rows: headers and files" (map (lambda (r) (hash-ref r 'kind)) (take rows 2)) '(header file))
(check "rows: order" (map (lambda (r) (hash-ref r 'group)) (filter (lambda (r) (equal? (hash-ref r 'kind) 'header)) rows))
       '(conflict staged unstaged untracked))
(check "rows: collapsed hides files" (length (panel-rows es '(conflict staged unstaged untracked))) 4)
(check "rows: empty" (panel-rows '() '()) '())

;;; --- conflicts ---
(define two
  (string-append "top\n"
                 "<<<<<<< HEAD\nour1\nour2\n=======\ntheir1\n>>>>>>> feature\n"
                 "mid\n"
                 "<<<<<<< HEAD\nA\n=======\nB\nC\n>>>>>>> feature\n"
                 "end\n"))
(define rs (parse-conflicts two))
(check "region count" (length rs) 2)
(check "region lines" (map (lambda (k) (hash-ref (car rs) k)) '(start sep end)) '(1 4 6))
(check "region ours/theirs" (list (hash-ref (car rs) 'ours) (hash-ref (car rs) 'theirs)) '(("our1" "our2") ("their1")))
(check "labels" (list (hash-ref (car rs) 'ours-label) (hash-ref (car rs) 'theirs-label)) '("HEAD" "feature"))
(check "second region" (map (lambda (k) (hash-ref (cadr rs) k)) '(start end)) '(8 13))
(check "count" (count-conflicts two) 2)
(check "no conflicts" (parse-conflicts "a\nb\n") '())
(check "unterminated ignored" (parse-conflicts "<<<<<<< HEAD\nx\n=======\ny\n") '())
(check "marker needs 7 chars exactly" (parse-conflicts "<<<<<<<<< x\n=======\n>>>>>>>\n") '())

(check "ours" (resolve-region two (car rs) 'ours)
       (string-append "top\nour1\nour2\nmid\n<<<<<<< HEAD\nA\n=======\nB\nC\n>>>>>>> feature\nend\n"))
(check "theirs" (resolve-region two (car rs) 'theirs)
       (string-append "top\ntheir1\nmid\n<<<<<<< HEAD\nA\n=======\nB\nC\n>>>>>>> feature\nend\n"))
(check "both" (resolve-region two (cadr rs) 'both) (string-append "top\n<<<<<<< HEAD\nour1\nour2\n=======\ntheir1\n>>>>>>> feature\nmid\nA\nB\nC\nend\n"))
(check "none" (resolve-region two (cadr rs) 'none) (string-append "top\n<<<<<<< HEAD\nour1\nour2\n=======\ntheir1\n>>>>>>> feature\nmid\nend\n"))
(check "base without diff3" (resolve-region two (car rs) 'base) #f)

;; resolving everything leaves no markers
(define all-ours (resolve-region (resolve-region two (car rs) 'ours) (car (parse-conflicts (resolve-region two (car rs) 'ours))) 'ours))
(check "all resolved" (count-conflicts all-ours) 0)
(check "all resolved text" all-ours "top\nour1\nour2\nmid\nA\nend\n")

;; resolve-text picks the region under the line, else the next one
(check "resolve-text inside" (car (resolve-text two 3 'ours)) (resolve-region two (car rs) 'ours))
(check "resolve-text next" (car (resolve-text two 7 'ours)) (resolve-region two (cadr rs) 'ours))
(check "resolve-text wraps" (car (resolve-text two 14 'theirs)) (resolve-region two (car rs) 'theirs))
(check "resolve-text none" (resolve-text "a\nb\n" 0 'ours) #f)

(check "next" (hash-ref (next-region rs 0 1) 'start) 1)
(check "next from inside" (hash-ref (next-region rs 1 1) 'start) 8)
(check "next wraps" (hash-ref (next-region rs 8 1) 'start) 1)
(check "prev" (hash-ref (next-region rs 8 -1) 'start) 1)
(check "prev wraps" (hash-ref (next-region rs 1 -1) 'start) 8)
(check "next empty" (next-region '() 0 1) #f)

;; diff3
(define d3
  (string-append "<<<<<<< HEAD\nours\n||||||| base\norig1\norig2\n=======\ntheirs\n>>>>>>> topic\ntail"))
(define r3 (car (parse-conflicts d3)))
(check "diff3 sections" (list (hash-ref r3 'ours) (hash-ref r3 'base) (hash-ref r3 'theirs)) '(("ours") ("orig1" "orig2") ("theirs")))
(check "diff3 lines" (map (lambda (k) (hash-ref r3 k)) '(start base-at sep end)) '(0 2 5 7))
(check "diff3 base" (resolve-region d3 r3 'base) "orig1\norig2\ntail")
(check "diff3 ours no trailing newline" (resolve-region d3 r3 'ours) "ours\ntail")
(define kinds (conflict-line-kinds (list r3)))
(check "kinds" (map (lambda (n) (hash-ref kinds n)) '(1 2 3 4 5 6 7 8)) '(marker ours marker base base marker theirs marker))
(check "kinds outside" (hash-try-get kinds 9) #f)

;;; --- side-line ---
;; result: a / conflict 1 (ours x, theirs y1 y2) / b / merged / conflict 2 (ours z, theirs w) / c
(define merged (string-append "a\n<<<<<<< HEAD\nx\n=======\ny1\ny2\n>>>>>>> t\nb\nmerged\n"
                              "<<<<<<< HEAD\nz\n=======\nw\n>>>>>>> t\nc"))
(define mrs (parse-conflicts merged))
(define ours-text "a\nx\nb\nz\nc")             ; ours lacks the auto-merged line
(define theirs-text "a\ny1\ny2\nb\nmerged\nw\nc")
(check "side ours 1" (side-line mrs (car mrs) 'ours ours-text) 1)
(check "side theirs 1" (side-line mrs (car mrs) 'theirs theirs-text) 1)
(check "side ours 2 (drifted)" (side-line mrs (cadr mrs) 'ours ours-text) 3)
(check "side theirs 2" (side-line mrs (cadr mrs) 'theirs theirs-text) 5)
(check "side nearest match" (side-line (parse-conflicts "<<<<<<< a\nq\n=======\nr\n>>>>>>> b") (car (parse-conflicts "<<<<<<< a\nq\n=======\nr\n>>>>>>> b")) 'ours "q\nk\nk\nq") 0)
(check "side empty block clamps" (side-line mrs (cadr mrs) 'ours "only") 0)
(check "side no match estimates" (side-line mrs (car mrs) 'theirs "a\nzz\nzz\nb") 1)

(check "name HEAD" (side-name "HEAD" "main") "HEAD (main)")
(check "name detached" (side-name "HEAD" "(detached)") "HEAD")
(check "name branch" (side-name "topic" "main") "topic")
(check "name empty" (side-name "" "main") #f)
(check "dir HEAD" (side-dir "ours" "HEAD (main)") "ours-HEAD-main")
(check "dir slash" (side-dir "theirs" "feature/x") "theirs-feature-x")
(check "dir rebase" (side-dir "theirs" "a1b2c3d (Add: thing)") "theirs-a1b2c3d-Add-thing")
(check "dir none" (side-dir "ours" #f) "ours")

;;; --- history ---
(define US (string (integer->char 31)))
(define log (string-append "abc123" US "abc123full" US "Ann" US "2 days ago" US "fix: thing\n"
                           "def456" US "def456full" US "Bob" US "3 weeks ago" US "feat: a | b\n"))
(define h (parse-log log))
(check "log count" (length h) 2)
(check "log fields" (map (lambda (k) (hash-ref (car h) k)) '(short hash author when subject)) '("abc123" "abc123full" "Ann" "2 days ago" "fix: thing"))
(check "log subject keeps separators" (hash-ref (cadr h) 'subject) "feat: a | b")
(check "log empty" (parse-log "") '())

(if (> failures 0) (error "tests failed") (displayln "all passed"))
