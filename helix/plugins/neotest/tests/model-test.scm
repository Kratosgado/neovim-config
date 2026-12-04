;; Headless tests for model.scm. Run: plugins/neotest/tests/run.sh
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

(define (read-file path)
  (let* ([p (open-input-file path)] [s (read-port-to-string p)]) s))
(define (field r k) (hash-ref r k))
(define (by-name results name)
  (let loop ([rs results]) (cond [(null? rs) #f] [(equal? (field (car rs) 'name) name) (car rs)] [else (loop (cdr rs))])))

;;; languages
(check "lang ts" (test-lang "/p/a.test.ts") 'js)
(check "lang py" (test-lang "/p/a.py") 'python)
(check "lang go" (test-lang "/p/a_test.go") 'go)
(check "lang rs" (test-lang "/p/lib.rs") 'rust)
(check "lang dart" (test-lang "/p/a_test.dart") 'dart)
(check "lang none" (test-lang "/p/README.md") #f)
(check "lang no ext" (test-lang "/p/Makefile") #f)
(check "vitest" (js-runner "{\"devDependencies\":{\"vitest\":\"^1\"}}") 'vitest)
(check "jest default" (js-runner "{\"devDependencies\":{\"jest\":\"^29\"}}") 'jest)
(check "flutter" (dart-runner "dependencies:\n  flutter:\n    sdk: flutter\n") 'flutter)
(check "dart" (dart-runner "name: x\nenvironment:\n  sdk: ^3.0.0\n") 'dart)
(check "regex-escape" (regex-escape "adds (1+1) [x]") "adds \\(1\\+1\\) \\[x\\]")

;;; finding tests
(define (names-of n) (and n (hash-ref n 'names)))
(define js '("import x from 'y';" "describe('math', () => {" "  it('adds (two) numbers', () => {" "    expect(1).toBe(1);" "  });" "" "  test.skip(\"subtracts\", () => {" "  });" "});" "it('top', () => {});"))
(define jt (parse-tests 'js js))
(check "js tree" (map (lambda (n) (hash-ref n 'name)) jt) '("math" "top"))
(check "js children" (map (lambda (n) (hash-ref n 'name)) (hash-ref (car jt) 'children)) '("adds (two) numbers" "subtracts"))
(check "js ranges" (map (lambda (n) (list (hash-ref n 'line) (hash-ref n 'end))) (tree-nodes jt)) '((1 8) (2 4) (6 7) (9 9)))
(check "js nearest inside test" (names-of (find-nearest 'js js 3)) '("math" "adds (two) numbers"))
(check "js nearest between tests is the group" (names-of (find-nearest 'js js 5)) '("math"))
(check "js one-line test" (names-of (find-nearest 'js js 9)) '("top"))
(check "js none" (find-nearest 'js js 0) #f)
(check "js escaped quote" (hash-ref (find-nearest 'js '("it('it\\'s', () => {})") 0) 'name) "it's")
(check "js empty describe pruned" (parse-tests 'js '("describe('x', () => {" "});")) '())

(define py '("import pytest" "" "def test_top():" "    pass" "" "class TestK:" "    def helper(self):" "        pass" "" "    def test_bad(self):" "        assert 1" "" "    class TestInner:" "        async def test_deep(self):" "            pass" "" "class Helper:" "    pass"))
(check "py top" (names-of (find-nearest 'python py 3)) '("test_top"))
(check "py class method" (names-of (find-nearest 'python py 10)) '("TestK" "test_bad"))
(check "py nested class" (names-of (find-nearest 'python py 14)) '("TestK" "TestInner" "test_deep"))
(check "py on class line" (hash-ref (find-nearest 'python py 5) 'kind) 'group)
(check "py class without tests pruned" (map (lambda (n) (hash-ref n 'name)) (parse-tests 'python py)) '("test_top" "TestK"))

(define go '("package t" "" "func helper() {}" "" "func TestAdd(t *testing.T) {" "\tx := 1" "\tt.Run(\"with space\", func(t *testing.T) {" "\t})" "}" "" "func BenchmarkX(b *testing.B) {}"))
(check "go nearest" (names-of (find-nearest 'go go 5)) '("TestAdd"))
(check "go subtest" (names-of (find-nearest 'go go 7)) '("TestAdd" "with space"))
(check "go names" (file-test-names 'go go) '("TestAdd" "BenchmarkX"))
(check "go none" (find-nearest 'go go 2) #f)

(define rs '("fn add() {}" "" "#[cfg(test)]" "mod tests {" "    #[test]" "    fn adds() {" "        assert!(true);" "    }" "" "    fn helper() {}" "" "    #[tokio::test]" "    // note" "    async fn io() {}" "}"))
(check "rust nearest" (names-of (find-nearest 'rust rs 6)) '("tests" "adds"))
(check "rust helper is in the mod" (names-of (find-nearest 'rust rs 9)) '("tests"))
(check "rust tokio" (names-of (find-nearest 'rust rs 13)) '("tests" "io"))

(define dt '("void main() {" "  group('math', () {" "    testWidgets('renders', (tester) async {" "      expect(1, 1);" "    });" "  });" "}"))
(check "dart nearest" (names-of (find-nearest 'dart dt 3)) '("math" "renders"))
(check "dart group" (hash-ref (find-nearest 'dart dt 1) 'kind) 'group)

;;; keys
(define (info runner rel) (hash 'runner runner 'root "/p" 'rel rel 'path (string-append "/p/" rel) 'dir "/p/pkg"))
(define (n names kind) (hash 'names names 'kind kind))
(check "key js" (node-key (info 'jest "a.test.ts") (n '("math" "adds") 'test)) "/p/a.test.ts\tmath adds")
(check "key pytest" (node-key (info 'pytest "t/test_a.py") (n '("TestK" "test_b") 'test)) "/p/t/test_a.py\tTestK::test_b")
(check "key go" (node-key (info 'go "pkg/a_test.go") (n '("TestA" "with space") 'test)) "/p/pkg\tTestA/with_space")
(check "key cargo lib" (node-key (info 'cargo "src/lib.rs") (n '("tests" "adds") 'test)) "/p\ttests::adds")
(check "key cargo module" (node-key (info 'cargo "src/foo/bar.rs") (n '("tests" "adds") 'test)) "/p\tfoo::bar::tests::adds")
(check "key cargo integration" (node-key (info 'cargo "tests/api.rs") (n '("adds") 'test)) "/p#api\tadds")
(define (r name file . kv) (let loop ([h (hash 'name name 'file file 'status 'pass 'line #f 'message "")] [kv kv]) (if (null? kv) h (loop (hash-insert h (car kv) (cadr kv)) (cddr kv)))))
(check "rkey jest" (result-key 'jest (r "math adds" "/p/a.test.ts") "/p") "/p/a.test.ts\tmath adds")
(check "rkey pytest" (result-key 'pytest (r "t/test_a.py::TestK::test_b" #f) "/p") "/p/t/test_a.py\tTestK::test_b")
(check "rkey go" (result-key 'go (r "TestA/with_space" #f) "/p/pkg") "/p/pkg\tTestA/with_space")
(check "rkey go dir" (result-key 'go (r "TestA" #f 'dir "/p/other") "/p") "/p/other\tTestA")
(check "rkey cargo integration" (result-key 'cargo (r "adds" #f 'binary "api") "/p") "/p#api\tadds")
(check "rkey cargo lib" (result-key 'cargo (r "tests::adds" #f 'binary #f) "/p") "/p\ttests::adds")

;;; commands
(define (ctx runner rel . extra)
  (let loop ([h (hash 'runner runner 'root "/p" 'rel rel 'path (string-append "/p/" rel) 'dir "/p/pkg" 'names '() 'json "/tmp/j.json" 'python '("python" "-m" "pytest"))] [e extra])
    (if (null? e) h (loop (hash-insert h (car e) (cadr e)) (cddr e)))))
(define (argv scope c) (let ([s (build-spec scope c)]) (and s (hash-ref s 'argv))))
(define near (n '("math" "adds (x)") 'test))

(check "jest nearest" (argv 'nearest (ctx 'jest "src/a.test.ts" 'node near))
       '("npx" "jest" "src/a.test.ts" "-t" "^math adds \\(x\\)$" "--json" "--outputFile=/tmp/j.json" "--testLocationInResults" "--colors"))
(check "jest group" (list-ref (argv 'nearest (ctx 'jest "a.ts" 'node (n '("math") 'group))) 4) "^math( |$)")
(check "jest all" (argv 'all (ctx 'jest "src/a.test.ts")) '("npx" "jest" "--json" "--outputFile=/tmp/j.json" "--testLocationInResults" "--colors"))
(check "jest nearest without test" (argv 'nearest (ctx 'jest "a.ts" 'node #f)) #f)
(check "vitest file" (argv 'file (ctx 'vitest "a.test.ts"))
       '("npx" "vitest" "run" "a.test.ts" "--reporter=default" "--reporter=json" "--outputFile.json=/tmp/j.json"))
(check "pytest nearest" (argv 'nearest (ctx 'pytest "t/test_a.py" 'node (n '("TestK" "test_b") 'test)))
       '("python" "-m" "pytest" "-rA" "-q" "--tb=short" "--no-header" "-p" "no:cacheprovider" "--color=yes" "t/test_a.py::TestK::test_b"))
(check "go nearest" (argv 'nearest (ctx 'go "pkg/a_test.go" 'node (n '("TestAdd") 'test)))
       '("go" "test" "-json" "-count=1" "-run" "^TestAdd$" "."))
(check "go subtest" (list-ref (argv 'nearest (ctx 'go "pkg/a_test.go" 'node (n '("TestAdd" "with space") 'test))) 5) "^TestAdd$/^with_space$")
(check "go nearest dir" (hash-ref (build-spec 'nearest (ctx 'go "pkg/a_test.go" 'node (n '("TestAdd") 'test))) 'dir) "/p/pkg")
(check "go file" (argv 'file (ctx 'go "pkg/a_test.go" 'names '("TestA" "TestB"))) '("go" "test" "-json" "-count=1" "-run" "^(TestA|TestB)$" "."))
(check "go all" (argv 'all (ctx 'go "pkg/a_test.go")) '("go" "test" "-json" "-count=1" "./..."))
(check "cargo nearest" (argv 'nearest (ctx 'cargo "src/lib.rs" 'node (n '("tests" "adds") 'test)))
       '("cargo" "test" "--no-fail-fast" "--color" "always" "--" "--color" "always" "--exact" "tests::adds"))
(check "cargo group" (argv 'nearest (ctx 'cargo "src/lib.rs" 'node (n '("tests") 'group))) '("cargo" "test" "--no-fail-fast" "--color" "always" "tests::" "--" "--color" "always"))
(check "cargo nearest integration" (argv 'nearest (ctx 'cargo "tests/api.rs" 'node (n '("adds") 'test)))
       '("cargo" "test" "--no-fail-fast" "--color" "always" "--test" "api" "--" "--color" "always" "--exact" "adds"))
(check "cargo file src" (argv 'file (ctx 'cargo "src/foo/bar.rs")) '("cargo" "test" "--no-fail-fast" "--color" "always" "foo::bar" "--" "--color" "always"))
(check "cargo file lib" (argv 'file (ctx 'cargo "src/lib.rs")) '("cargo" "test" "--no-fail-fast" "--color" "always" "--" "--color" "always"))
(check "cargo file integration" (argv 'file (ctx 'cargo "tests/api.rs")) '("cargo" "test" "--no-fail-fast" "--color" "always" "--test" "api" "--" "--color" "always"))
(check "flutter nearest" (argv 'nearest (ctx 'flutter "test/a_test.dart" 'node (n '("math" "renders") 'test)))
       '("flutter" "test" "--reporter" "json" "test/a_test.dart" "--plain-name" "math renders"))
(check "dart file" (argv 'file (ctx 'dart "test/a_test.dart")) '("dart" "test" "-r" "json" "test/a_test.dart"))

;;; go output
(define go-out (parse-output 'go (read-file "fixtures/go.json") #f "/p/pkg" 1))
(define gr (hash-ref go-out 'results))
(check "go count" (count-results gr) '(1 2 1))
(check "go pass" (field (by-name gr "TestAdd") 'status) 'pass)
(check "go subtest fail" (field (by-name gr "TestFail/sub") 'status) 'fail)
(check "go location" (field (by-name gr "TestFail/sub") 'line) 13)
(check "go location file" (field (by-name gr "TestFail/sub") 'file) "/p/pkg/a_test.go")
(check "go message" (field (by-name gr "TestFail/sub") 'message) "a_test.go:13: wanted 4 got 3")
(check "go skip" (field (by-name gr "TestSkip") 'status) 'skip)
(check "go package" (hash-ref (by-name gr "TestAdd") 'package) "example.com/t")
(check "go log has output" (string-contains? (hash-ref go-out 'log) "--- FAIL: TestFail/sub") #t)
(define go-build (parse-output 'go "{\"Action\":\"output\",\"Package\":\"x/y\",\"Output\":\"a.go:3:1: syntax error\\n\"}\n{\"Action\":\"fail\",\"Package\":\"x/y\"}\n" #f "/p" 1))
(check "go build failure" (map (lambda (r) (field r 'status)) (hash-ref go-build 'results)) '(fail))
(check "go build message" (field (car (hash-ref go-build 'results)) 'message) "a.go:3:1: syntax error")

;;; cargo output
(define cr (hash-ref (parse-output 'cargo (read-file "fixtures/cargo.txt") #f "/p" 101) 'results))
(check "cargo count" (count-results cr) '(1 1 1))
(check "cargo fail location" (field (by-name cr "tests::fails") 'line) 14)
(check "cargo fail file" (field (by-name cr "tests::fails") 'file) "/p/src/lib.rs")
(check "cargo fail message" (string-contains? (field (by-name cr "tests::fails") 'message) "math is hard") #t)
(check "cargo ignored" (field (by-name cr "tests::ignored") 'status) 'skip)
(check "cargo binary" (hash-try-get (by-name cr "tests::adds") 'binary) #f)
(check "cargo integration binary"
       (hash-ref (car (hash-ref (parse-output 'cargo "     Running tests/api.rs (target/debug/deps/api-1)\n\nrunning 1 test\ntest adds ... ok\n" #f "/p" 0) 'results)) 'binary)
       "api")
(check "cargo build error" (field (car (hash-ref (parse-output 'cargo "error[E0425]: cannot find value\n" #f "/p" 101) 'results)) 'status) 'fail)

;;; pytest output
(define pt (hash-ref (parse-output 'pytest (read-file "fixtures/pytest.txt") #f "/p" 1) 'results))
(check "pytest count" (count-results pt) '(1 1 1))
(check "pytest fail line" (field (by-name pt "test_a.py::TestK::test_bad") 'line) 9)
(check "pytest fail file" (field (by-name pt "test_a.py::TestK::test_bad") 'file) "/p/test_a.py")
(check "pytest message" (string-contains? (field (by-name pt "test_a.py::TestK::test_bad") 'message) "assert 3 == 4") #t)
(check "pytest pass" (field (by-name pt "test_a.py::test_ok") 'status) 'pass)

;;; jest output
(define jest-json
  (string-append "{\"testResults\":[{\"name\":\"/p/a.test.ts\",\"status\":\"failed\",\"assertionResults\":["
                 "{\"fullName\":\"math adds\",\"title\":\"adds\",\"status\":\"passed\",\"failureMessages\":[],\"location\":{\"line\":3,\"column\":3}},"
                 "{\"fullName\":\"math breaks\",\"title\":\"breaks\",\"status\":\"failed\",\"failureMessages\":[\"Error: expected 1\",\"at x\"],\"location\":{\"line\":8,\"column\":3}},"
                 "{\"fullName\":\"math later\",\"title\":\"later\",\"status\":\"pending\",\"failureMessages\":[],\"location\":null}]},"
                 "{\"name\":\"/p/b.test.ts\",\"status\":\"failed\",\"message\":\"Cannot find module\",\"assertionResults\":[]}]}"))
(define jr (hash-ref (parse-output 'jest "log" jest-json "/p" 1) 'results))
(check "jest count" (count-results jr) '(1 2 1))
(check "jest line" (field (by-name jr "math breaks") 'line) 8)
(check "jest message" (field (by-name jr "math breaks") 'message) "Error: expected 1\nat x")
(check "jest suite failure" (field (by-name jr "/p/b.test.ts") 'message) "Cannot find module")
(check "jest no json, nonzero exit" (map (lambda (r) (field r 'status)) (hash-ref (parse-output 'jest "boom" #f "/p" 1) 'results)) '(fail))

;;; dart output
(define dart-out
  (string-append
   "{\"type\":\"start\",\"time\":0}\n"
   "{\"test\":{\"id\":1,\"name\":\"loading test/a_test.dart\",\"url\":null,\"line\":null},\"type\":\"testStart\",\"time\":1}\n"
   "{\"testID\":1,\"result\":\"success\",\"skipped\":false,\"hidden\":true,\"type\":\"testDone\",\"time\":2}\n"
   "{\"test\":{\"id\":3,\"name\":\"math adds\",\"url\":\"file:///p/test/a_test.dart\",\"line\":5,\"column\":3},\"type\":\"testStart\",\"time\":3}\n"
   "{\"testID\":3,\"result\":\"success\",\"skipped\":false,\"hidden\":false,\"type\":\"testDone\",\"time\":4}\n"
   "{\"test\":{\"id\":4,\"name\":\"math breaks\",\"url\":\"file:///p/test/a_test.dart\",\"line\":9,\"column\":3},\"type\":\"testStart\",\"time\":5}\n"
   "{\"testID\":4,\"error\":\"Expected: <4>\\n  Actual: <3>\\n\",\"stackTrace\":\"a_test.dart 10:5\",\"isFailure\":true,\"type\":\"error\",\"time\":6}\n"
   "{\"testID\":4,\"result\":\"failure\",\"skipped\":false,\"hidden\":false,\"type\":\"testDone\",\"time\":7}\n"
   "{\"test\":{\"id\":5,\"name\":\"math later\",\"url\":null,\"line\":null},\"type\":\"testStart\",\"time\":8}\n"
   "{\"testID\":5,\"result\":\"success\",\"skipped\":true,\"hidden\":false,\"type\":\"testDone\",\"time\":9}\n"
   "{\"success\":false,\"type\":\"done\",\"time\":10}\n"))
(define dr (hash-ref (parse-output 'dart dart-out #f "/p" 1) 'results))
(check "dart hides loading tests" (map (lambda (r) (field r 'name)) dr) '("math adds" "math breaks" "math later"))
(check "dart count" (count-results dr) '(1 1 1))
(check "dart location" (field (by-name dr "math breaks") 'line) 9)
(check "dart file" (field (by-name dr "math breaks") 'file) "/p/test/a_test.dart")
(check "dart message" (string-contains? (field (by-name dr "math breaks") 'message) "Expected: <4>") #t)

;;; ansi
(require "../ansi.scm")
(define E (string (integer->char 27)))
(check "strip" (strip-ansi (string-append "test x ... " E "[32mok" E "[0m")) "test x ... ok")
(check "strip shift-in" (strip-ansi (string-append "ok" E "[m" (string (integer->char 15)) " x")) "ok x")
(check "strip osc" (strip-ansi (string-append E "]8;;http://x" (string (integer->char 7)) "link")) "link")
(define segs (ansi-segments (string-append "a" E "[1;31mbad" E "[0m z") ansi-plain))
(check "segments text" (map car (car segs)) '("a" "bad" " z"))
(check "segments color" (hash-ref (cdr (cadr (car segs))) 'fg) '(idx 1))
(check "segments bold" (hash-ref (cdr (cadr (car segs))) 'bold) #t)
(check "segments reset" (hash-ref (cdr (caddr (car segs))) 'fg) #f)
(check "segments 256 and rgb" (hash-ref (cdr (ansi-segments (string-append E "[38;5;208mx") ansi-plain)) 'fg) '(idx 208))
(check "segments rgb" (hash-ref (cdr (ansi-segments (string-append E "[38;2;1;2;3mx") ansi-plain)) 'fg) '(rgb 1 2 3))
(check "segments carry over" (hash-ref (cdr (car (car (ansi-segments "next" (cdr segs))))) 'fg) #f)
(check "colored cargo parses" (count-results (hash-ref (parse-output 'cargo (string-append "test a ... " E "[32mok" E "[0m\ntest b ... " E "[31mFAILED" E "[0m\n") #f "/p" 101) 'results)) '(1 1 0))
(check "raw log kept" (string-contains? (hash-ref (parse-output 'cargo (string-append "test a ... " E "[32mok" E "[0m\n") #f "/p" 0) 'log) E) #t)
(check "summary" (summary-line (list (hash 'status 'pass) (hash 'status 'fail) (hash 'status 'pass))) "2 passed, 1 failed")

(if (= failures 0)
    (displayln "all passed")
    (begin
      (displayln failures " failed")
      (error! "tests failed")))
