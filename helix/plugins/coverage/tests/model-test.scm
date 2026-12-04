;; Headless tests for model.scm. Run: plugins/coverage/tests/run.sh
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

;;; lcov
(define lcov
  (string-append "TN:\nSF:src/a.ts\nDA:1,3\nDA:2,0\nDA:3,1\nBRDA:3,0,0,1\nBRDA:3,0,1,0\nLF:3\nLH:2\nend_of_record\n"
                 "SF:/abs/b.dart\nDA:10,1\nend_of_record\n"))
(define r (parse-lcov lcov))
(check "lcov files" (sort (hash-keys->list r) string<?) '("/abs/b.dart" "src/a.ts"))
(check "lcov covered" (hash-ref (hash-ref r "src/a.ts") 1) 'covered)
(check "lcov uncovered" (hash-ref (hash-ref r "src/a.ts") 2) 'uncovered)
(check "lcov partial (missed branch)" (hash-ref (hash-ref r "src/a.ts") 3) 'partial)
(check "lcov crlf" (hash-ref (hash-ref (parse-lcov "SF:x.rs\r\nDA:4,0\r\nend_of_record\r\n") "x.rs") 4) 'uncovered)
(check "lcov dot-slash" (hash-keys->list (parse-lcov "SF:./x.rs\nDA:1,1\nend_of_record\n")) '("x.rs"))
(check "stats" (file-stats (hash-ref r "src/a.ts")) (cons 2 3))
(check "totals" (coverage-totals r) (cons 3 4))
(check "percent" (percent 2 3) 67)
(check "percent empty" (percent 0 0) 100)

;;; cobertura
(define xml
  (string-append "<?xml version=\"1.0\" ?>\n<coverage line-rate=\"0.5\">\n<sources>\n<source>/proj/src</source>\n</sources>\n"
                 "<packages><package name=\"pkg\"><classes>\n"
                 "<class name=\"mod.py\" filename=\"pkg/mod.py\" line-rate=\"0.5\">\n<methods/>\n<lines>\n"
                 "<line number=\"1\" hits=\"1\"/>\n<line number=\"2\" hits=\"0\"/>\n"
                 "<line number=\"3\" hits=\"2\" branch=\"true\" condition-coverage=\"50% (1/2)\"/>\n"
                 "<line number=\"4\" hits=\"2\" branch=\"true\" condition-coverage=\"100% (2/2)\"/>\n"
                 "</lines>\n</class>\n"
                 "<class name=\"other.py\" filename=\"other.py\"><lines><line number=\"7\" hits=\"0\"/></lines></class>\n"
                 "</classes></package></packages></coverage>\n"))
(define x (parse-cobertura xml))
(check "xml files" (sort (hash-keys->list x) string<?) '("/proj/src/other.py" "/proj/src/pkg/mod.py"))
(define m (hash-ref x "/proj/src/pkg/mod.py"))
(check "xml covered" (hash-ref m 1) 'covered)
(check "xml uncovered" (hash-ref m 2) 'uncovered)
(check "xml partial" (hash-ref m 3) 'partial)
(check "xml full branches" (hash-ref m 4) 'covered)
(check "xml second class" (hash-ref (hash-ref x "/proj/src/other.py") 7) 'uncovered)
(check "xml without source" (hash-keys->list (parse-cobertura "<class filename=\"a.rs\"><line number=\"1\" hits=\"1\"/></class>")) '("a.rs"))

;;; go
(define gop
  (string-append "mode: set\n"
                 "example.com/app/pkg/f.go:3.20,4.12 2 1\n"
                 "example.com/app/pkg/f.go:4.12,6.3 1 0\n"
                 "example.com/app/pkg/f.go:8.14,9.3 1 1\n"
                 "example.com/app/pkg/f.go:12.2,12.30 1 0\n"))
(define g (parse-go-profile gop "example.com/app"))
(check "go key strips module" (hash-keys->list g) '("pkg/f.go"))
(define gl (hash-ref g "pkg/f.go"))
(check "go function start" (hash-ref gl 3) 'covered)
(check "go `if x {` belongs to the condition" (hash-ref gl 4) 'covered)
(check "go uncovered body" (hash-ref gl 5) 'uncovered)
(check "go uncovered body end" (hash-ref gl 6) 'uncovered)
(check "go second block" (hash-ref gl 8) 'covered)
(check "go single line miss" (hash-ref gl 12) 'uncovered)
(check "go no module" (hash-keys->list (parse-go-profile gop #f)) '("example.com/app/pkg/f.go"))
(check "go.mod" (go-module-name "// c\nmodule example.com/app\n\ngo 1.22\n") "example.com/app")

;;; dispatch
(check "sniff lcov" (sniff-format "TN:\nSF:a\n") 'lcov)
(check "sniff xml" (sniff-format "\n<?xml?>") 'cobertura)
(check "sniff go" (sniff-format "mode: atomic\n") 'go)
(check "sniff none" (sniff-format "hello") #f)
(check "parse-report none" (parse-report "hello" #f) #f)

;;; lookup
(define rep (hash "src/a.ts" (hash 1 'covered) "/abs/b.dart" (hash 1 'covered) "pkg/f.go" (hash 1 'covered)))
(check "find rooted" (find-file-coverage rep "/proj/src/a.ts" "/proj") "src/a.ts")
(check "find absolute" (find-file-coverage rep "/abs/b.dart" "/proj") "/abs/b.dart")
(check "find trailing" (find-file-coverage rep "/elsewhere/pkg/f.go" "/proj") "pkg/f.go")
(check "find none" (find-file-coverage rep "/proj/src/zzz.ts" "/proj") #f)
(check "ranges" (status-ranges (hash 1 'uncovered 2 'uncovered 3 'uncovered 5 'uncovered 7 'covered 9 'uncovered) 'uncovered) "1-3, 5, 9")
(check "ranges none" (status-ranges (hash 1 'covered) 'uncovered) "")
(define (ccmd kind . kv)
  (let loop ([h (hash 'kind kind 'root "/p" 'package-json #f 'pubspec #f 'python '("python" "-m" "pytest") 'has-tool? (lambda (t) #f))] [kv kv])
    (if (null? kv) (coverage-command h) (loop (hash-insert h (car kv) (cadr kv)) (cddr kv)))))
(check "kind rust" (project-kind (lambda (f) (member f '("Cargo.toml" "package.json")))) 'rust)
(check "kind python" (project-kind (lambda (f) (equal? f "pytest.ini"))) 'python)
(check "kind none" (project-kind (lambda (f) #f)) #f)
(check "cov rust llvm-cov" (hash-ref (ccmd 'rust 'has-tool? (lambda (t) (equal? t "cargo-llvm-cov"))) 'report) "/p/target/llvm-cov/lcov.info")
(check "cov rust tarpaulin" (car (cdr (hash-ref (ccmd 'rust 'has-tool? (lambda (t) (equal? t "cargo-tarpaulin"))) 'argv))) "tarpaulin")
(check "cov rust none" (hash-contains? (ccmd 'rust) 'error) #t)
(check "cov go" (hash-ref (ccmd 'go) 'argv) '("go" "test" "-coverprofile=cover.out" "./..."))
(check "cov vitest" (list-ref (hash-ref (ccmd 'js 'package-json "{\"devDependencies\":{\"vitest\":\"1\"}}") 'argv) 1) "vitest")
(check "cov jest" (list-ref (hash-ref (ccmd 'js 'package-json "{}") 'argv) 1) "jest")
(check "cov pytest" (hash-ref (ccmd 'python) 'report) "/p/coverage.xml")
(check "cov flutter" (hash-ref (ccmd 'dart 'pubspec "dependencies:\n  flutter:\n    sdk: flutter\n") 'argv) '("flutter" "test" "--coverage"))
(check "cov dart" (hash-ref (ccmd 'dart 'pubspec "name: x\n") 'argv) '("dart" "run" "coverage:test_with_coverage"))
(define lr (hash 1 'covered 2 'uncovered 3 'uncovered 4 'partial 5 'uncovered 7 'uncovered 9 'covered))
(check "line-ranges" (line-ranges lr '(uncovered partial)) '((uncovered 2 3) (partial 4 4) (uncovered 5 5) (uncovered 7 7)))
(check "line-ranges none" (line-ranges (hash 1 'covered) '(uncovered)) '())
(define rr (line-ranges lr '(uncovered partial)))
(check "next range" (next-range-start rr 3 1) 4)
(check "next range wraps" (next-range-start rr 7 1) 2)
(check "prev range" (next-range-start rr 5 -1) 4)
(check "prev range wraps" (next-range-start rr 2 -1) 7)
(check "next none" (next-range-start '() 1 1) #f)
(check "join-path" (join-path "/a/" "b") "/a/b")

(if (= failures 0)
    (displayln "all passed")
    (begin
      (displayln failures " failed")
      (error! "tests failed")))
