;; model.scm: pure logic of gh-actions: parsing the JSON of the gh CLI, status icons, relative
;; times, the tree of workflows / runs / jobs / steps, workflow_dispatch inputs and error
;; classification. Nothing here needs Helix, so it is tested headless (tests/run.sh).
;; Part of gh-actions, see gh-actions.scm.

(require "json.scm")

(provide status-info
         active-status?
         any-active?
         parse-iso
         relative-time
         format-duration
         parse-workflows
         parse-runs
         parse-jobs
         parse-secrets
         parse-variables
         parse-environments
         parse-dispatch-inputs
         classify-error
         build-rows
         row-by-key
         default-expanded
         safe-json
         contains-ci?
         run-summary)

;;; --- helpers ---------------------------------------------------------------------------

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

(define (contains-ci? s sub)
  (or (equal? sub "") (and (string-contains? (string-downcase s) (string-downcase sub)) #t)))

(define (->str v)
  (cond [(string? v) v] [(number? v) (number->string v)] [else ""]))

;; Parse JSON text: (cons #t value) or (cons #f message).
(define (safe-json text)
  (with-handler
   (lambda (e) (cons #f (->str (to-string e))))
   (cons #t (json-parse text))))

(define (field obj key) (->str (json-ref obj key "")))

(define (list-of v) (if (list? v) v '()))

;;; --- status ----------------------------------------------------------------------------

(define ACTIVE '("in_progress" "queued" "waiting" "pending" "requested"))

(define (active-status? status) (and (member status ACTIVE) #t))

(define (any-active? runs) (and (pair? (filter (lambda (r) (active-status? (hash-ref r 'status))) runs)) #t))

;; (status-info status conclusion) -> (hash 'icon 'face 'text). Faces: success failure cancelled
;; skipped running queued warning neutral.
(define (status-info status conclusion)
  (cond
    [(equal? status "in_progress") (hash 'icon "●" 'face 'running 'text "in progress")]
    [(member status '("queued" "waiting" "pending" "requested")) (hash 'icon "◌" 'face 'queued 'text status)]
    [(or (equal? status "completed") (equal? status ""))
     (cond
       [(equal? conclusion "success") (hash 'icon "✓" 'face 'success 'text "success")]
       [(member conclusion '("failure" "startup_failure")) (hash 'icon "✗" 'face 'failure 'text "failure")]
       [(equal? conclusion "timed_out") (hash 'icon "✗" 'face 'failure 'text "timed out")]
       [(equal? conclusion "cancelled") (hash 'icon "⊘" 'face 'cancelled 'text "cancelled")]
       [(equal? conclusion "skipped") (hash 'icon "⊖" 'face 'skipped 'text "skipped")]
       [(equal? conclusion "action_required") (hash 'icon "!" 'face 'warning 'text "action required")]
       [(member conclusion '("neutral" "stale")) (hash 'icon "○" 'face 'neutral 'text conclusion)]
       [else (hash 'icon "○" 'face 'neutral 'text (if (equal? conclusion "") "unknown" conclusion))])]
    [else (hash 'icon "?" 'face 'neutral 'text status)]))

;;; --- time ------------------------------------------------------------------------------

(define (digits s from to)
  (let ([n (and (>= (string-length s) to) (string->number (substring s from to)))])
    (and (number? n) n)))

;; Days since 1970-01-01 of a civil date (Howard Hinnant's algorithm).
(define (days-from-civil y m d)
  (let* ([y (if (<= m 2) (- y 1) y)]
         [era (quotient y 400)]
         [yoe (- y (* era 400))]
         [mp (modulo (+ m 9) 12)]
         [doy (+ (quotient (+ (* 153 mp) 2) 5) (- d 1))]
         [doe (+ (* yoe 365) (quotient yoe 4) (- (quotient yoe 100)) doy)])
    (+ (* era 146097) doe -719468)))

;; "2024-01-02T03:04:05Z" -> seconds since the epoch, or #f (also for gh's zero time).
(define (parse-iso s)
  (let ([y (digits s 0 4)] [mo (digits s 5 7)] [d (digits s 8 10)]
        [h (digits s 11 13)] [mi (digits s 14 16)] [se (digits s 17 19)])
    (and y mo d h mi se (> y 1900)
         (+ (* 86400 (days-from-civil y mo d)) (* 3600 h) (* 60 mi) se))))

(define (relative-time iso now)
  (let ([t (parse-iso iso)])
    (if (not t)
        ""
        (let ([d (max 0 (- now t))])
          (cond
            [(< d 45) "just now"]
            [(< d 3600) (string-append (number->string (quotient d 60)) "m ago")]
            [(< d 86400) (string-append (number->string (quotient d 3600)) "h ago")]
            [(< d 1209600) (string-append (number->string (quotient d 86400)) "d ago")]
            [(< d 5184000) (string-append (number->string (quotient d 604800)) "w ago")]
            [(< d 63072000) (string-append (number->string (quotient d 2592000)) "mo ago")]
            [else (string-append (number->string (quotient d 31536000)) "y ago")])))))

(define (two n) (if (< n 10) (string-append "0" (number->string n)) (number->string n)))

(define (format-duration secs)
  (cond
    [(< secs 0) ""]
    [(< secs 60) (string-append (number->string secs) "s")]
    [(< secs 3600) (string-append (number->string (quotient secs 60)) "m " (two (modulo secs 60)) "s")]
    [else (string-append (number->string (quotient secs 3600)) "h " (two (quotient (modulo secs 3600) 60)) "m")]))

;; Duration between two ISO times; for a running item `now` stands for the end.
(define (duration-text started completed now)
  (let ([a (parse-iso started)] [b (or (parse-iso completed) now)])
    (if (and a b) (format-duration (max 0 (- b a))) "")))

;;; --- parsing the gh JSON ---------------------------------------------------------------

(define (parse-workflows v)
  (map (lambda (w) (hash 'id (field w "id") 'name (field w "name") 'path (field w "path") 'state (field w "state")))
       (list-of v)))

(define (parse-runs v)
  (map (lambda (r)
         (hash 'id (field r "databaseId")
               'number (field r "number")
               'title (field r "displayTitle")
               'status (field r "status")
               'conclusion (field r "conclusion")
               'workflow (field r "workflowName")
               'branch (field r "headBranch")
               'event (field r "event")
               'created (field r "createdAt")
               'updated (field r "updatedAt")
               'url (field r "url")))
       (list-of v)))

;; `gh run view --json jobs` -> list of jobs, each with its steps.
(define (parse-jobs v)
  (map (lambda (j)
         (hash 'id (field j "databaseId")
               'name (field j "name")
               'status (field j "status")
               'conclusion (field j "conclusion")
               'started (field j "startedAt")
               'completed (field j "completedAt")
               'url (field j "url")
               'steps (map (lambda (s)
                             (hash 'name (field s "name")
                                   'number (field s "number")
                                   'status (field s "status")
                                   'conclusion (field s "conclusion")
                                   'started (field s "startedAt")
                                   'completed (field s "completedAt")))
                           (list-of (json-ref j "steps" '())))))
       (list-of (json-ref v "jobs" '()))))

;; Secrets never carry their value: gh only returns the name and the update time.
(define (parse-secrets v)
  (map (lambda (s) (hash 'name (field s "name") 'updated (field s "updatedAt"))) (list-of v)))

(define (parse-variables v)
  (map (lambda (s) (hash 'name (field s "name") 'value (field s "value") 'updated (field s "updatedAt")))
       (list-of v)))

;; `gh api repos/{owner}/{repo}/environments`
(define (parse-environments v)
  (map (lambda (e) (hash 'name (field e "name") 'url (field e "html_url")))
       (list-of (json-ref v "environments" '()))))

;;; --- workflow_dispatch inputs ----------------------------------------------------------

(define (indent-of line)
  (let loop ([i 0])
    (if (and (< i (string-length line)) (equal? (string-ref line i) #\space)) (loop (+ i 1)) i)))

(define (unquote-str s)
  (let ([s (trim s)])
    (if (and (>= (string-length s) 2)
             (or (and (starts-with-str? s "\"") (equal? (substring s (- (string-length s) 1) (string-length s)) "\""))
                 (and (starts-with-str? s "'") (equal? (substring s (- (string-length s) 1) (string-length s)) "'"))))
        (substring s 1 (- (string-length s) 1))
        s)))

;; "key: value" -> (cons key value), or #f.
(define (key-value line)
  (let* ([t (trim line)]
         [parts (split-many t ":")])
    (and (pair? parts) (not (starts-with-str? t "#")) (not (starts-with-str? t "- "))
         (cons (trim (car parts)) (unquote-str (string-join (cdr parts) ":"))))))

(define (strip-comment line)
  (let ([parts (split-many line " #")]) (car parts)))

;; The workflow YAML (`gh workflow view --yaml`) to a list of dispatch inputs, or #f when the
;; workflow can't be dispatched. Each input: (hash 'name 'description 'default 'required 'type).
(define (parse-dispatch-inputs yaml)
  (let* ([lines (map strip-comment (split-many yaml "\n"))]
         [flow? (pair? (filter (lambda (l)
                                 (let ([t (trim l)])
                                   (or (starts-with-str? t "on: workflow_dispatch")
                                       (and (starts-with-str? t "on:") (string-contains? t "workflow_dispatch"))
                                       (and (starts-with-str? t "- workflow_dispatch")))))
                               lines))])
    (let find ([ls lines])
      (cond
        [(null? ls) (if flow? '() #f)]
        [(equal? (car (split-many (trim (car ls)) ":")) "workflow_dispatch")
         (let ([base (indent-of (car ls))])
           (let ([body (let take ([r (cdr ls)] [acc '()])
                         (cond
                           [(null? r) (reverse acc)]
                           [(equal? (trim (car r)) "") (take (cdr r) acc)]
                           [(<= (indent-of (car r)) base) (reverse acc)]
                           [else (take (cdr r) (cons (car r) acc))]))])
             (parse-inputs-block body)))]
        [else (find (cdr ls))]))))

(define (parse-inputs-block body)
  (let find ([ls body])
    (cond
      [(null? ls) '()]
      [(equal? (trim (car ls)) "inputs:")
       (let* ([base (indent-of (car ls))]
              [items (let take ([r (cdr ls)] [acc '()])
                       (cond
                         [(null? r) (reverse acc)]
                         [(<= (indent-of (car r)) base) (reverse acc)]
                         [else (take (cdr r) (cons (car r) acc))]))])
         (split-inputs items))]
      [else (find (cdr ls))])))

;; Items: lines of the inputs: map; an input starts at the smallest indent.
(define (split-inputs items)
  (if (null? items)
      '()
      (let ([level (apply min (map indent-of items))])
        (let loop ([r items] [cur #f] [acc '()])
          (cond
            [(null? r) (reverse (if cur (cons (finish-input cur) acc) acc))]
            [(= (indent-of (car r)) level)
             (let ([kv (key-value (car r))])
               (loop (cdr r)
                     (and kv (list (car kv)))
                     (if cur (cons (finish-input cur) acc) acc)))]
            [cur (loop (cdr r) (append cur (list (car r))) acc)]
            [else (loop (cdr r) cur acc)])))))

(define (finish-input lines)
  (let* ([name (car lines)]
         [kvs (filter (lambda (x) x) (map key-value (cdr lines)))]
         [get (lambda (k d) (let ([p (assoc k kvs)]) (if p (cdr p) d)))])
    (hash 'name name
          'description (get "description" "")
          'default (get "default" "")
          'required (equal? (get "required" "false") "true")
          'type (get "type" "string"))))

;;; --- errors ----------------------------------------------------------------------------

(define (first-line s)
  (let ([ls (filter (lambda (l) (not (equal? (trim l) ""))) (split-many s "\n"))])
    (if (pair? ls) (trim (car ls)) "")))

;; Output of a failed gh call -> (cons kind message). Kinds: no-gh auth not-repo network scope
;; other. The message is short and says what to do.
(define (classify-error text)
  (let ([t (string-downcase text)])
    (cond
      [(or (string-contains? t "command not found") (string-contains? t "executable file not found")
           (string-contains? t "exec: gh: not found") (string-contains? t "no such file or directory: gh"))
       (cons 'no-gh "The gh CLI is not installed. Install it from https://cli.github.com")]
      [(or (string-contains? t "gh auth login") (string-contains? t "not logged in")
           (string-contains? t "http 401") (string-contains? t "bad credentials")
           (string-contains? t "authentication required"))
       (cons 'auth "Not logged in to GitHub. Run `gh auth login` in a terminal, then press r")]
      [(or (string-contains? t "not a git repository") (string-contains? t "no git remotes")
           (string-contains? t "none of the git remotes") (string-contains? t "could not determine base repo")
           (string-contains? t "unable to determine")
           (string-contains? t "could not resolve to a repository") (string-contains? t "http 404"))
       (cons 'not-repo "Not a GitHub repository (no remote found, or no access). Open a file inside a cloned repo")]
      [(or (string-contains? t "error connecting") (string-contains? t "dial tcp") (string-contains? t "no such host")
           (string-contains? t "i/o timeout") (string-contains? t "network is unreachable")
           (string-contains? t "tls handshake"))
       (cons 'network "No network: cannot reach api.github.com")]
      [(or (string-contains? t "http 403") (string-contains? t "resource not accessible")
           (string-contains? t "missing required scope") (string-contains? t "admin rights")
           (string-contains? t "must have admin"))
       (cons 'scope "Not allowed: the token lacks a scope (needs repo and workflow) or you lack admin rights")]
      [else (cons 'other (let ([l (first-line text)]) (if (equal? l "") "gh failed" l)))])))

;;; --- the tree --------------------------------------------------------------------------

(define SECTIONS '("workflows" "secrets" "variables" "environments"))

;; Keys of the nodes that start expanded: the four sections.
(define (default-expanded) (map (lambda (s) (string-append "sec:" s)) SECTIONS))

(define (make-row kind key depth label detail face icon open data)
  (hash 'kind kind 'key key 'depth depth 'label label 'detail detail 'face face 'icon icon 'open open 'data data))

(define (row-by-key rows key)
  (let loop ([rs rows] [i 0])
    (cond [(null? rs) #f]
          [(equal? (hash-ref (car rs) 'key) key) i]
          [else (loop (cdr rs) (+ i 1))])))

(define (run-detail run now)
  (string-join
   (filter (lambda (s) (not (equal? s "")))
           (list (hash-ref run 'branch) (relative-time (hash-ref run 'created) now)))
   " · "))

(define (run-label run)
  (string-append "#" (hash-ref run 'number) " " (hash-ref run 'title)))

(define (step-rows run job steps depth expanded now)
  (let ([run-id (hash-ref run 'id)])
  (map (lambda (s)
         (let ([info (status-info (hash-ref s 'status) (hash-ref s 'conclusion))])
           (make-row 'step (string-append "step:" run-id ":" (hash-ref job 'id) ":" (hash-ref s 'number)) depth
                     (hash-ref s 'name)
                     (duration-text (hash-ref s 'started) (hash-ref s 'completed) now)
                     (hash-ref info 'face) (hash-ref info 'icon) 'leaf
                     (hash 'step s 'job job 'run run))))
       steps)))

(define (job-rows run jobs depth expanded now)
  (let ([run-id (hash-ref run 'id)])
    (apply append
           (map (lambda (j)
                  (let* ([info (status-info (hash-ref j 'status) (hash-ref j 'conclusion))]
                         [key (string-append "job:" run-id ":" (hash-ref j 'id))]
                         [steps (hash-ref j 'steps)]
                         [open? (and (member key expanded) #t)])
                    (cons (make-row 'job key depth (hash-ref j 'name)
                                    (duration-text (hash-ref j 'started) (hash-ref j 'completed) now)
                                    (hash-ref info 'face) (hash-ref info 'icon)
                                    (if (null? steps) 'leaf open?)
                                    (hash 'job j 'run run))
                          (if open? (step-rows run j steps (+ depth 1) expanded now) '()))))
                jobs))))

(define (run-rows run depth expanded jobs-by-run now)
  (let* ([info (status-info (hash-ref run 'status) (hash-ref run 'conclusion))]
         [key (string-append "run:" (hash-ref run 'id))]
         [open? (and (member key expanded) #t)]
         [jobs (hash-try-get jobs-by-run (hash-ref run 'id))])
    (cons (make-row 'run key depth (run-label run) (run-detail run now)
                    (hash-ref info 'face) (hash-ref info 'icon) open? (hash 'run run))
          (cond
            [(not open?) '()]
            [(not jobs) (list (make-row 'empty (string-append key ":loading") (+ depth 1) "loading jobs…" "" 'neutral "" 'leaf #f))]
            [else (job-rows run jobs (+ depth 1) expanded now)]))))

(define (section-row name title count face open? error)
  (make-row 'section (string-append "sec:" name) 0 title
            (cond [error ""] [else (number->string count)])
            face "" open? (hash 'section name 'error error)))

(define (note-row key depth text face)
  (make-row 'empty key depth text "" face "" 'leaf #f))

;; The visible rows of the whole panel.
;; m: (hash 'workflows 'runs 'jobs 'secrets 'variables 'envs 'now 'errors) where 'jobs maps a
;; run id to its jobs and 'errors maps a section name to a message (or is missing).
(define (build-rows m expanded needle)
  (let* ([now (hash-ref m 'now)]
         [errors (hash-ref m 'errors)]
         [err-of (lambda (s) (hash-try-get errors s))]
         [loaded (hash-ref m 'loaded)]
         [loaded? (lambda (s) (and (hash-try-get loaded s) #t))]
         [open? (lambda (s) (and (member (string-append "sec:" s) expanded) #t))]
         [match? (lambda (s) (contains-ci? s needle))]
         [runs (hash-ref m 'runs)]
         [jobs-by-run (hash-ref m 'jobs)]
         [workflows (hash-ref m 'workflows)]
         [wf-names (map (lambda (w) (hash-ref w 'name)) workflows)]
         ;; runs of workflows that are no longer listed (deleted files) go under their name
         [orphan-names (let loop ([rs runs] [acc '()])
                         (cond [(null? rs) (reverse acc)]
                               [(or (member (hash-ref (car rs) 'workflow) wf-names)
                                    (member (hash-ref (car rs) 'workflow) acc))
                                (loop (cdr rs) acc)]
                               [else (loop (cdr rs) (cons (hash-ref (car rs) 'workflow) acc))]))]
         [groups (append (map (lambda (w) (cons w (hash-ref w 'name))) workflows)
                         (map (lambda (n) (cons #f n)) orphan-names))])
    (append
     ;; Workflows > runs > jobs > steps
     (list (section-row "workflows" "Workflows" (length groups) 'neutral (open? "workflows") (err-of "workflows")))
     (cond
       [(not (open? "workflows")) '()]
       [(err-of "workflows") (list (note-row "note:workflows" 1 (err-of "workflows") 'failure))]
       [(and (null? groups) (loaded? "workflows")) (list (note-row "note:workflows" 1 "No workflows" 'neutral))]
       [(null? groups) (list (note-row "note:workflows" 1 "loading…" 'neutral))]
       [else
        (apply append
               (map (lambda (g)
                      (let* ([wf (car g)]
                             [name (cdr g)]
                             [wruns (filter (lambda (r) (equal? (hash-ref r 'workflow) name)) runs)]
                             [shown (filter (lambda (r) (or (match? name) (match? (run-label r)) (match? (hash-ref r 'branch)))) wruns)]
                             [key (string-append "wf:" (if wf (hash-ref wf 'id) name))]
                             [open-wf? (and (member key expanded) #t)]
                             [latest (and (pair? wruns) (car wruns))]
                             [info (if latest
                                       (status-info (hash-ref latest 'status) (hash-ref latest 'conclusion))
                                       (hash 'icon "○" 'face 'neutral))]
                             [disabled? (and wf (not (equal? (hash-ref wf 'state) "active")))])
                        (if (not (or (match? name) (pair? shown)))
                            '()
                            (cons (make-row 'workflow key 1 name
                                            (cond [disabled? "disabled"]
                                                  [(null? wruns) "no runs"]
                                                  [else (string-append (number->string (length wruns)) (if (= (length wruns) 1) " run" " runs"))])
                                            (if disabled? 'skipped (hash-ref info 'face))
                                            (hash-ref info 'icon) open-wf?
                                            (hash 'workflow wf 'name name))
                                  (if open-wf?
                                      (apply append (map (lambda (r) (run-rows r 2 expanded jobs-by-run now))
                                                         (if (match? name) wruns shown)))
                                      '())))))
                    groups))])
     ;; Secrets
     (list (section-row "secrets" "Secrets" (length (hash-ref m 'secrets)) 'neutral (open? "secrets") (err-of "secrets")))
     (cond
       [(not (open? "secrets")) '()]
       [(err-of "secrets") (list (note-row "note:secrets" 1 (err-of "secrets") 'failure))]
       [(and (null? (hash-ref m 'secrets)) (loaded? "secrets")) (list (note-row "note:secrets" 1 "No secrets (a to add)" 'neutral))]
       [else
        (map (lambda (s)
               (make-row 'secret (string-append "secret:" (hash-ref s 'name)) 1 (hash-ref s 'name)
                         (let ([t (relative-time (hash-ref s 'updated) now)]) (if (equal? t "") "" (string-append "updated " t)))
                         'neutral "◆" 'leaf (hash 'secret s)))
             (filter (lambda (s) (match? (hash-ref s 'name))) (hash-ref m 'secrets)))])
     ;; Variables
     (list (section-row "variables" "Variables" (length (hash-ref m 'variables)) 'neutral (open? "variables") (err-of "variables")))
     (cond
       [(not (open? "variables")) '()]
       [(err-of "variables") (list (note-row "note:variables" 1 (err-of "variables") 'failure))]
       [(and (null? (hash-ref m 'variables)) (loaded? "variables")) (list (note-row "note:variables" 1 "No variables (a to add)" 'neutral))]
       [else
        (map (lambda (v)
               (make-row 'variable (string-append "var:" (hash-ref v 'name)) 1 (hash-ref v 'name)
                         (hash-ref v 'value) 'neutral "=" 'leaf (hash 'variable v)))
             (filter (lambda (v) (match? (hash-ref v 'name))) (hash-ref m 'variables)))])
     ;; Environments
     (list (section-row "environments" "Environments" (length (hash-ref m 'envs)) 'neutral (open? "environments") (err-of "environments")))
     (cond
       [(not (open? "environments")) '()]
       [(err-of "environments") (list (note-row "note:environments" 1 (err-of "environments") 'failure))]
       [(and (null? (hash-ref m 'envs)) (loaded? "environments")) (list (note-row "note:environments" 1 "No environments" 'neutral))]
       [else
        (map (lambda (e)
               (make-row 'env (string-append "env:" (hash-ref e 'name)) 1 (hash-ref e 'name) "" 'neutral "◈" 'leaf (hash 'env e)))
             (filter (lambda (e) (match? (hash-ref e 'name))) (hash-ref m 'envs)))]))))

;; "2 running, 1 failed" for the header, from the latest run of each workflow.
(define (run-summary runs)
  (let* ([count (lambda (face) (length (filter (lambda (r)
                                                  (equal? (hash-ref (status-info (hash-ref r 'status) (hash-ref r 'conclusion)) 'face) face))
                                                runs)))]
         [parts (filter (lambda (p) (> (car p) 0))
                        (list (cons (count 'running) "running") (cons (count 'queued) "queued")
                              (cons (count 'failure) "failed") (cons (count 'success) "passed")))])
    (string-join (map (lambda (p) (string-append (number->string (car p)) " " (cdr p))) parts) ", ")))
