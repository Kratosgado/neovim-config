;; neotest model: finding tests, building commands, parsing runner output. No editor access, so it
;; runs headless (see tests/run.sh).
;;
;; Languages: JavaScript/TypeScript (jest, vitest), Python (pytest), Go, Rust (cargo), Dart and
;; Flutter. A parsed result is a hash: 'name 'status ('pass 'fail 'skip) 'file 'line 'message.

(require "json.scm")
(require "ansi.scm")

(provide declaration nest body-end
         test-lang
         js-runner
         dart-runner
         find-nearest
         parse-tests
         tree-nodes
         node-at-line
         node-key
         node-scope
         result-key
         file-test-names
         rust-integration-test
         build-spec
         parse-output
         count-results
         summary-line
         regex-escape
         trim-end-newlines)

;;; --- helpers -----------------------------------------------------------------------------

(define (strip-cr s)
  (let ([n (string-length s)])
    (if (and (> n 0) (equal? (string-ref s (- n 1)) #\return)) (substring s 0 (- n 1)) s)))

(define (text-lines text) (map strip-cr (split-many text "\n")))

(define (trim-end-newlines s)
  (let loop ([n (string-length s)])
    (if (and (> n 0) (member (string-ref s (- n 1)) '(#\newline #\return #\space)))
        (loop (- n 1))
        (substring s 0 n))))

(define (int s)
  (let ([n (and (string? s) (string->number (trim s)))])
    (and n (exact? n) n)))

(define (join-path a b)
  (cond [(equal? a "") b] [(starts-with? b "/") b] [(ends-with? a "/") (string-append a b)] [else (string-append a "/" b)]))

(define (find-sub s sub)
  (let ([n (string-length s)] [m (string-length sub)])
    (let loop ([i 0])
      (cond [(> (+ i m) n) #f]
            [(equal? (substring s i (+ i m)) sub) i]
            [else (loop (+ i 1))]))))

(define (after-sub s sub)
  (let ([i (find-sub s sub)]) (and i (substring s (+ i (string-length sub)) (string-length s)))))

(define (ident-char? c)
  (let ([n (char->integer c)])
    (or (and (>= n 97) (<= n 122)) (and (>= n 65) (<= n 90)) (and (>= n 48) (<= n 57)) (= n 95))))

;; The leading identifier of `s`.
(define (take-ident s)
  (let loop ([i 0])
    (if (and (< i (string-length s)) (ident-char? (string-ref s i))) (loop (+ i 1)) (substring s 0 i))))

(define (indent-of s)
  (let loop ([i 0])
    (if (and (< i (string-length s)) (member (string-ref s i) '(#\space #\tab))) (loop (+ i 1)) i)))

(define (any pred xs) (cond [(null? xs) #f] [(pred (car xs)) #t] [else (any pred (cdr xs))]))

(define (last-of xs) (if (null? (cdr xs)) (car xs) (last-of (cdr xs))))

(define (string-join-with xs sep) (string-join xs sep))

;; Escape regex metacharacters, for jest/vitest `-t`.
(define (regex-escape s)
  (list->string
   (let loop ([cs (string->list s)] [acc '()])
     (cond
       [(null? cs) (reverse acc)]
       [(member (car cs) (string->list "\\^$.*+?()[]{}|/")) (loop (cdr cs) (cons (car cs) (cons #\\ acc)))]
       [else (loop (cdr cs) (cons (car cs) acc))]))))

;; The quoted string at the start of `s` (', " or `), or #f.
(define (read-quoted s)
  (and (> (string-length s) 1)
       (member (string-ref s 0) '(#\' #\" #\`))
       (let ([q (string-ref s 0)])
         (let loop ([i 1] [acc '()])
           (cond
             [(>= i (string-length s)) #f]
             [(equal? (string-ref s i) #\\)
              (if (< (+ i 1) (string-length s)) (loop (+ i 2) (cons (string-ref s (+ i 1)) acc)) #f)]
             [(equal? (string-ref s i) q) (list->string (reverse acc))]
             [else (loop (+ i 1) (cons (string-ref s i) acc))])))))

;; (cons kind title) when `line` starts with one of `prefixes` ((prefix . kind) ...) and a quoted title.
(define (call-title line prefixes)
  (let ([t (trim-start line)])
    (let loop ([ps prefixes])
      (cond
        [(null? ps) #f]
        [(starts-with? t (car (car ps)))
         (let ([title (read-quoted (trim-start (substring t (string-length (car (car ps))) (string-length t))))])
           (if title (cons (cdr (car ps)) title) (loop (cdr ps))))]
        [else (loop (cdr ps))]))))

;;; --- languages ---------------------------------------------------------------------------

(define (extension path)
  (let ([parts (split-many path ".")])
    (if (< (length parts) 2) #f (string-downcase (last-of parts)))))

;; 'js, 'python, 'go, 'rust, 'dart, or #f.
(define (test-lang path)
  (let ([ext (extension path)])
    (cond
      [(not ext) #f]
      [(member ext '("ts" "tsx" "js" "jsx" "mjs" "cjs" "mts" "cts")) 'js]
      [(equal? ext "py") 'python]
      [(equal? ext "go") 'go]
      [(equal? ext "rs") 'rust]
      [(equal? ext "dart") 'dart]
      [else #f])))

;; 'vitest when package.json mentions it, else 'jest.
(define (js-runner package-json)
  (if (and package-json (string-contains? package-json "\"vitest\"")) 'vitest 'jest))

;; 'flutter when pubspec.yaml depends on the flutter sdk, else 'dart.
(define (dart-runner pubspec)
  (if (and pubspec (or (string-contains? pubspec "sdk: flutter") (string-contains? pubspec "flutter:"))) 'flutter 'dart))

;;; --- finding tests -----------------------------------------------------------------------

;; A file's tests form a tree of nodes. A node is a hash:
;;   'kind   'group (describe, group, test class, rust mod) or 'test
;;   'name   its title or function name
;;   'names  the names from the outermost group down to this node
;;   'line   0-based line of the declaration
;;   'end    0-based last line of its body
;;   'children  list of nodes
;; Helix gives plugins no syntax tree, so declarations are found line by line and nested by
;; indentation, which holds for formatted code.

(define js-prefixes
  '(("it(" . test) ("test(" . test) ("it.only(" . test) ("test.only(" . test) ("it.skip(" . test)
    ("test.skip(" . test) ("it.todo(" . test) ("test.todo(" . test) ("it.concurrent(" . test)
    ("test.concurrent(" . test) ("it.failing(" . test) ("describe(" . group) ("describe.only(" . group)
    ("describe.skip(" . group) ("describe.concurrent(" . group) ("suite(" . group)))

(define dart-prefixes
  '(("test(" . test) ("testWidgets(" . test) ("group(" . group) ("testGoldens(" . test) ("blocTest(" . test)))

(define (go-test-name line)
  (and (starts-with? line "func ")
       (let ([name (take-ident (substring line 5 (string-length line)))])
         (and (or (starts-with? name "Test") (starts-with? name "Benchmark") (starts-with? name "Fuzz") (starts-with? name "Example"))
              name))))

;; `t.Run("name", ...)` -> "name"
(define (go-subtest-name line)
  (let ([rest (after-sub line ".Run(")])
    (and rest (read-quoted (trim-start rest)))))

(define (rust-fn-name line)
  (let* ([t (trim-start line)]
         [t (if (starts-with? t "pub(crate) ") (substring t 11 (string-length t)) t)]
         [t (if (starts-with? t "pub ") (substring t 4 (string-length t)) t)]
         [t (if (starts-with? t "async ") (substring t 6 (string-length t)) t)])
    (and (starts-with? t "fn ")
         (let ([n (take-ident (substring t 3 (string-length t)))]) (and (> (string-length n) 0) n)))))

(define (rust-mod-name line)
  (let* ([t (trim-start line)]
         [t (if (starts-with? t "pub ") (substring t 4 (string-length t)) t)])
    (and (starts-with? t "mod ")
         (string-contains? t "{")
         (let ([n (take-ident (substring t 4 (string-length t)))]) (and (> (string-length n) 0) n)))))

;; Is the function at line `i` preceded by a test attribute (#[test], #[tokio::test], ...)?
(define (rust-test-attr? lines i)
  (let loop ([j (- i 1)])
    (and (>= j 0)
         (let ([t (trim (vector-ref lines j))])
           (cond
             [(starts-with? t "#[") (or (string-contains? t "test") (loop (- j 1)))]
             [(or (starts-with? t "//") (equal? t "")) (loop (- j 1))]
             [else #f])))))

(define (python-test-def line)
  (let* ([t (trim-start line)]
         [rest (cond [(starts-with? t "def ") (substring t 4 (string-length t))]
                     [(starts-with? t "async def ") (substring t 10 (string-length t))]
                     [else #f])])
    (and rest (let ([n (take-ident rest)]) (and (starts-with? n "test") n)))))

(define (python-class line)
  (let ([t (trim-start line)])
    (and (starts-with? t "class ") (let ([n (take-ident (substring t 6 (string-length t)))]) (and (> (string-length n) 0) n)))))

;; (kind . name) declared on line `i`, or #f.
(define (declaration lang lines i)
  (let ([l (vector-ref lines i)])
    (cond
      [(equal? lang 'js) (call-title l js-prefixes)]
      [(equal? lang 'dart) (call-title l dart-prefixes)]
      [(equal? lang 'go)
       (cond [(go-test-name l) => (lambda (n) (cons 'test n))]
             [(go-subtest-name l) => (lambda (n) (cons 'test n))]
             [else #f])]
      [(equal? lang 'rust)
       (cond [(rust-mod-name l) => (lambda (n) (cons 'group n))]
             [(and (rust-fn-name l) (rust-test-attr? lines i)) (cons 'test (rust-fn-name l))]
             [else #f])]
      [(equal? lang 'python)
       (cond [(python-test-def l) => (lambda (n) (cons 'test n))]
             [(python-class l) => (lambda (n) (cons 'group n))]
             [else #f])]
      [else #f])))

(define (blank? s) (equal? (trim s) ""))

(define (closer? s)
  (let ([t (trim-start s)])
    (and (> (string-length t) 0) (member (string-ref t 0) '(#\} #\) #\])))))

;; Last line of the body that starts at line `i` with indent `d`.
(define (body-end lines i d)
  (let ([n (vector-length lines)])
    (let loop ([j (+ i 1)])
      (cond
        [(>= j n) (- n 1)]
        [(blank? (vector-ref lines j)) (loop (+ j 1))]
        [(<= (indent-of (vector-ref lines j)) d)
         (if (closer? (vector-ref lines j))
             j
             ;; back over blank lines
             (let back ([k (- j 1)]) (if (and (> k i) (blank? (vector-ref lines k))) (back (- k 1)) k)))]
        [else (loop (+ j 1))]))))

(define (has-test? node)
  (or (equal? (hash-ref node 'kind) 'test) (any has-test? (hash-ref node 'children))))

;; Nodes under `parent-names` from flat declarations ((line indent kind name end) ...), in order.
(define (nest decls parent-names)
  (let loop ([ds decls] [acc '()])
    (if (null? ds)
        (reverse acc)
        (let* ([d (car ds)]
               [line (list-ref d 0)]
               [end (list-ref d 4)]
               [inside (let take ([xs (cdr ds)] [in '()])
                         (if (and (pair? xs) (<= (list-ref (car xs) 0) end)) (take (cdr xs) (cons (car xs) in)) (reverse in)))]
               [rest (list-tail (cdr ds) (length inside))]
               [names (append parent-names (list (list-ref d 3)))]
               [node (hash 'kind (list-ref d 2) 'name (list-ref d 3) 'names names 'line line 'end end
                           'children (nest inside names))])
          (loop rest (if (has-test? node) (cons node acc) acc))))))

;; The test tree of a file: a list of top-level nodes.
(define (parse-tests lang text-lines-list)
  (let* ([lines (list->vector text-lines-list)]
         [decls (let loop ([i 0] [acc '()])
                  (if (>= i (vector-length lines))
                      (reverse acc)
                      (let ([d (declaration lang lines i)])
                        (loop (+ i 1)
                              (if d
                                  (let ([ind (indent-of (vector-ref lines i))])
                                    (cons (list i ind (car d) (cdr d) (body-end lines i ind)) acc))
                                  acc)))))])
    (nest decls '())))

;; Every node of a tree, depth first.
(define (tree-nodes nodes)
  (if (null? nodes)
      '()
      (append (list (car nodes)) (tree-nodes (hash-ref (car nodes) 'children)) (tree-nodes (cdr nodes)))))

;; The innermost node whose body holds `line`, or #f.
(define (node-at-line nodes line)
  (let loop ([ns nodes])
    (cond
      [(null? ns) #f]
      [(and (>= line (hash-ref (car ns) 'line)) (<= line (hash-ref (car ns) 'end)))
       (or (node-at-line (hash-ref (car ns) 'children) line) (car ns))]
      [else (loop (cdr ns))])))

(define (find-nearest lang text-lines-list line)
  (node-at-line (parse-tests lang text-lines-list) line))

;; Names of the top-level Go tests in a file, for `go test -run`.
(define (file-test-names lang text-lines-list)
  (if (equal? lang 'go)
      (filter (lambda (n) n) (map go-test-name text-lines-list))
      '()))

;;; --- identities --------------------------------------------------------------------------

;; Each node has a key that the runner's results can be matched against: a scope and an id.
;; `info` describes the file: 'path (absolute), 'rel (to 'root), 'dir, 'root, 'runner.

(define (go-name names)
  (string-join (map (lambda (n) (list->string (map (lambda (c) (if (char-whitespace? c) #\_ c)) (string->list n)))) names) "/"))

(define (rust-id rel names)
  (let ([prefix (or (and (not (rust-integration-test rel)) (rust-module-filter rel)) "")])
    (string-join (append (if (equal? prefix "") '() (list prefix)) names) "::")))

(define (node-scope info)
  (let ([runner (hash-ref info 'runner)])
    (cond
      [(equal? runner 'go) (hash-ref info 'dir)]
      [(equal? runner 'cargo)
       (let ([integ (rust-integration-test (hash-ref info 'rel))])
         (if integ (string-append (hash-ref info 'root) "#" integ) (hash-ref info 'root)))]
      [else (hash-ref info 'path)])))

(define (node-id info names)
  (let ([runner (hash-ref info 'runner)])
    (cond
      [(equal? runner 'go) (go-name names)]
      [(equal? runner 'cargo) (rust-id (hash-ref info 'rel) names)]
      [(equal? runner 'pytest) (string-join names "::")]
      [else (string-join names " ")])))

(define (make-key scope id) (string-append scope "\t" id))

(define (node-key info node) (make-key (node-scope info) (node-id info (hash-ref node 'names))))

;; The key of a parsed result, or #f. `dir` is where the run happened.
(define (result-key runner r dir)
  (let ([name (hash-ref r 'name)] [file (hash-ref r 'file)])
    (cond
      [(member runner '(jest vitest dart flutter)) (and file (make-key file name))]
      [(equal? runner 'pytest)
       (let ([parts (split-many name "::")])
         (and (pair? (cdr parts)) (make-key (join-path dir (car parts)) (string-join (cdr parts) "::"))))]
      [(equal? runner 'go) (make-key (or (hash-try-get r 'dir) dir) name)]
      [(equal? runner 'cargo)
       (let ([bin (hash-try-get r 'binary)])
         (make-key (if bin (string-append dir "#" bin) dir) name))]
      [else #f])))

;;; --- commands ----------------------------------------------------------------------------

;; Rust module path filter for a file relative to its crate: src/foo/bar.rs -> "foo::bar".
(define (rust-module-filter rel)
  (if (starts-with? rel "src/")
      (let* ([inner (substring rel 4 (string-length rel))]
             [no-ext (substring inner 0 (- (string-length inner) 3))]
             [parts (filter (lambda (p) (not (member p '("lib" "main" "mod")))) (split-many no-ext "/"))])
        (if (null? parts) #f (string-join parts "::")))
      #f))

(define (rust-integration-test rel)
  (and (starts-with? rel "tests/")
       (let ([parts (split-many (substring rel 6 (string-length rel)) "/")])
         (let ([first (car parts)])
           (if (null? (cdr parts)) (substring first 0 (- (string-length first) 3)) first)))))

;; The command to run. `ctx` is a hash:
;;   'rel      path of the file relative to 'root
;;   'root     project root (nearest package.json, go.mod, Cargo.toml, pubspec.yaml, pyproject.toml)
;;   'dir      directory of the file (Go runs per package)
;;   'runner   'jest, 'vitest, 'pytest, 'go, 'cargo, 'dart, 'flutter
;;   'node     the tree node to run (scope 'nearest), or #f
;;   'names    file-test-names, for Go file runs
;;   'json     the report file jest and vitest write
;;   'python   argv prefix for pytest, e.g. ("python" "-m" "pytest")
;; Returns (hash 'dir 'argv) or #f when `scope` doesn't apply.
(define (build-spec scope ctx)
  (let* ([runner (hash-ref ctx 'runner)]
         [root (hash-ref ctx 'root)]
         [rel (hash-ref ctx 'rel)]
         [node (hash-try-get ctx 'node)]
         [names (and node (hash-ref node 'names))]
         [test? (and node (equal? (hash-ref node 'kind) 'test))]
         [spec (lambda (dir argv) (hash 'dir dir 'argv argv))])
    (cond
      [(and (equal? scope 'nearest) (not node)) #f]
      [(or (equal? runner 'jest) (equal? runner 'vitest))
       (let* ([json (hash-ref ctx 'json)]
              [target (if (equal? scope 'all) '() (list rel))]
              ;; -t matches the full name: the describe titles and the test title, joined by spaces
              [filter (if (equal? scope 'nearest)
                          (list "-t" (string-append "^" (regex-escape (string-join names " ")) (if test? "$" "( |$)")))
                          '())])
         (if (equal? runner 'jest)
             (spec root (append (list "npx" "jest") target filter (list "--json" (string-append "--outputFile=" json) "--testLocationInResults" "--colors")))
             (spec root (append (list "npx" "vitest" "run") target filter
                                (list "--reporter=default" "--reporter=json" (string-append "--outputFile.json=" json))))))]
      [(equal? runner 'pytest)
       (let ([base (append (hash-ref ctx 'python) (list "-rA" "-q" "--tb=short" "--no-header" "-p" "no:cacheprovider" "--color=yes"))])
         (cond
           [(equal? scope 'all) (spec root base)]
           [(equal? scope 'file) (spec root (append base (list rel)))]
           [else (spec root (append base (list (string-join (cons rel names) "::"))))]))]
      [(equal? runner 'go)
       (let ([base (list "go" "test" "-json" "-count=1")]
             [pattern (lambda (ns) (string-join (map (lambda (n) (string-append "^" (regex-escape n) "$")) (split-many (go-name ns) "/")) "/"))])
         (cond
           [(equal? scope 'all) (spec root (append base (list "./...")))]
           [(equal? scope 'file)
            (let ([top (hash-ref ctx 'names)])
              (spec (hash-ref ctx 'dir)
                    (append base (if (null? top) '() (list "-run" (string-append "^(" (string-join top "|") ")$"))) (list "."))))]
           [else (spec (hash-ref ctx 'dir) (append base (list "-run" (pattern names) ".")))]))]
      [(equal? runner 'cargo)
       ;; cargo's own flags, then the test binary's after `--`; both colored
       (let* ([base (list "cargo" "test" "--no-fail-fast" "--color" "always")]
              [bin (list "--" "--color" "always")]
              [integ (rust-integration-test rel)]
              [mod (rust-module-filter rel)]
              [target (if integ (list "--test" integ) '())])
         (cond
           [(equal? scope 'all) (spec root (append base bin))]
           [(equal? scope 'file) (spec root (append base (cond [integ target] [mod (list mod)] [else '()]) bin))]
           [test? (spec root (append base target bin (list "--exact" (rust-id rel names))))]
           [else (spec root (append base target (list (string-append (rust-id rel names) "::")) bin))]))]
      [(or (equal? runner 'dart) (equal? runner 'flutter))
       (let ([base (if (equal? runner 'flutter) (list "flutter" "test" "--reporter" "json") (list "dart" "test" "-r" "json"))])
         (cond
           [(equal? scope 'all) (spec root base)]
           [(equal? scope 'file) (spec root (append base (list rel)))]
           [else (spec root (append base (list rel "--plain-name" (string-join names " "))))]))]
      [else #f])))

;;; --- results -----------------------------------------------------------------------------

(define (result name status file line message)
  (hash 'name name 'status status 'file file 'line line 'message message))

(define (count-results results)
  (let loop ([rs results] [p 0] [f 0] [s 0])
    (cond
      [(null? rs) (list p f s)]
      [(equal? (hash-ref (car rs) 'status) 'pass) (loop (cdr rs) (+ p 1) f s)]
      [(equal? (hash-ref (car rs) 'status) 'fail) (loop (cdr rs) p (+ f 1) s)]
      [else (loop (cdr rs) p f (+ s 1))])))

(define (summary-line results)
  (let* ([c (count-results results)]
         [parts (append (list (string-append (number->string (car c)) " passed"))
                        (if (> (cadr c) 0) (list (string-append (number->string (cadr c)) " failed")) '())
                        (if (> (caddr c) 0) (list (string-append (number->string (caddr c)) " skipped")) '()))])
    (string-join parts ", ")))

;; --- go ---

;; `file.go:12: message` in go test output -> (list file line message), or #f.
(define (go-location line)
  (let* ([t (trim line)]
         [i (find-sub t ".go:")])
    (and i
         (let* ([file (substring t 0 (+ i 3))]
                [rest (substring t (+ i 4) (string-length t))]
                [colon (find-sub rest ":")]
                [n (and colon (int (substring rest 0 colon)))])
           (and n (not (find-sub file " ")) (list file n (trim (substring rest (+ colon 1) (string-length rest)))))))))

(define (go-noise? line)
  (let ([t (trim-end-newlines line)])
    (or (starts-with? t "=== ") (starts-with? t "--- ") (equal? t "PASS") (equal? t "FAIL")
        (starts-with? t "ok  \t") (starts-with? t "FAIL\t") (starts-with? t "PASS\t") (equal? t ""))))

(define (parse-go text dir)
  (let loop ([ls (text-lines text)] [outputs (hash)] [pkg-out (hash)] [done (hash)] [log '()] [order '()])
    (cond
      [(null? ls)
       (let* ([ordered (reverse order)]
              [results
               (map (lambda (t)
                      (let* ([st (hash-ref done t)]
                             [outs (reverse (hash-try-get-or outputs t '()))]
                             [loc (let find ([o (reverse outs)]) (cond [(null? o) #f] [(go-location (car o)) => (lambda (x) x)] [else (find (cdr o))]))]
                             [msg (trim (string-join (map (lambda (o) (trim-end-newlines o)) (filter (lambda (o) (not (go-noise? o))) outs)) "\n"))])
                        (hash-insert (result t st (and loc (join-path dir (car loc))) (and loc (cadr loc)) msg)
                                     'package (hash-try-get outputs (string-append "@pkg " t)))))
                    ordered)])
         (hash 'results results 'log (string-join (reverse log) "")))]
      [else
       (let ([ev (with-handler (lambda (_) #f) (let ([l (trim (car ls))]) (and (starts-with? l "{") (json-parse l))))])
         (if (not ev)
             (loop (cdr ls) outputs pkg-out done (if (equal? (trim (car ls)) "") log (cons (string-append (car ls) "\n") log)) order)
             (let ([action (json-ref ev "Action" "")]
                   [test (json-ref ev "Test" #f)]
                   [out (json-ref ev "Output" #f)]
                   [pkg (json-ref ev "Package" "")])
               (cond
                 [(and (equal? action "output") out)
                  (loop (cdr ls)
                        (if test (hash-insert outputs test (cons out (hash-try-get-or outputs test '()))) outputs)
                        (if test pkg-out (hash-insert pkg-out pkg (cons out (hash-try-get-or pkg-out pkg '()))))
                        done
                        (cons out log)
                        order)]
                 [(and test (member action '("pass" "fail" "skip")))
                  (loop (cdr ls) (hash-insert outputs (string-append "@pkg " test) pkg) pkg-out
                        (hash-insert done test (cond [(equal? action "pass") 'pass] [(equal? action "fail") 'fail] [else 'skip]))
                        log
                        (cons test order))]
                 [(and (not test) (equal? action "fail") (= 0 (hash-length done)))
                  ;; the package failed before running a test: a build error
                  (let* ([outs (reverse (hash-try-get-or pkg-out pkg '()))]
                         [name (if (equal? pkg "") "build" pkg)])
                    (loop (cdr ls) (hash-insert outputs name outs) pkg-out (hash-insert done name 'fail) log (cons name order)))]
                 [else (loop (cdr ls) outputs pkg-out done log order)]))))])))

(define (hash-try-get-or h k default)
  (let ([v (hash-try-get h k)]) (if v v default)))

;; --- cargo ---

(define (cargo-status-line l)
  ;; "test tests::adds ... ok" -> (cons name status-string)
  (and (starts-with? l "test ")
       (let ([i (find-sub l " ... ")])
         (and i (cons (substring l 5 i) (trim (substring l (+ i 5) (string-length l))))))))

(define (cargo-panic-location l)
  ;; "thread 'x' panicked at src/lib.rs:14:9:" -> (cons file line)
  (let ([rest (after-sub l "panicked at ")])
    (and rest
         (let ([parts (split-many (trim rest) ":")])
           (and (>= (length parts) 2)
                (let ([ln (int (list-ref parts 1))])
                  (and ln (cons (car parts) ln))))))))

(define (parse-cargo text dir exit)
  (let* ([ls (text-lines text)]
         ;; (name status binary): binary is the integration test name from "Running tests/x.rs",
         ;; "doc" for doc tests, #f for the library and binaries
         [statuses (let loop ([ls ls] [bin #f] [acc '()])
                     (cond
                       [(null? ls) (reverse acc)]
                       [(starts-with? (trim (car ls)) "Running ")
                        (let* ([what (substring (trim (car ls)) 8 (string-length (trim (car ls))))])
                          (loop (cdr ls)
                                (if (starts-with? what "tests/")
                                    (let ([f (car (split-many (substring what 6 (string-length what)) " "))])
                                      (car (split-many (car (split-many f "/")) ".")))
                                    #f)
                                acc))]
                       [(starts-with? (trim (car ls)) "Doc-tests ") (loop (cdr ls) "doc" acc)]
                       [(cargo-status-line (car ls)) => (lambda (st) (loop (cdr ls) bin (cons (list (car st) (cdr st) bin) acc)))]
                       [else (loop (cdr ls) bin acc)]))]
         ;; failure blocks: "---- name stdout ----" up to the next "---- " or "failures:"
         [blocks (let loop ([ls ls] [cur #f] [acc '()] [out (hash)])
                   (define (flush) (if cur (hash-insert out cur (reverse acc)) out))
                   (cond
                     [(null? ls) (flush)]
                     [(and (starts-with? (car ls) "---- ") (ends-with? (car ls) " stdout ----"))
                      (loop (cdr ls) (substring (car ls) 5 (- (string-length (car ls)) 12)) '() (flush))]
                     [(and cur (or (equal? (car ls) "failures:") (starts-with? (car ls) "test result:")))
                      (loop (cdr ls) #f '() (flush))]
                     [cur (loop (cdr ls) cur (cons (car ls) acc) out)]
                     [else (loop (cdr ls) cur acc out)]))])
    (cond
      [(and (null? statuses) (not (equal? exit 0)))
       (hash 'results (list (result "build" 'fail #f #f (trim-end-newlines text))) 'log text)]
      [else
       (hash 'results
             (map (lambda (s)
                    (let* ([name (car s)]
                           [st (cond [(equal? (cadr s) "ok") 'pass] [(starts-with? (cadr s) "FAILED") 'fail] [else 'skip])]
                           [blk (hash-try-get-or blocks name '())]
                           [loc (let find ([b blk]) (cond [(null? b) #f] [(cargo-panic-location (car b)) => (lambda (x) x)] [else (find (cdr b))]))]
                           [msg (string-join (filter (lambda (l) (and (not (equal? (trim l) "")) (not (starts-with? l "note: run with")) (not (cargo-panic-location l)))) blk) "\n")])
                      (hash-insert (result name st (and loc (join-path dir (car loc))) (and loc (cdr loc)) (if (equal? st 'fail) msg ""))
                                   'binary (caddr s))))
                  statuses)
             'log text)])))

;; --- pytest ---

(define (pytest-section-title l)
  (and (starts-with? l "__") (ends-with? l "__")
       (let* ([n (string-length l)]
              [from (let loop ([i 0]) (if (and (< i n) (equal? (string-ref l i) #\_)) (loop (+ i 1)) i))]
              [to (let loop ([i n]) (if (and (> i from) (equal? (string-ref l (- i 1)) #\_)) (loop (- i 1)) i))]
              [t (trim (substring l from to))])
         (and (> (string-length t) 0) t))))

(define (pytest-sections ls)
  ;; title -> (list location-line message)
  (let loop ([ls ls] [cur #f] [loc #f] [msgs '()] [out (hash)])
    (define (flush) (if cur (hash-insert out cur (list loc (reverse msgs))) out))
    (cond
      [(null? ls) (flush)]
      [(pytest-section-title (car ls))
       => (lambda (t) (loop (cdr ls) t #f '() (flush)))]
      [(and cur (starts-with? (car ls) "=")) (loop (cdr ls) #f #f '() (flush))]
      [(and cur (starts-with? (car ls) "E ")) (loop (cdr ls) cur loc (cons (trim (substring (car ls) 1 (string-length (car ls)))) msgs) out)]
      [(and cur (pytest-location (car ls))) => (lambda (x) (loop (cdr ls) cur x msgs out))]
      [else (loop (cdr ls) cur loc msgs out)])))

;; "test_a.py:9: in test_bad" -> (cons "test_a.py" 9)
(define (pytest-location l)
  (let ([i (find-sub l ".py:")])
    (and i (not (starts-with? l " "))
         (let* ([rest (substring l (+ i 4) (string-length l))]
                [colon (find-sub rest ":")]
                [n (and colon (int (substring rest 0 colon)))])
           (and n (cons (substring l 0 (+ i 3)) n))))))

(define (pytest-title node)
  ;; "test_a.py::TestK::test_bad" -> "TestK.test_bad"
  (let ([parts (split-many node "::")])
    (string-join (cdr parts) ".")))

(define (parse-pytest text dir exit)
  (let* ([ls (text-lines text)]
         [sections (pytest-sections ls)]
         [rs (filter
              (lambda (r) r)
              (map (lambda (l)
                     (cond
                       [(starts-with? l "PASSED ") (result (substring l 7 (string-length l)) 'pass #f #f "")]
                       [(or (starts-with? l "FAILED ") (starts-with? l "ERROR "))
                        (let* ([body (substring l (+ 1 (find-sub l " ")) (string-length l))]
                               [d (find-sub body " - ")]
                               [node (if d (substring body 0 d) body)]
                               [short (if d (substring body (+ d 3) (string-length body)) "")]
                               [sec (and (find-sub node "::") (hash-try-get sections (pytest-title node)))]
                               [loc (and sec (car sec))])
                          (result node 'fail (and loc (join-path dir (car loc))) (and loc (cdr loc))
                                  (if (and sec (pair? (cadr sec))) (string-join (cadr sec) "\n") short)))]
                       [(starts-with? l "SKIPPED ")
                        (let* ([body (substring l 8 (string-length l))]
                               [close (find-sub body "] ")]
                               [rest (if close (substring body (+ close 2) (string-length body)) body)]
                               [loc (pytest-location rest)])
                          (result rest 'skip (and loc (join-path dir (car loc))) (and loc (cdr loc)) ""))]
                       [else #f]))
                   ls))])
    (cond
      [(and (null? rs) (not (equal? exit 0)))
       (hash 'results (list (result "pytest" 'fail #f #f (trim-end-newlines text))) 'log text)]
      [else (hash 'results rs 'log text)])))

;; --- jest / vitest ---

(define (parse-jest json-text dir)
  (let* ([doc (json-parse json-text)]
         [files (json-ref doc "testResults" '())])
    (hash 'results
          (let loop ([fs files] [acc '()])
            (if (null? fs)
                (reverse acc)
                (let* ([f (car fs)]
                       [path (json-ref f "name" "")]
                       [as (json-ref f "assertionResults" '())])
                  (if (and (null? as) (equal? (json-ref f "status" "") "failed"))
                      (loop (cdr fs) (cons (result path 'fail path #f (json-ref f "message" "")) acc))
                      (loop (cdr fs)
                            (append (reverse
                                     (map (lambda (a)
                                            (let* ([st (json-ref a "status" "")]
                                                   [loc (json-ref a "location" #f)]
                                                   [fails (json-ref a "failureMessages" '())])
                                              (result (json-ref a "fullName" (json-ref a "title" ""))
                                                      (cond [(equal? st "passed") 'pass] [(equal? st "failed") 'fail] [else 'skip])
                                                      path
                                                      (and (hash? loc) (json-ref loc "line" #f))
                                                      (string-join fails "\n"))))
                                          as))
                                    acc))))))
          'log "")))

;; --- dart / flutter (json reporter) ---

(define (parse-dart text dir)
  (let loop ([ls (text-lines text)] [tests (hash)] [errors (hash)] [prints (hash)] [done '()] [log '()])
    (cond
      [(null? ls)
       (hash 'results
             (filter (lambda (r) r)
                     (map (lambda (d)
                            (let* ([id (car d)] [t (hash-ref tests id)] [st (cdr d)])
                              (and t
                                   (result (hash-ref t 'name) st (hash-ref t 'file) (hash-ref t 'line)
                                           (if (equal? st 'fail) (string-join (reverse (hash-try-get-or errors id '())) "\n") "")))))
                          (reverse done)))
             'log (string-join (reverse log) "\n"))]
      [else
       (let ([ev (with-handler (lambda (_) #f) (let ([l (trim (car ls))]) (and (starts-with? l "{") (json-parse l))))])
         (if (not ev)
             (loop (cdr ls) tests errors prints done (if (equal? (trim (car ls)) "") log (cons (car ls) log)))
             (let ([type (json-ref ev "type" "")])
               (cond
                 [(equal? type "testStart")
                  (let* ([t (json-ref ev "test" (hash))]
                         [url (json-ref t "url" #f)]
                         [file (and (string? url) (starts-with? url "file://") (substring url 7 (string-length url)))])
                    (loop (cdr ls)
                          (hash-insert tests (json-ref t "id" 0)
                                       (hash 'name (json-ref t "name" "") 'file file 'line (json-ref t "line" #f)))
                          errors prints done log))]
                 [(equal? type "error")
                  (let ([id (json-ref ev "testID" 0)])
                    (loop (cdr ls) tests
                          (hash-insert errors id (cons (string-append (trim-end-newlines (json-ref ev "error" "")) "\n" (trim-end-newlines (json-ref ev "stackTrace" ""))) (hash-try-get-or errors id '())))
                          prints done
                          (cons (json-ref ev "error" "") log)))]
                 [(equal? type "print")
                  (loop (cdr ls) tests errors prints done (cons (json-ref ev "message" "") log))]
                 [(equal? type "testDone")
                  (let ([id (json-ref ev "testID" 0)])
                    (if (equal? (json-ref ev "hidden" #f) #t)
                        (loop (cdr ls) tests errors prints done log)
                        (loop (cdr ls) tests errors prints
                              (cons (cons id (cond [(equal? (json-ref ev "skipped" #f) #t) 'skip]
                                                   [(equal? (json-ref ev "result" "") "success") 'pass]
                                                   [else 'fail]))
                                    done)
                              log)))]
                 [else (loop (cdr ls) tests errors prints done log)]))))])))

;; (parse-output runner out-text json-text dir exit) -> (hash 'results (list ...) 'log string)
;; out-text is stdout (and stderr for runners that print everything there); json-text is the
;; report file of jest/vitest. `dir` is the directory the command ran in.
(define (parse-output runner raw-text json-text dir exit)
  (define out-text (strip-ansi raw-text))
  ;; go and dart logs are rebuilt from their JSON events; the others show the colored text
  (define (with-raw-log r) (if (member runner '(go dart flutter)) r (hash-insert r 'log raw-text)))
  (with-raw-log (parse-plain runner out-text json-text dir exit)))

(define (parse-plain runner out-text json-text dir exit)
  (cond
    [(or (equal? runner 'jest) (equal? runner 'vitest))
     (if (and json-text (not (equal? (trim json-text) "")))
         (let ([r (parse-jest json-text dir)]) (hash 'results (hash-ref r 'results) 'log out-text))
         (hash 'results (if (equal? exit 0) '() (list (result (symbol->string runner) 'fail #f #f (trim-end-newlines out-text)))) 'log out-text))]
    [(equal? runner 'go) (parse-go out-text dir)]
    [(equal? runner 'cargo) (parse-cargo out-text dir exit)]
    [(equal? runner 'pytest) (parse-pytest out-text dir exit)]
    [(or (equal? runner 'dart) (equal? runner 'flutter))
     (let ([r (parse-dart out-text dir)])
       (if (and (null? (hash-ref r 'results)) (not (equal? exit 0)))
           (hash 'results (list (result (symbol->string runner) 'fail #f #f (trim-end-newlines out-text))) 'log out-text)
           r))]
    [else (hash 'results '() 'log out-text)]))
