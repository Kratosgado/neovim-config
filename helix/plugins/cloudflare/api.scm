;; api.scm: calling the Cloudflare API with curl, off the main thread.
;; Part of cloudflare, see cloudflare.scm.
;;
;; The token comes from CLOUDFLARE_API_TOKEN, else from the token file. It reaches curl as a
;; config line on curl's stdin, so it never appears in a command line (ps) or a message. A
;; request body (which can hold a secret value) goes to the script on stdin and to curl from a
;; file only you can read, removed right after. Workers only read their arguments; the callback
;; runs back on the main thread (hx.with-context), like gcp's gcloud.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")

(provide API-BASE
         api-capture
         api-async
         open-url-async
         write-file!
         tmp-dir)

(define API-BASE "https://api.cloudflare.com/client/v4")

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; $1 token file, $2 method, $3 URL, $4 1 when a body comes on stdin, $5 how to send the body:
;; "json", "merge" (a JSON merge patch), or "form:FIELD" for a multipart form with the JSON in the
;; part FIELD (Worker settings).
;; stdout: the response body, a newline and the HTTP status (000 when there was no response,
;; with the reason before it).
(define SCRIPT
  (string-append
   "exec 2>/dev/null; file=$1; method=$2; url=$3; hasbody=$4; kind=$5; "
   "command -v curl >/dev/null || { printf 'curl: command not found\\n000'; exit 0; }; "
   "tok=${CLOUDFLARE_API_TOKEN:-}; "
   "if [ -z \"$tok\" ] && [ -r \"$file\" ]; then tok=$(tr -d ' \\t\\r\\n' <\"$file\"); fi; "
   "[ -n \"$tok\" ] || { printf 'cf: no api token\\n000'; exit 0; }; "
   "case $tok in *[!A-Za-z0-9_.-]*) printf 'cf: bad api token\\n000'; exit 0;; esac; "
   "umask 077; export TMPDIR=${XDG_RUNTIME_DIR:-/tmp}; "
   "o=$(mktemp) && e=$(mktemp) || { printf 'cf: mktemp failed\\n000'; exit 0; }; b=; "
   "if [ \"$hasbody\" = 1 ]; then b=$(mktemp) || exit 1; cat >\"$b\"; else cat >/dev/null; fi; "
   "set -- -sS -K - -X \"$method\" --connect-timeout 10 --max-time 60 -H 'Accept: application/json' "
   "-w '\\n%{http_code}' -o \"$o\"; "
   "if [ -n \"$b\" ]; then case $kind in "
   "form:*) set -- \"$@\" -F \"${kind#form:}=<$b;type=application/json\";; "
   "merge) set -- \"$@\" -H 'Content-Type: application/merge-patch+json' --data-binary @\"$b\";; "
   "*) set -- \"$@\" -H 'Content-Type: application/json' --data-binary @\"$b\";; esac; fi; "
   "printf 'header = \"Authorization: Bearer %s\"\\n' \"$tok\" | curl \"$@\" \"$url\" >>\"$o.w\" 2>\"$e\"; rc=$?; "
   "if [ $rc -eq 0 ]; then cat \"$o\" \"$o.w\"; else printf 'curl: %s\\n000' \"$(head -c 300 \"$e\")\"; fi; "
   "rm -f \"$o\" \"$o.w\" \"$e\" ${b:+\"$b\"}"))

(define (expand-home p)
  (if (and (>= (string-length p) 2) (equal? (substring p 0 2) "~/"))
      (string-append (with-handler (lambda (_) "") (env-var "HOME")) (substring p 1 (string-length p)))
      p))

;; Split "body\nCODE" into (cons code body). The code is 0 when there was no response.
(define (split-status out)
  (let loop ([i (- (string-length out) 1)])
    (cond
      [(< i 0) (cons 0 out)]
      [(equal? (string-ref out i) #\newline)
       (let ([n (string->number (substring out (+ i 1) (string-length out)))])
         (cons (if (number? n) n 0) (substring out 0 i)))]
      [else (loop (- i 1))])))

;; `method` `url` with `body` (a string or #f) sent as `kind` ("json" or "form:FIELD"):
;; (cons http-status body-text).
(define (api-capture token-file method url body kind)
  (with-handler
   (lambda (e) (cons 0 (string-append "cf: " (to-string e))))
   (let* ([cmd (command "sh" (list "-c" SCRIPT "sh" (expand-home token-file) method url (if body "1" "0") kind))]
          [child (Ok->value (spawn-process (with-stdout-piped (with-stdin-piped cmd))))])
     (let ([in (child-stdin child)])
       (when body (write-string body in))
       (close-output-port in))
     (let* ([out (read-port-to-string (child-stdout child))]
            [_ (wait child)])
       (split-status out)))))

;; Runs on a worker thread, then calls (callback (status . body)) on the main thread.
;; `path` is relative to API-BASE ("/accounts").
(define (api-async token-file method path body kind callback)
  (spawn-native-thread
   (lambda ()
     (let ([res (api-capture token-file method (string-append API-BASE path) body kind)])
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

;; Write `text` to `path`, creating its directory: #t or an error message.
(define (write-file! path text)
  (with-handler
   (lambda (e) (to-string e))
   (begin
     (let ([dir (parent-name path)])
       (when (and dir (not (path-exists? dir))) (create-directory! dir)))
     ;; open-output-file doesn't truncate
     (when (path-exists? path) (delete-file! path))
     (let ([port (open-output-file path)])
       (write-string text port)
       (close-output-port port))
     #t)))
