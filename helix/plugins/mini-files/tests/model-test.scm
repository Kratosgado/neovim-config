;; Headless tests for model.scm. Run: plugins/mini-files/tests/run.sh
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

(define (line text src) (hash 'text text 'src src))
(define (view dir children lines) (hash 'dir dir 'children children 'lines lines))
(define (unchanged dir children) (view dir children (map (lambda (c) (line (path-basename c) c)) children)))
(define dirs '("/p/sub" "/p/other"))
(define (dir? p) (and (member p dirs) #t))
(define (summary actions)
  (map (lambda (a) (list (hash-ref a 'action) (hash-ref a 'from) (hash-ref a 'to))) actions))

;; paths
(check "normalize" (path-normalize "/a//b/") "/a/b")
(check "join" (path-join "/a" "b/c/") "/a/b/c")
(check "parent" (path-parent "/a/b") "/a")
(check "parent of top" (path-parent "/a") "/")
(check "parent of root" (path-parent "/") #f)
(check "basename" (path-basename "/a/b.txt") "b.txt")
(check "shorten" (path-shorten "/home/u/x" "/home/u") "~/x")
(check "replace prefix" (path-replace-prefix "/a/b/c" "/a/b" "/a/z") "/a/z/c")
(check "replace prefix, sibling untouched" (path-replace-prefix "/a/bc" "/a/b" "/a/z") "/a/bc")

;; layout
(check "range: all fit" (visible-depth-range 3 1 200 30 15 80 #t) (cons 0 2))
(check "range: narrow" (visible-depth-range 5 4 60 30 15 80 #t) (cons 3 4))
(check "range: one column" (visible-depth-range 4 2 40 30 15 80 #t) (cons 2 2))

;; actions
(define kids '("/p/a.txt" "/p/b.txt" "/p/sub"))
(check "unchanged: nothing" (compute-fs-actions (list (unchanged "/p" kids)) dir?) '())
(check "rename"
       (summary (compute-fs-actions
                 (list (view "/p" kids (list (line "z.txt" "/p/a.txt") (line "b.txt" "/p/b.txt") (line "sub" "/p/sub"))))
                 dir?))
       '((rename "/p/a.txt" "/p/z.txt")))
(check "create file and dir"
       (summary (compute-fs-actions
                 (list (view "/p" kids (append (map (lambda (c) (line (path-basename c) c)) kids)
                                               (list (line "new.txt" #f) (line "nd/" #f) (line "   " #f)))))
                 dir?))
       '((create #f "/p/new.txt") (create #f "/p/nd/")))
(check "delete"
       (summary (compute-fs-actions (list (view "/p" kids (list (line "a.txt" "/p/a.txt") (line "sub" "/p/sub")))) dir?))
       '((delete "/p/b.txt" #f)))
(check "move into other dir (dd + p)"
       (summary (compute-fs-actions
                 (list (view "/p" kids (list (line "b.txt" "/p/b.txt") (line "sub" "/p/sub")))
                       (view "/p/sub" '() (list (line "a.txt" "/p/a.txt"))))
                 dir?))
       '((move "/p/a.txt" "/p/sub/a.txt")))
(check "copy into other dir (yy + p)"
       (summary (compute-fs-actions
                 (list (unchanged "/p" kids) (view "/p/sub" '() (list (line "a.txt" "/p/a.txt"))))
                 dir?))
       '((copy "/p/a.txt" "/p/sub/a.txt")))
(check "trailing slash on a dir changes nothing"
       (compute-fs-actions (list (view "/p" kids (list (line "a.txt" "/p/a.txt") (line "b.txt" "/p/b.txt") (line "sub/" "/p/sub"))))
                           dir?)
       '())
(check "file -> file/ is delete + create dir"
       (summary (compute-fs-actions
                 (list (view "/p" kids (list (line "a.txt/" "/p/a.txt") (line "b.txt" "/p/b.txt") (line "sub" "/p/sub"))))
                 dir?))
       '((delete "/p/a.txt" #f) (create #f "/p/a.txt/")))
(check "delete dir, act inside it first"
       (summary (compute-fs-actions
                 (list (view "/p" kids (list (line "a.txt" "/p/a.txt") (line "b.txt" "/p/b.txt")))
                       (view "/p/sub" '("/p/sub/x") (list (line "y" "/p/sub/x"))))
                 dir?))
       '((rename "/p/sub/x" "/p/sub/y") (delete "/p/sub" #f)))
(check "adjust after move"
       (summary (adjust-after-move "/p/sub" "/p/s2"
                                   (list (hash 'action 'rename 'from "/p/sub/x" 'to "/p/sub/y" 'dir "/p/sub"))))
       '((rename "/p/s2/x" "/p/s2/y")))
(check "confirm lines"
       (actions->lines (list (hash 'action 'rename 'from "/home/u/a" 'to "/home/u/b" 'dir "/home/u")
                             (hash 'action 'create 'from #f 'to "/home/u/d/" 'dir "/home/u"))
                       "/home/u")
       '("CONFIRM FILE SYSTEM ACTIONS" "" "~" "  RENAME │ a => b" "  CREATE │ d (directory)" ""))

;; list-entries against a scratch directory
(define tmp "/tmp/mini-files-test")
(when (path-exists? tmp) (delete-directory! (string-append tmp "/zdir")) (delete-file! (string-append tmp "/B.txt"))
  (delete-file! (string-append tmp "/a.txt")) (delete-file! (string-append tmp "/.hidden")) (delete-directory! tmp))
(create-directory! tmp)
(create-directory! (string-append tmp "/zdir"))
(for-each (lambda (n) (call-with-output-file (string-append tmp "/" n) (lambda (_) #t))) '("B.txt" "a.txt" ".hidden"))
(check "list: dirs first, case-insensitive, hidden filtered"
       (map (lambda (e) (hash-ref e 'name)) (list-entries tmp #f))
       '("zdir" "a.txt" "B.txt"))
(check "list: hidden shown" (length (list-entries tmp #t)) 4)

(displayln (if (= failures 0) "all passed" (string-append (number->string failures) " failed")))
(when (> failures 0) (error "tests failed"))
