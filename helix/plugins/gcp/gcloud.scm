;; gcloud.scm: running the gcloud CLI off the main thread.
;; Part of gcp, see gcp.scm.
;;
;; Workers only read their arguments; the callback runs back on the main thread
;; (hx.with-context), like gh-actions' gh.scm. Arguments go to gcloud as separate words, never
;; through a shell string. gcloud never prompts, pages or colors here.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")

(provide gcloud-capture
         gcloud-async
         gcloud-file-async
         gcloud-key-async
         open-url-async
         tmp-dir)

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

(define ENV
  (string-append "export CLOUDSDK_CORE_DISABLE_PROMPTS=1 CLOUDSDK_CORE_DISABLE_USAGE_REPORTING=true "
                 "CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK=1 CLOUDSDK_CORE_PAGER=cat NO_COLOR=1; "))

;; On failure stderr is printed after stdout so the error can be classified; on success stderr
;; is dropped, so stdout stays clean JSON.
(define SCRIPT
  (string-append "exec 2>/dev/null; "
                 "command -v gcloud >/dev/null || { echo 'gcloud: command not found'; exit 127; }; "
                 ENV
                 "e=$(mktemp 2>/dev/null) || e=/dev/null; "
                 "gcloud \"$@\" 2>\"$e\" </dev/null; rc=$?; "
                 "[ $rc -eq 0 ] || cat \"$e\"; [ \"$e\" = /dev/null ] || rm -f \"$e\"; exit $rc"))

;; `gcloud args...`: (ok? . output).
(define (gcloud-capture args)
  (with-handler
   (lambda (e) (cons #f (to-string e)))
   (let* ([cmd (command "sh" (append (list "-c" SCRIPT "sh") args))]
          [child (Ok->value (spawn-process (with-stdout-piped cmd)))]
          [out (read-port-to-string (child-stdout child))]
          [status (wait child)])
     (cons (and (Ok? status) (equal? (Ok->value status) 0)) out))))

;; Runs on a worker thread, then calls (callback (ok? . output)) on the main thread.
(define (gcloud-async args callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (gcloud-capture args)])
       (hx.with-context (lambda () (callback res)))))))

(define (read-head path)
  (with-handler
   (lambda (_) "")
   (let* ([port (open-input-file path)]
          [text (read-port-to-string port)])
     (close-input-port port)
     (if (> (string-length text) 600) (substring text 0 600) text))))

;; Write the output of `gcloud args...` to the file `out` (logs can be large). The callback gets
;; (ok? . error-text). On failure the file holds the error text.
(define (gcloud-file-async out args callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (with-handler
                 (lambda (e) (cons #f (to-string e)))
                 (let* ([script (string-append "exec 2>/dev/null; out=$1; shift; "
                                               "mkdir -p \"$(dirname \"$out\")\"; "
                                               "command -v gcloud >/dev/null || { echo 'gcloud: command not found' >\"$out\"; exit 127; }; "
                                               ENV
                                               "exec gcloud \"$@\" >\"$out\" 2>&1 </dev/null")]
                        [child (Ok->value (~> (command "sh" (append (list "-c" script "sh" out) args))
                                              with-stdout-piped
                                              spawn-process))]
                        [_ (read-port-to-string (child-stdout child))]
                        [status (wait child)]
                        [ok? (and (Ok? status) (equal? (Ok->value status) 0))])
                   (cons ok? (if ok? "" (read-head out)))))])
       (hx.with-context (lambda () (callback res)))))))

;; Create a service account key file at `out` with `gcloud iam service-accounts keys create`.
;; The file is never overwritten, and it and any new directory are created readable by you only
;; (umask 077). The callback gets (ok? . error-text).
(define (gcloud-key-async out args callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (with-handler
                 (lambda (e) (cons #f (to-string e)))
                 (let* ([script (string-append "exec 2>/dev/null; out=$1; shift; "
                                               "command -v gcloud >/dev/null || { echo 'gcloud: command not found'; exit 127; }; "
                                               "[ -e \"$out\" ] && { echo \"ERROR: $out already exists\"; exit 1; }; "
                                               "umask 077; mkdir -p \"$(dirname \"$out\")\" || exit 1; "
                                               ENV
                                               "e=$(mktemp 2>/dev/null) || e=/dev/null; "
                                               "gcloud iam service-accounts keys create \"$out\" \"$@\" >/dev/null 2>\"$e\" </dev/null; rc=$?; "
                                               "[ $rc -eq 0 ] && chmod 600 \"$out\"; "
                                               "[ $rc -eq 0 ] || cat \"$e\"; [ \"$e\" = /dev/null ] || rm -f \"$e\"; exit $rc")]
                        [child (Ok->value (~> (command "sh" (append (list "-c" script "sh" out) args))
                                              with-stdout-piped
                                              spawn-process))]
                        [text (read-port-to-string (child-stdout child))]
                        [status (wait child)])
                   (cons (and (Ok? status) (equal? (Ok->value status) 0)) text)))])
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
