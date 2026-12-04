;; runner.scm: the test tree, runs and their results.
;; Part of neotest, see neotest.scm.
;;
;; *files* holds the test tree of every known test file: path -> (hash 'info 'nodes), where each
;; node carries its result key ('key). Results are kept by key in *status* and *messages*, so a
;; test keeps its last result until it runs again.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)
(require-builtin steel/time)
(require "model.scm")

(provide *save-first?*
         *files*
         *status*
         *messages*
         *running*
         *results*
         *log*
         *tick*
         *last-run*
         *on-change*
         file-info
         project-root
         load-buffer-tree!
         discover!
         file-paths
         file-nodes
         file-key
         node-status
         file-status
         run-node!
         run-file!
         run-all!
         run-last!
         stop!
         running?
         read-file
         join-path
         relative-to)

;;; --- state -----------------------------------------------------------------------------

(define *save-first?* (box #t))
(define *files* (box (hash)))
(define *status* (box (hash)))
(define *messages* (box (hash)))
;; key -> #t for every node of the run in flight
(define *running* (box (hash)))
;; Results of the last finished run, and its full output.
(define *results* (box '()))
(define *log* (box ""))
(define *tick* (box 0))
;; (list kind arg) of the last run, for :test-last
(define *last-run* (box #f))
;; Called after anything the panel shows changes.
(define *on-change* (box (lambda () void)))

;; Runs wait here while another one is in flight: list of run hashes.
(define *queue* (box '()))
(define *child* (box #f))
(define *stopped?* (box #f))
(define *current* (box #f))

(define (changed!) ((unbox *on-change*)))

(define (running?) (and (unbox *current*) #t))

;;; --- files -----------------------------------------------------------------------------

(define (read-file path)
  (with-handler
   (lambda (_) #f)
   (let* ([p (open-input-file path)]
          [s (read-port-to-string p)])
     s)))

(define (write-file! path contents)
  (with-handler
   (lambda (_) void)
   (let ([port (open-output-file path #:exists 'truncate)])
     (write-string contents port)
     (close-output-port port))))

(define (join-path a b)
  (cond [(starts-with? b "/") b] [(ends-with? a "/") (string-append a b)] [else (string-append a "/" b)]))

(define (relative-to root path)
  (if (starts-with? path (string-append root "/")) (substring path (+ (string-length root) 1) (string-length path)) path))

(define (find-up dir markers)
  (let loop ([d dir])
    (cond
      [(let any ([ms markers]) (and (pair? ms) (or (path-exists? (join-path d (car ms))) (any (cdr ms))))) d]
      [else
       (let ([p (parent-name d)])
         (if (or (not (string? p)) (equal? p d) (equal? p "")) #f (loop p)))])))

(define (markers-for lang)
  (cond
    [(equal? lang 'js) '("package.json")]
    [(equal? lang 'python) '("pyproject.toml" "pytest.ini" "setup.cfg" "tox.ini" "setup.py" ".git")]
    [(equal? lang 'go) '("go.mod")]
    [(equal? lang 'rust) '("Cargo.toml")]
    [(equal? lang 'dart) '("pubspec.yaml")]
    [else '()]))

(define (python-argv root)
  (cond
    [(path-exists? (join-path root ".venv/bin/python")) (list (join-path root ".venv/bin/python") "-m" "pytest")]
    [(path-exists? (join-path root "uv.lock")) (list "uv" "run" "pytest")]
    [else (list "python" "-m" "pytest")]))

(define (runner-for lang root)
  (cond
    [(equal? lang 'js) (js-runner (read-file (join-path root "package.json")))]
    [(equal? lang 'python) 'pytest]
    [(equal? lang 'go) 'go]
    [(equal? lang 'rust) 'cargo]
    [else (dart-runner (read-file (join-path root "pubspec.yaml")))]))

;; dir -> (root . runner), per language
(define *roots* (box (hash)))

;; What a test file needs to be run, or #f when it isn't one.
(define (file-info path)
  (let ([lang (test-lang path)])
    (and lang
         (let* ([dir (parent-name path)]
                [cache-key (string-append (symbol->string lang) ":" dir)]
                [cached (hash-try-get (unbox *roots*) cache-key)]
                [rr (or cached
                        (let* ([root (or (find-up dir (markers-for lang)) dir)]
                               [rr (cons root (runner-for lang root))])
                          (set-box! *roots* (hash-insert (unbox *roots*) cache-key rr))
                          rr))])
           (hash 'path path 'lang lang 'dir dir 'root (car rr) 'runner (cdr rr) 'rel (relative-to (car rr) path))))))

(define (project-root)
  (with-handler (lambda (_) (helix.static.get-helix-cwd)) (helix-find-workspace)))

;; Give every node its result key.
(define (keyed info nodes)
  (map (lambda (n)
         (hash-insert (hash-insert n 'key (node-key info n)) 'children (keyed info (hash-ref n 'children))))
       nodes))

(define (store-file! path info nodes)
  (set-box! *files*
            (if (null? nodes)
                (hash-remove (unbox *files*) path)
                (hash-insert (unbox *files*) path (hash 'info info 'nodes (keyed info nodes))))))

;; Parse the focused buffer (unsaved text included) into the tree. Returns its entry or #f.
(define (load-buffer-tree! doc)
  (let* ([path (editor-document->path doc)]
         [info (and (string? path) (file-info path))])
    (and info
         (let ([lines (split-many (text.rope->string (editor->text doc)) "\n")])
           (store-file! path info (parse-tests (hash-ref info 'lang) lines))
           (hash-try-get (unbox *files*) path)))))

(define (file-paths) (sort (hash-keys->list (unbox *files*)) string<?))
(define (file-nodes path) (hash-ref (hash-ref (unbox *files*) path) 'nodes))
(define (file-key path) (string-append "file\t" path))

;;; --- discovery -------------------------------------------------------------------------

;; Runs on a worker thread: test files under `root` and their parsed trees.
(define (discover-job root)
  (let* ([globs (list "*.test.*" "*.spec.*" "*_test.go" "test_*.py" "*_test.py" "*_test.dart" "**/__tests__/**")]
         [run (lambda (args)
                (with-handler
                 (lambda (_) "")
                 (let* ([child (Ok->value (~> (command "rg" args) with-stdout-piped spawn-process))]
                        [out (read-port-to-string (child-stdout child))])
                   (wait child)
                   out)))]
         [skip (apply append (map (lambda (d) (list "-g" (string-append "!**/" d "/**")))
                                  '("node_modules" "target" ".dart_tool" "build" ".venv" "venv" "dist" "vendor" ".git")))]
         [named (run (append (list "--files" "--no-messages") (apply append (map (lambda (g) (list "-g" g)) globs)) skip (list root)))]
         [rust (run (append (list "-l" "--no-messages" "-t" "rust") skip (list "#\\[(\\w+::)*test\\b" root)))]
         [paths (filter (lambda (p) (and (not (equal? p "")) (test-lang p)))
                        (append (split-many named "\n") (split-many rust "\n")))]
         [paths (let dedupe ([ps (sort paths string<?)] [acc '()])
                  (cond [(null? ps) (reverse acc)]
                        [(and (pair? acc) (equal? (car acc) (car ps))) (dedupe (cdr ps) acc)]
                        [else (dedupe (cdr ps) (cons (car ps) acc))]))]
         [paths (if (> (length paths) 2000) (take paths 2000) paths)])
    (filter (lambda (x) x)
            (map (lambda (p)
                   (let ([text (read-file p)])
                     (and text
                          (let ([nodes (parse-tests (test-lang p) (split-many text "\n"))])
                            (and (pair? nodes) (cons p nodes))))))
                 paths))))

;; Find the test files under `root` in the background, then call `done`.
(define (discover! root done)
  (spawn-native-thread
   (lambda ()
     (let ([found (discover-job root)])
       (hx.with-context
        (lambda ()
          (for-each (lambda (pn)
                      (let ([info (file-info (car pn))])
                        (when info (store-file! (car pn) info (cdr pn)))))
                    found)
          (done)
          (changed!)))))))

;;; --- status ----------------------------------------------------------------------------

(define (combine statuses)
  (cond
    [(member 'running statuses) 'running]
    [(member 'fail statuses) 'fail]
    [(member 'pass statuses) 'pass]
    [(and (pair? statuses) (null? (filter (lambda (s) (not (equal? s 'skip))) statuses))) 'skip]
    [else #f]))

(define (node-status node)
  (let ([key (hash-ref node 'key)])
    (cond
      [(hash-contains? (unbox *running*) key) 'running]
      [else
       (let ([own (hash-try-get (unbox *status*) key)]
             [kids (combine (map node-status (hash-ref node 'children)))])
         (cond
           [(equal? kids 'running) 'running]
           [(and own (equal? kids 'fail)) 'fail]
           [own own]
           [else kids]))])))

(define (file-status path) (combine (map node-status (file-nodes path))))

;;; --- runs ------------------------------------------------------------------------------

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

(define (tmp-file name) (string-append (tmp-dir) "/hx-neotest-" name))

(define (all-keys nodes) (map (lambda (n) (hash-ref n 'key)) (tree-nodes nodes)))

(define (go-module root)
  (let ([text (read-file (join-path root "go.mod"))])
    (and text
         (let loop ([ls (split-many text "\n")])
           (cond [(null? ls) #f]
                 [(starts-with? (trim (car ls)) "module ") (trim (substring (trim (car ls)) 7 (string-length (trim (car ls)))))]
                 [else (loop (cdr ls))])))))

;; A run: (hash 'spec 'runner 'scope 'label 'keys 'root)
(define (make-run scope info node)
  (let* ([path (hash-ref info 'path)]
         [entry (hash-try-get (unbox *files*) path)]
         [nodes (if entry (hash-ref entry 'nodes) '())]
         [lines (let ([t (read-file path)]) (if t (split-many t "\n") '()))]
         [ctx (hash 'path path
                    'rel (hash-ref info 'rel)
                    'root (hash-ref info 'root)
                    'dir (hash-ref info 'dir)
                    'runner (hash-ref info 'runner)
                    'node node
                    'names (file-test-names (hash-ref info 'lang) lines)
                    'json (tmp-file "report.json")
                    'python (python-argv (hash-ref info 'root)))]
         [spec (build-spec scope ctx)]
         [root (hash-ref info 'root)]
         [keys (cond
                 [node (all-keys (list node))]
                 [(equal? scope 'file) (all-keys nodes)]
                 [else (apply append
                              (map (lambda (p)
                                     (let ([e (hash-ref (unbox *files*) p)])
                                       (if (equal? (hash-ref (hash-ref e 'info) 'root) root) (all-keys (hash-ref e 'nodes)) '())))
                                   (hash-keys->list (unbox *files*))))])])
    (and spec
         (hash 'spec spec
               'runner (hash-ref info 'runner)
               'scope scope
               'root root
               'module (and (equal? (hash-ref info 'runner) 'go) (go-module root))
               'keys keys
               'label (string-append (symbol->string (hash-ref info 'runner)) " "
                                     (cond [node (string-join (hash-ref node 'names) " › ")]
                                           [(equal? scope 'file) (hash-ref info 'rel)]
                                           [else "all"]))))))

(define (save-dirty!)
  (when (unbox *save-first?*)
    (let ([doc (editor->doc-id (editor-focus))])
      (when (editor-document-dirty? doc) (helix.write)))))

(define (enqueue! run)
  (if (unbox *current*)
      (begin
        (set-box! *queue* (append (unbox *queue*) (list run)))
        (set-status! (string-append "test: queued " (hash-ref run 'label))))
      (start! run)))

;; Run `node` (a tree node) of the file at `path`; or the whole file when `node` is #f.
(define (run-node! path node)
  (let ([info (file-info path)])
    (cond
      [(not info) (set-error! (string-append "test: no test runner for " path))]
      [else
       (save-dirty!)
       (let ([run (make-run (if node 'nearest 'file) info node)])
         (if run
             (begin (set-box! *last-run* (list 'node path node)) (enqueue! run))
             (set-error! "test: nothing to run")))])))

(define (run-file! path) (run-node! path #f))

(define (run-all! path)
  (let ([info (file-info path)])
    (cond
      [(not info) (set-error! (string-append "test: no test runner for " path))]
      [else
       (save-dirty!)
       (let ([run (make-run 'all info #f)])
         (when run
           (set-box! *last-run* (list 'all path #f))
           (enqueue! run)))])))

(define (run-last!)
  (let ([last (unbox *last-run*)])
    (cond
      [(not last) (set-error! "test: nothing has run yet")]
      [(equal? (car last) 'all) (run-all! (cadr last))]
      [else
       ;; find the node again: the file may have changed since
       (let* ([path (cadr last)]
              [old (caddr last)]
              [entry (hash-try-get (unbox *files*) path)]
              [node (and old entry
                         (let find ([ns (tree-nodes (hash-ref entry 'nodes))])
                           (cond [(null? ns) #f]
                                 [(equal? (hash-ref (car ns) 'names) (hash-ref old 'names)) (car ns)]
                                 [else (find (cdr ns))])))])
         (run-node! path (or node old)))])))

(define (stop!)
  (cond
    [(unbox *child*)
     (set-box! *stopped?* #t)
     (set-box! *queue* '())
     (with-handler (lambda (_) void) (kill (unbox *child*)))]
    [else (set-status! "test: nothing is running")]))

(define (tick!)
  (when (unbox *current*)
    (set-box! *tick* (+ 1 (unbox *tick*)))
    (changed!)
    (enqueue-thread-local-callback-with-delay 120 tick!)))

(define (start! run)
  (let* ([spec (hash-ref run 'spec)]
         [out (tmp-file "out.txt")]
         [err (tmp-file "err.txt")]
         [argv (hash-ref spec 'argv)]
         [started (instant/now)]
         [child (with-handler
                 (lambda (e) (set-error! (string-append "test: cannot start " (car argv))) #f)
                 (Ok->value
                  (spawn-process
                   (command "env"
                            ;; runners whose stderr and stdout interleave meaningfully write both to one file
                            ;; color on: parsers strip it, the output window draws it
                            (append (list "-u" "NO_COLOR" "FORCE_COLOR=1" "CLICOLOR_FORCE=1" "CARGO_TERM_COLOR=always" "CI=true" "sh" "-c"
                                          (if (member (hash-ref run 'runner) '(pytest cargo jest vitest))
                                              "cd \"$1\" || exit 99; out=$2; err=$3; shift 3; : >\"$err\"; exec \"$@\" >\"$out\" 2>&1 </dev/null"
                                              "cd \"$1\" || exit 99; out=$2; err=$3; shift 3; exec \"$@\" >\"$out\" 2>\"$err\" </dev/null")
                                          "sh" (hash-ref spec 'dir) out err)
                                    argv)))))])
    (when child
      (set-box! *current* run)
      (set-box! *child* child)
      (set-box! *stopped?* #f)
      (set-box! *running* (let loop ([ks (hash-ref run 'keys)] [h (hash)]) (if (null? ks) h (loop (cdr ks) (hash-insert h (car ks) #t)))))
      (set-status! (string-append "test: running " (hash-ref run 'label) " ..."))
      (changed!)
      (tick!)
      (spawn-native-thread
       (lambda ()
         (let ([result (finish-job child run out err (tmp-file "report.json") started)])
           (hx.with-context (lambda () (finished! run result)))))))))

;; Runs on a worker thread: waits for the child, then reads and parses what it wrote.
(define (finish-job child run out err json started)
  (let* ([spec (hash-ref run 'spec)]
         [status (wait child)]
         [exit (if (Ok? status) (Ok->value status) 1)]
         [runner (hash-ref run 'runner)]
         [out-text (or (read-file out) "")]
         [err-text (or (read-file err) "")]
         [json-text (and (member runner '(jest vitest)) (read-file json))]
         [joined? (member runner '(pytest cargo jest vitest))]
         [parsed (with-handler
                  (lambda (e) (hash 'results (list (hash 'name "parse error" 'status 'fail 'file #f 'line #f 'message (to-string e)))
                                    'log (string-append err-text "\n" out-text)))
                  (parse-output runner (if joined? (string-append err-text out-text) out-text) json-text (hash-ref spec 'dir) exit))]
         [log (if joined? (hash-ref parsed 'log) (string-append (hash-ref parsed 'log) "\n" err-text))])
    (when (member runner '(jest vitest)) (with-handler (lambda (_) void) (delete-file! json)))
    (hash 'results (hash-ref parsed 'results)
          'log (string-append "$ " (string-join (hash-ref spec 'argv) " ") "\n\n" log)
          'exit exit
          'seconds (/ (duration->millis (instant/elapsed started)) 1000.0))))

;; 1.234 -> "1.2"
(define (seconds->string secs)
  (let ([tenths (exact (round (* secs 10)))])
    (string-append (number->string (quotient tenths 10)) "." (number->string (remainder tenths 10)))))

;; Go reports the package; its directory is the module root plus the package path.
(define (with-go-dir run r)
  (let ([pkg (hash-try-get r 'package)] [module (hash-ref run 'module)])
    (if (and pkg module (starts-with? pkg module))
        (hash-insert r 'dir (let ([rest (substring pkg (string-length module) (string-length pkg))])
                              (if (equal? rest "") (hash-ref run 'root) (string-append (hash-ref run 'root) rest))))
        r)))

;; key -> node for every node in the tree, and path -> nodes for the line fallback.
(define (node-index)
  (let loop ([ps (hash-keys->list (unbox *files*))] [h (hash)])
    (if (null? ps)
        h
        (loop (cdr ps)
              (let inner ([ns (tree-nodes (file-nodes (car ps)))] [h h])
                (if (null? ns) h (inner (cdr ns) (hash-insert h (hash-ref (car ns) 'key) (car ns)))))))))

;; Record the results of `run`. Results are matched to tree nodes by key, and failing results
;; without a key match go to the innermost node at their file and line.
(define (apply-results! run results)
  (let* ([index (node-index)]
         [in-run (let loop ([ks (hash-ref run 'keys)] [h (hash)]) (if (null? ks) h (loop (cdr ks) (hash-insert h (car ks) #t))))]
         [only-run? (equal? (hash-ref run 'scope) 'nearest)]
         [dir (hash-ref (hash-ref run 'spec) 'dir)]
         [runner (hash-ref run 'runner)])
    ;; a new run replaces the old results of everything it covers
    (for-each (lambda (k)
                (set-box! *status* (hash-remove (unbox *status*) k))
                (set-box! *messages* (hash-remove (unbox *messages*) k)))
              (hash-ref run 'keys))
    (for-each
     (lambda (r)
       (let* ([r (if (equal? runner 'go) (with-go-dir run r) r)]
              [key (result-key runner r (if (equal? runner 'cargo) (hash-ref run 'root) dir))]
              [key (if (and key (hash-contains? index key)) key
                       (let* ([file (hash-ref r 'file)]
                              [line (hash-ref r 'line)]
                              [entry (and file line (hash-try-get (unbox *files*) file))]
                              [n (and entry (node-at-line (hash-ref entry 'nodes) (- line 1)))])
                         (and n (hash-ref n 'key))))])
         (when (and key (or (not only-run?) (hash-contains? in-run key)))
           (set-box! *status* (hash-insert (unbox *status*) key (hash-ref r 'status)))
           (set-box! *messages* (hash-insert (unbox *messages*) key (hash-ref r 'message))))))
     results)))

(define (finished! run result)
  (set-box! *current* #f)
  (set-box! *child* #f)
  (set-box! *running* (hash))
  (cond
    [(unbox *stopped?*) (set-status! "test: stopped")]
    [else
     (let* ([results (hash-ref result 'results)]
            [results (if (and (equal? (hash-ref run 'scope) 'nearest) (member (hash-ref run 'runner) '(jest vitest)))
                         ;; jest and vitest list every test that `-t` filtered out as skipped
                         (filter (lambda (r) (not (equal? (hash-ref r 'status) 'skip))) results)
                         results)]
            [counts (count-results results)]
            [msg (string-append "test: " (if (null? results) "no tests ran" (summary-line results))
                                " (" (seconds->string (hash-ref result 'seconds)) "s) " (hash-ref run 'label))])
       (set-box! *results* results)
       (set-box! *log* (hash-ref result 'log))
       (apply-results! run results)
       (if (or (> (cadr counts) 0) (and (null? results) (not (equal? (hash-ref result 'exit) 0))))
           (set-error! msg)
           (set-status! msg)))])
  (changed!)
  (let ([q (unbox *queue*)])
    (when (pair? q)
      (set-box! *queue* (cdr q))
      (start! (car q)))))
