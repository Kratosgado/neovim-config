;; gh.scm: running the gh CLI off the main thread.
;; Part of gh-actions, see gh-actions.scm.
;;
;; Workers only read their arguments; the callback runs back on the main thread
;; (hx.with-context), like diffview's git-async. A value for a secret travels on gh's stdin,
;; never on the command line.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")

(provide gh-capture
         gh-async
         gh-log-async
         open-url-async
         tmp-dir)

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; gh never prompts or pages here. On failure stderr is printed after stdout so the error can
;; be classified; on success stderr is dropped, so stdout stays clean JSON.
(define (gh-script redirect)
  (string-append "exec 2>/dev/null; cd \"$1\" || exit 1; shift; "
                 "command -v gh >/dev/null || { echo 'gh: command not found'; exit 127; }; "
                 "export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_PAGER=cat NO_COLOR=1 CLICOLOR=0; "
                 "e=$(mktemp 2>/dev/null) || e=/dev/null; "
                 "gh \"$@\" 2>\"$e\" " redirect "; rc=$?; "
                 "[ $rc -eq 0 ] || cat \"$e\"; [ \"$e\" = /dev/null ] || rm -f \"$e\"; exit $rc"))

;; `gh args...` in `dir`, with `input` (a string or #f) on stdin: (ok? . output).
(define (gh-capture dir args input)
  (with-handler
   (lambda (e) (cons #f (to-string e)))
   (let* ([script (gh-script (if input "" "</dev/null"))]
          [cmd (command "sh" (append (list "-c" script "sh" dir) args))]
          [cmd (if input (with-stdin-piped cmd) cmd)]
          [child (Ok->value (spawn-process (with-stdout-piped cmd)))])
     (when input
       (let ([in (child-stdin child)])
         (write-string input in)
         (close-output-port in)))
     (let* ([out (read-port-to-string (child-stdout child))]
            [status (wait child)])
       (cons (and (Ok? status) (equal? (Ok->value status) 0)) out)))))

;; Runs on a worker thread, then calls (callback (ok? . output)) on the main thread.
(define (gh-async dir args input callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (gh-capture dir args input)])
       (hx.with-context (lambda () (callback res)))))))

(define (read-head path)
  (with-handler
   (lambda (_) "")
   (let* ([port (open-input-file path)]
          [text (read-port-to-string port)])
     (close-input-port port)
     (if (> (string-length text) 600) (substring text 0 600) text))))

;; Write the output of `gh args...` to the file `out` (logs can be megabytes). The callback gets
;; (ok? . error-text).
(define (gh-log-async dir out args callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (with-handler
                 (lambda (e) (cons #f (to-string e)))
                 (let* ([script (string-append "exec 2>/dev/null; cd \"$1\" || exit 1; out=$2; shift 2; "
                                               "mkdir -p \"$(dirname \"$out\")\"; "
                                               "command -v gh >/dev/null || { echo 'gh: command not found' >\"$out\"; exit 127; }; "
                                               "export GH_PROMPT_DISABLED=1 GH_PAGER=cat NO_COLOR=1; "
                                               "exec gh \"$@\" >\"$out\" 2>&1 </dev/null")]
                        [child (Ok->value (~> (command "sh" (append (list "-c" script "sh" dir out) args))
                                              with-stdout-piped
                                              spawn-process))]
                        [_ (read-port-to-string (child-stdout child))]
                        [status (wait child)]
                        [ok? (and (Ok? status) (equal? (Ok->value status) 0))])
                   (cons ok? (if ok? "" (read-head out)))))])
       (hx.with-context (lambda () (callback res)))))))

;; Open a URL with the desktop's opener.
(define (open-url-async url callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (with-handler
                 (lambda (e) (cons #f (to-string e)))
                 (let* ([script "if command -v xdg-open >/dev/null 2>&1; then exec xdg-open \"$1\"; else exec open \"$1\"; fi >/dev/null 2>&1"]
                        [child (Ok->value (~> (command "sh" (list "-c" script "sh" url))
                                              with-stdout-piped
                                              spawn-process))]
                        [_ (read-port-to-string (child-stdout child))]
                        [status (wait child)])
                   (cons (and (Ok? status) (equal? (Ok->value status) 0)) "")))])
       (hx.with-context (lambda () (callback res)))))))
