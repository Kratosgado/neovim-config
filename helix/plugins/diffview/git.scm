;; git.scm: running git off the main thread.
;; Part of diffview, see diffview.scm.
;;
;; Workers only read their arguments; the callback runs back on the main thread
;; (hx.with-context), like mini-diff's diff-job.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")

(provide git-capture
         git-async
         sh-async
         tmp-dir
         shell-quote
         file-parent
         file-base)

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; A string safe to put inside a sh command line.
(define (shell-quote s)
  (string-append "'" (string-join (split-many s "'") "'\\''") "'"))

(define (file-parent path)
  (let ([parts (split-many path "/")])
    (if (< (length parts) 2) "." (string-join (reverse (cdr (reverse parts))) "/"))))

(define (file-base path)
  (let ([parts (split-many path "/")]) (list-ref parts (- (length parts) 1))))

;; Runs `sh -c script sh args...` and returns (ok? . output). With merge-err? the output holds
;; stderr too, for messages shown to the user.
(define (sh-capture script args merge-err?)
  (with-handler
   (lambda (e) (cons #f (to-string e)))
   (let* ([wrapper (if merge-err? "exec \"$@\" 2>&1 </dev/null" "exec \"$@\" 2>/dev/null </dev/null")]
          [child (Ok->value (~> (command "sh" (append (list "-c" wrapper "sh" "sh" "-c" script "sh") args))
                                with-stdout-piped
                                spawn-process))]
          [out (read-port-to-string (child-stdout child))]
          [status (wait child)])
     (cons (and (Ok? status) (equal? (Ok->value status) 0)) out))))

;; git -C dir args...; (ok? . output)
(define (git-capture dir args merge-err?)
  (sh-capture "dir=$1; shift; exec git -C \"$dir\" \"$@\"" (cons dir args) merge-err?))

;; Runs on a worker thread, then calls (callback result) on the main thread.
(define (git-async dir args merge-err? callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (git-capture dir args merge-err?)])
       (hx.with-context (lambda () (callback res)))))))

;; Any shell script (its arguments are $1, $2, ...), same contract as git-async.
(define (sh-async script args callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (sh-capture script args #t)])
       (hx.with-context (lambda () (callback res)))))))
