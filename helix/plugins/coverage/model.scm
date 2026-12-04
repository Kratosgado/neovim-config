;; coverage model: report parsers and lookups. No editor access, so it runs headless (see tests/run.sh).
;;
;; Every parser returns a hash: file path (as written in the report) -> (hash line-number status),
;; where status is 'covered, 'uncovered or 'partial. Line numbers are 1-based.
;;
;; Formats:
;;   lcov       jest, vitest (istanbul), cargo llvm-cov, flutter, dart
;;   cobertura  pytest-cov (`coverage xml`), cargo tarpaulin
;;   go         `go test -coverprofile`

(provide parse-lcov
         parse-cobertura
         parse-go-profile
         parse-report
         sniff-format
         file-stats
         coverage-totals
         find-file-coverage
         report-candidates
         go-module-name
         percent
         status-ranges
         line-ranges
         next-range-start
         coverage-command
         project-kind
         join-path)

;;; --- helpers -----------------------------------------------------------------------------

(define (strip-cr s)
  (let ([n (string-length s)])
    (if (and (> n 0) (equal? (string-ref s (- n 1)) #\return)) (substring s 0 (- n 1)) s)))

(define (text-lines text) (map strip-cr (split-many text "\n")))

(define (int s)
  (let ([n (string->number (trim s))])
    (and n (exact? n) n)))

(define (join-path a b)
  (cond
    [(equal? a "") b]
    [(starts-with? b "/") b]
    [(ends-with? a "/") (string-append a b)]
    [else (string-append a "/" b)]))

(define (strip-dot-slash p)
  (if (starts-with? p "./") (strip-dot-slash (substring p 2 (string-length p))) p))

;; Whole percent, rounded.
(define (percent covered total)
  (if (= total 0) 100 (exact (round (/ (* 100.0 covered) total)))))

;;; --- lcov --------------------------------------------------------------------------------

;; SF:<path>, DA:<line>,<hits>, BRDA:<line>,<block>,<branch>,<taken|->, end_of_record.
;; A line with hits and a branch that was never taken is partial.
(define (lcov-record-lines da missed)
  (let loop ([ks (hash-keys->list da)] [out (hash)])
    (if (null? ks)
        out
        (let* ([ln (car ks)]
               [h (hash-ref da ln)]
               [status (cond
                         [(= h 0) 'uncovered]
                         [(hash-contains? missed ln) 'partial]
                         [else 'covered])])
          (loop (cdr ks) (hash-insert out ln status))))))

(define (parse-lcov text)
  (let loop ([ls (text-lines text)] [file #f] [da (hash)] [missed (hash)] [out (hash)])
    (cond
      [(null? ls) out]
      [else
       (let ([l (car ls)])
         (cond
           [(starts-with? l "SF:")
            (loop (cdr ls) (strip-dot-slash (substring l 3 (string-length l))) (hash) (hash) out)]
           [(and file (starts-with? l "DA:"))
            (let* ([parts (split-many (substring l 3 (string-length l)) ",")]
                   [ln (and (>= (length parts) 2) (int (car parts)))]
                   [h (and ln (int (cadr parts)))])
              (if (and ln h)
                  (loop (cdr ls) file (hash-insert da ln (+ h (hash-try-get-or da ln 0))) missed out)
                  (loop (cdr ls) file da missed out)))]
           [(and file (starts-with? l "BRDA:"))
            (let* ([parts (split-many (substring l 5 (string-length l)) ",")]
                   [ln (and (>= (length parts) 4) (int (car parts)))]
                   [taken (and ln (list-ref parts 3))])
              (if (and ln (or (equal? taken "-") (equal? taken "0")))
                  (loop (cdr ls) file da (hash-insert missed ln #t) out)
                  (loop (cdr ls) file da missed out)))]
           [(and file (equal? l "end_of_record"))
            (loop (cdr ls) #f (hash) (hash) (hash-insert out file (lcov-record-lines da missed)))]
           [else (loop (cdr ls) file da missed out)]))])))

(define (hash-try-get-or h k default)
  (let ([v (hash-try-get h k)]) (if v v default)))

;;; --- cobertura (xml) ---------------------------------------------------------------------

;; The text is cut at every "<", so each chunk is one tag (`line number="3" hits="1"/>`) or the
;; text after a tag (`/source>`). Only the attributes of `source`, `class` and `line` matter.

(define (find-sub s sub)
  (let ([n (string-length s)]
        [m (string-length sub)])
    (let loop ([i 0])
      (cond
        [(> (+ i m) n) #f]
        [(equal? (substring s i (+ i m)) sub) i]
        [else (loop (+ i 1))]))))

;; The value of attribute `name` in a tag chunk, or #f.
(define (xml-attr chunk name)
  (let* ([key (string-append " " name "=\"")]
         [i (find-sub chunk key)])
    (and i
         (let* ([start (+ i (string-length key))]
                [rest (substring chunk start (string-length chunk))]
                [end (find-sub rest "\"")])
           (and end (substring rest 0 end))))))

(define (tag-name chunk)
  (let loop ([i 0])
    (if (or (>= i (string-length chunk))
            (char-whitespace? (string-ref chunk i))
            (equal? (string-ref chunk i) #\>)
            (equal? (string-ref chunk i) #\/))
        (substring chunk 0 i)
        (loop (+ i 1)))))

(define (cobertura-line-status hits branch? cond-cov)
  (cond
    [(= hits 0) 'uncovered]
    [(and branch? cond-cov (not (starts-with? cond-cov "100%"))) 'partial]
    [else 'covered]))

(define (parse-cobertura text)
  (let loop ([cs (split-many text "<")] [source #f] [file #f] [lines (hash)] [out (hash)])
    (define (flush) (if file (hash-insert out file lines) out))
    (cond
      [(null? cs) (flush)]
      [else
       (let* ([c (car cs)]
              [name (tag-name c)])
         (cond
           [(and (equal? name "source") (not source))
            (let* ([gt (find-sub c ">")]
                   [body (and gt (trim (substring c (+ gt 1) (string-length c))))])
              (loop (cdr cs) (if (and body (not (equal? body ""))) body source) file lines out))]
           [(equal? name "class")
            (let ([fname (xml-attr c "filename")])
              (loop (cdr cs)
                    source
                    (and fname (strip-dot-slash (if (and source (not (starts-with? fname "/"))) (join-path source fname) fname)))
                    (hash)
                    (flush)))]
           [(equal? name "/class") (loop (cdr cs) source #f (hash) (flush))]
           [(and file (equal? name "line"))
            (let* ([n (let ([v (xml-attr c "number")]) (and v (int v)))]
                   [h (let ([v (xml-attr c "hits")]) (and v (int v)))])
              (if (and n h)
                  (loop (cdr cs)
                        source
                        file
                        (hash-insert lines n (cobertura-line-status h (equal? (xml-attr c "branch") "true") (xml-attr c "condition-coverage")))
                        out)
                  (loop (cdr cs) source file lines out)))]
           [else (loop (cdr cs) source file lines out)]))])))

;;; --- go cover profile --------------------------------------------------------------------

;; `mode: set`, then `<path>:<l>.<c>,<l>.<c> <statements> <count>`. Go reports regions, not
;; lines. A line takes the status of the regions on it, except that the first line of a region
;; that spans several lines is skipped when an enclosing region already covers it: the region
;; starts after the `{`, so `if x {` belongs to the condition, not to the body.

(define (parse-go-block l)
  ;; "pkg/f.go:3.20,5.3 2 1" -> (list path start end count) or #f
  (let* ([parts (split-many l " ")])
    (and (= (length parts) 3)
         (let* ([loc (car parts)]
                [count (int (list-ref parts 2))]
                [colon (let loop ([i (- (string-length loc) 1)])
                         (cond [(< i 0) #f] [(equal? (string-ref loc i) #\:) i] [else (loop (- i 1))]))])
           (and count
                colon
                (let* ([path (substring loc 0 colon)]
                       [range (split-many (substring loc (+ colon 1) (string-length loc)) ",")]
                       [from (and (= (length range) 2) (int (car (split-many (car range) "."))))]
                       [to (and from (int (car (split-many (cadr range) "."))))])
                  (and from to (list path from to count))))))))

(define (go-line-status entries line)
  ;; entries: list of (start end count) covering `line`
  (let* ([nested-start?
          (lambda (e)
            (and (= (car e) line)
                 (> (cadr e) line)
                 (any (lambda (o) (and (not (equal? o e)) (< (car o) line))) entries)))]
         [own (filter (lambda (e) (not (nested-start? e))) entries)]
         [use (if (null? own) entries own)]
         [any-hit (any (lambda (e) (> (caddr e) 0)) use)]
         [any-miss (any (lambda (e) (= (caddr e) 0)) use)])
    (cond
      [(and any-hit any-miss) 'partial]
      [any-hit 'covered]
      [else 'uncovered])))

(define (any pred xs)
  (cond [(null? xs) #f] [(pred (car xs)) #t] [else (any pred (cdr xs))]))

(define (go-file-lines blocks)
  ;; blocks: list of (start end count)
  (let* ([by-line
          (let loop ([bs blocks] [acc (hash)])
            (if (null? bs)
                acc
                (let* ([b (car bs)])
                  (loop (cdr bs)
                        (let fill ([ln (car b)] [acc acc])
                          (if (> ln (cadr b))
                              acc
                              (fill (+ ln 1) (hash-insert acc ln (cons b (hash-try-get-or acc ln '()))))))))))])
    (let loop ([ks (hash-keys->list by-line)] [out (hash)])
      (if (null? ks)
          out
          (loop (cdr ks) (hash-insert out (car ks) (go-line-status (hash-ref by-line (car ks)) (car ks))))))))

(define (strip-module path module)
  (if (and module (starts-with? path (string-append module "/")))
      (substring path (+ (string-length module) 1) (string-length path))
      path))

(define (parse-go-profile text module)
  (let* ([blocks (let loop ([ls (text-lines text)] [acc (hash)])
                   (cond
                     [(null? ls) acc]
                     [else
                      (let ([b (parse-go-block (car ls))])
                        (if b
                            (let ([p (strip-module (car b) module)])
                              (loop (cdr ls) (hash-insert acc p (cons (cdr b) (hash-try-get-or acc p '())))))
                            (loop (cdr ls) acc)))]))])
    (let loop ([ks (hash-keys->list blocks)] [out (hash)])
      (if (null? ks)
          out
          (loop (cdr ks) (hash-insert out (car ks) (go-file-lines (hash-ref blocks (car ks)))))))))

;; The `module` line of a go.mod file's text, or #f.
(define (go-module-name text)
  (let loop ([ls (text-lines text)])
    (cond
      [(null? ls) #f]
      [(starts-with? (car ls) "module ")
       (trim (substring (car ls) 7 (string-length (car ls))))]
      [else (loop (cdr ls))])))

;;; --- dispatch ----------------------------------------------------------------------------

;; 'lcov, 'cobertura, 'go or #f, from the start of the report.
(define (sniff-format text)
  (let ([head (trim-start (if (> (string-length text) 400) (substring text 0 400) text))])
    (cond
      [(starts-with? head "mode:") 'go]
      [(starts-with? head "<") 'cobertura]
      [(or (starts-with? head "TN:") (starts-with? head "SF:")) 'lcov]
      [else #f])))

;; (parse-report text module) -> hash, or #f when the format isn't recognised.
(define (parse-report text module)
  (let ([fmt (sniff-format text)])
    (cond
      [(equal? fmt 'lcov) (parse-lcov text)]
      [(equal? fmt 'cobertura) (parse-cobertura text)]
      [(equal? fmt 'go) (parse-go-profile text module)]
      [else #f])))

;; Where each runner leaves its report, relative to the project root.
(define (report-candidates)
  '("coverage/lcov.info" "lcov.info" "coverage/lcov.lcov" "coverage.lcov" "target/llvm-cov/lcov.info"
    "target/lcov.info" "target/lcov.lcov" "coverage.xml" "coverage/coverage.xml" "cobertura.xml"
    "target/tarpaulin/cobertura.xml" "coverage/cobertura-coverage.xml" "cover.out" "coverage.out" "c.out"
    "coverage.txt" "coverage.profile"))

;;; --- stats and lookup --------------------------------------------------------------------

;; (covered . total) for one file's lines; partial lines count as covered.
(define (file-stats lines)
  (let loop ([vs (hash-values->list lines)] [c 0] [t 0])
    (cond
      [(null? vs) (cons c t)]
      [(equal? (car vs) 'uncovered) (loop (cdr vs) c (+ t 1))]
      [else (loop (cdr vs) (+ c 1) (+ t 1))])))

(define (coverage-totals report)
  (let loop ([ks (hash-keys->list report)] [c 0] [t 0])
    (if (null? ks)
        (cons c t)
        (let ([s (file-stats (hash-ref report (car ks)))])
          (loop (cdr ks) (+ c (car s)) (+ t (cdr s)))))))

;; The key of `report` that names `doc-path` (an absolute path), or #f. Absolute keys must be
;; equal; relative keys match under `root`, or as a trailing path.
(define (find-file-coverage report doc-path root)
  (let ([rooted (lambda (k) (equal? doc-path (join-path root k)))]
        [tail (lambda (k) (ends-with? doc-path (string-append "/" k)))])
    (let loop ([ks (hash-keys->list report)] [fallback #f])
      (cond
        [(null? ks) fallback]
        [else
         (let ([k (car ks)])
           (cond
             [(starts-with? k "/") (if (equal? k doc-path) k (loop (cdr ks) fallback))]
             [(rooted k) k]
             [(and (not fallback) (tail k)) (loop (cdr ks) k)]
             [else (loop (cdr ks) fallback)]))]))))

;; The lines of `lines` with `status` as inclusive ranges: "3-5, 9, 12-13".
(define (status-ranges lines status)
  (let* ([ns (sort (filter (lambda (n) (equal? (hash-ref lines n) status)) (hash-keys->list lines)) <)]
         [fmt (lambda (a b) (if (= a b) (number->string a) (string-append (number->string a) "-" (number->string b))))])
    (if (null? ns)
        ""
        (let loop ([rest (cdr ns)] [from (car ns)] [prev (car ns)] [acc '()])
          (cond
            [(null? rest) (string-join (reverse (cons (fmt from prev) acc)) ", ")]
            [(= (car rest) (+ prev 1)) (loop (cdr rest) from (car rest) acc)]
            [else (loop (cdr rest) (car rest) (car rest) (cons (fmt from prev) acc))])))))

;;; --- running coverage --------------------------------------------------------------------

;; The kind of project a directory is, from the marker files it holds (`has?` tests a file
;; name), or #f.
(define (project-kind has?)
  (cond
    [(has? "Cargo.toml") 'rust]
    [(has? "go.mod") 'go]
    [(has? "pubspec.yaml") 'dart]
    [(has? "package.json") 'js]
    [(or (has? "pyproject.toml") (has? "pytest.ini") (has? "setup.cfg") (has? "setup.py") (has? "tox.ini")) 'python]
    [else #f]))

;; How to produce a report: (hash 'argv 'report 'label), or (hash 'error message).
;; `ctx` holds 'kind (from project-kind), 'root, and the facts that pick a tool:
;;   'package-json (text or #f), 'pubspec (text or #f), 'python (argv prefix running pytest),
;;   'has-tool? (a procedure: program name -> boolean)
(define (coverage-command ctx)
  (let* ([kind (hash-ref ctx 'kind)]
         [root (hash-ref ctx 'root)]
         [has-tool? (hash-ref ctx 'has-tool?)]
         [cmd (lambda (label report argv) (hash 'label label 'report (join-path root report) 'argv argv))])
    (cond
      [(equal? kind 'rust)
       (cond
         [(has-tool? "cargo-llvm-cov")
          (cmd "cargo llvm-cov" "target/llvm-cov/lcov.info"
               (list "cargo" "llvm-cov" "--ignore-run-fail" "--lcov" "--output-path" "target/llvm-cov/lcov.info"))]
         [(has-tool? "cargo-tarpaulin")
          (cmd "cargo tarpaulin" "target/tarpaulin/cobertura.xml"
               (list "cargo" "tarpaulin" "--out" "Xml" "--output-dir" "target/tarpaulin"))]
         [else (hash 'error "install cargo-llvm-cov (cargo install cargo-llvm-cov) or cargo-tarpaulin")])]
      [(equal? kind 'go)
       (cmd "go test -coverprofile" "cover.out" (list "go" "test" "-coverprofile=cover.out" "./..."))]
      [(equal? kind 'js)
       (let ([pkg (or (hash-ref ctx 'package-json) "")])
         (if (string-contains? pkg "\"vitest\"")
             (cmd "vitest --coverage" "coverage/lcov.info"
                  (list "npx" "vitest" "run" "--coverage" "--coverage.reporter=lcov" "--coverage.reporter=text-summary"))
             (cmd "jest --coverage" "coverage/lcov.info"
                  (list "npx" "jest" "--coverage" "--coverageReporters=lcov" "--coverageReporters=text-summary"))))]
      [(equal? kind 'python)
       (cmd "pytest --cov" "coverage.xml"
            (append (hash-ref ctx 'python) (list "--cov" "--cov-report=xml:coverage.xml" "--cov-report=term")))]
      [(equal? kind 'dart)
       (let ([pubspec (or (hash-ref ctx 'pubspec) "")])
         (if (or (string-contains? pubspec "sdk: flutter") (string-contains? pubspec "flutter:"))
             (cmd "flutter test --coverage" "coverage/lcov.info" (list "flutter" "test" "--coverage"))
             (cmd "dart coverage" "coverage/lcov.info" (list "dart" "run" "coverage:test_with_coverage"))))]
      [else (hash 'error "no Cargo.toml, go.mod, package.json, pyproject.toml or pubspec.yaml found")])))

;; Runs of consecutive lines whose status is in `statuses`, as (status from to), in order.
;; A run breaks where the status changes or a line has no coverage data.
(define (line-ranges lines statuses)
  (let ([ns (sort (filter (lambda (n) (member (hash-ref lines n) statuses)) (hash-keys->list lines)) <)])
    (if (null? ns)
        '()
        (let loop ([rest (cdr ns)] [from (car ns)] [prev (car ns)] [acc '()])
          (let ([st (hash-ref lines from)])
            (cond
              [(null? rest) (reverse (cons (list st from prev) acc))]
              [(and (= (car rest) (+ prev 1)) (equal? (hash-ref lines (car rest)) st)) (loop (cdr rest) from (car rest) acc)]
              [else (loop (cdr rest) (car rest) (car rest) (cons (list st from prev) acc))]))))))

;; The first line of the next (dir 1) or previous (dir -1) range after/before `line`, wrapping
;; around; #f when there are none.
(define (next-range-start ranges line dir)
  (let ([starts (map cadr ranges)])
    (cond
      [(null? starts) #f]
      [(= dir 1) (let ([after (filter (lambda (s) (> s line)) starts)]) (if (pair? after) (car after) (car starts)))]
      [else (let ([before (filter (lambda (s) (< s line)) starts)])
              (if (pair? before) (list-ref before (- (length before) 1)) (list-ref starts (- (length starts) 1))))])))
