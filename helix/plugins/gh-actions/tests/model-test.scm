;; Headless tests for model.scm. Run: plugins/gh-actions/tests/run.sh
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

(define (read-fixture name)
  (let* ([port (open-input-file (string-append "fixtures/" name))]
         [text (read-port-to-string port)])
    (close-input-port port)
    text))

(define (json-fixture name)
  (let ([r (safe-json (read-fixture name))])
    (if (car r) (cdr r) (error (string-append "bad fixture " name)))))

(define NOW 1715342400) ; 2024-05-10T12:00:00Z

;;; --- status mapping ---
(define (face s c) (hash-ref (status-info s c) 'face))
(define (icon s c) (hash-ref (status-info s c) 'icon))
(check "success" (list (icon "completed" "success") (face "completed" "success")) '("✓" success))
(check "failure" (list (icon "completed" "failure") (face "completed" "failure")) '("✗" failure))
(check "timed out is a failure" (face "completed" "timed_out") 'failure)
(check "cancelled" (face "completed" "cancelled") 'cancelled)
(check "skipped" (face "completed" "skipped") 'skipped)
(check "in progress" (list (icon "in_progress" "") (face "in_progress" "")) '("●" running))
(check "queued" (face "queued" "") 'queued)
(check "waiting is queued" (face "waiting" "") 'queued)
(check "action required" (face "completed" "action_required") 'warning)
(check "unknown conclusion" (face "completed" "weird") 'neutral)
(check "active" (list (active-status? "in_progress") (active-status? "queued") (active-status? "completed")) '(#t #t #f))

;;; --- time ---
(check "parse-iso epoch" (parse-iso "1970-01-02T00:00:00Z") 86400)
(check "parse-iso leap year" (parse-iso "2000-03-01T00:00:00Z") 951868800)
(check "parse-iso now" (parse-iso "2024-05-10T12:00:00Z") NOW)
(check "parse-iso zero time" (parse-iso "0001-01-01T00:00:00Z") #f)
(check "parse-iso junk" (parse-iso "nope") #f)
(check "relative just now" (relative-time "2024-05-10T11:59:50Z" NOW) "just now")
(check "relative minutes" (relative-time "2024-05-10T11:55:00Z" NOW) "5m ago")
(check "relative hours" (relative-time "2024-05-10T09:00:00Z" NOW) "3h ago")
(check "relative days" (relative-time "2024-05-01T12:00:00Z" NOW) "9d ago")
(check "relative weeks" (relative-time "2024-04-01T12:00:00Z" NOW) "5w ago")
(check "relative months" (relative-time "2023-12-01T12:00:00Z" NOW) "5mo ago")
(check "relative years" (relative-time "2020-05-10T12:00:00Z" NOW) "4y ago")
(check "relative empty" (relative-time "" NOW) "")
(check "duration s" (format-duration 45) "45s")
(check "duration m" (format-duration 125) "2m 05s")
(check "duration h" (format-duration 3720) "1h 02m")

;;; --- parsing ---
(define workflows (parse-workflows (json-fixture "workflows.json")))
(check "workflows" (map (lambda (w) (list (hash-ref w 'id) (hash-ref w 'name) (hash-ref w 'state))) workflows)
       '(("1001" "CI" "active") ("1002" "Release" "active") ("1003" "Nightly" "disabled_manually")))
(check "workflow path" (hash-ref (car workflows) 'path) ".github/workflows/ci.yml")

(define runs (parse-runs (json-fixture "runs.json")))
(check "runs count" (length runs) 4)
(check "run fields" (map (lambda (k) (hash-ref (car runs) k)) '(id number title status workflow branch event url))
       '("9003" "31" "feat: add panel" "in_progress" "CI" "main" "push" "https://github.com/o/r/actions/runs/9003"))
(check "any active" (any-active? runs) #t)
(check "none active" (any-active? (cdr runs)) #f)
(check "run summary" (run-summary runs) "1 running, 1 failed, 1 passed")

(define jobs (parse-jobs (json-fixture "run-jobs.json")))
(check "jobs" (map (lambda (j) (list (hash-ref j 'id) (hash-ref j 'name) (length (hash-ref j 'steps)))) jobs)
       '(("7001" "build" 3) ("7002" "lint" 0)))
(check "step fields" (let ([s (cadr (hash-ref (car jobs) 'steps))]) (list (hash-ref s 'name) (hash-ref s 'number) (hash-ref s 'conclusion)))
       '("Run tests" "2" "failure"))
(check "jobs of garbage" (parse-jobs (hash)) '())

(define secrets (parse-secrets (json-fixture "secrets.json")))
(check "secrets" (map (lambda (s) (hash-ref s 'name)) secrets) '("DEPLOY_KEY" "NPM_TOKEN"))
(check "secrets have no value" (hash-contains? (car secrets) 'value) #f)
(define variables (parse-variables (json-fixture "variables.json")))
(check "variables" (map (lambda (v) (list (hash-ref v 'name) (hash-ref v 'value))) variables)
       '(("NODE_VERSION" "20") ("REGION" "eu-west-1")))
(define envs (parse-environments (json-fixture "environments.json")))
(check "environments" (map (lambda (e) (hash-ref e 'name)) envs) '("production" "staging"))
(check "safe-json bad" (car (safe-json "not json {")) #f)
(check "safe-json ok" (car (safe-json "[1]")) #t)

;;; --- dispatch inputs ---
(define inputs (parse-dispatch-inputs (read-fixture "dispatch.yml")))
(check "dispatch input names" (map (lambda (i) (hash-ref i 'name)) inputs) '("version" "dry_run" "env"))
(check "dispatch version" (let ([i (car inputs)]) (list (hash-ref i 'default) (hash-ref i 'required) (hash-ref i 'description)))
       '("1.0.0" #t "Version to release"))
(check "dispatch type" (hash-ref (cadr inputs) 'type) "boolean")
(check "dispatch default" (hash-ref (cadr inputs) 'default) "false")
(check "no workflow_dispatch" (parse-dispatch-inputs (read-fixture "no-dispatch.yml")) #f)
(check "bare workflow_dispatch" (parse-dispatch-inputs (read-fixture "bare-dispatch.yml")) '())

;;; --- error classification ---
(define (kind text) (car (classify-error text)))
(check "unauthenticated" (kind (read-fixture "unauth.txt")) 'auth)
(check "http 401" (kind "gh: Bad credentials (HTTP 401)") 'auth)
(check "not a repo" (kind "fatal: not a git repository (or any of the parent directories): .git") 'not-repo)
(check "no remotes" (kind "no git remotes found") 'not-repo)
(check "404" (kind "gh: Not Found (HTTP 404)") 'not-repo)
(check "network" (kind "error connecting to api.github.com") 'network)
(check "dial" (kind "Get \"https://api.github.com\": dial tcp: lookup api.github.com: no such host") 'network)
(check "scope" (kind "HTTP 403: Resource not accessible by personal access token") 'scope)
(check "no gh" (kind "sh: line 1: gh: command not found") 'no-gh)
(check "other" (classify-error "\nboom happened\nmore") (cons 'other "boom happened"))
(check "auth hint" (string-contains? (cdr (classify-error (read-fixture "unauth.txt"))) "gh auth login") #t)

;;; --- tree ---
(define (model-with . extra)
  (let loop ([m (hash 'workflows workflows 'runs runs 'jobs (hash) 'secrets secrets 'variables variables 'envs envs
                      'now NOW 'errors (hash) 'loaded (hash "workflows" #t "secrets" #t "variables" #t "environments" #t))]
             [e extra])
    (if (null? e) m (loop (hash-insert m (car e) (cadr e)) (cddr e)))))

(define (labels rows) (map (lambda (r) (hash-ref r 'label)) rows))
(define (keys rows) (map (lambda (r) (hash-ref r 'key)) rows))
(define EXP (default-expanded))

(define rows1 (build-rows (model-with) EXP ""))
(check "collapsed workflows" (labels rows1)
       '("Workflows" "CI" "Release" "Nightly" "Removed workflow"
         "Secrets" "DEPLOY_KEY" "NPM_TOKEN"
         "Variables" "NODE_VERSION" "REGION"
         "Environments" "production" "staging"))
(check "row kinds" (map (lambda (r) (hash-ref r 'kind)) (list-tail rows1 0 ) )
       '(section workflow workflow workflow workflow section secret secret section variable variable section env env))
(check "workflow icon follows latest run" (list (hash-ref (cadr rows1) 'icon) (hash-ref (cadr rows1) 'face)) '("●" running))
(check "disabled workflow" (list (hash-ref (cadddr rows1) 'face) (hash-ref (cadddr rows1) 'detail)) '(skipped "disabled"))
(check "workflow detail counts runs" (hash-ref (cadr rows1) 'detail) "2 runs")
(check "section counts" (hash-ref (car rows1) 'detail) "4")
(check "variable shows value" (hash-ref (list-ref rows1 9) 'detail) "20")
(check "secret detail has no value" (hash-ref (list-ref rows1 6) 'detail) "updated 1d ago")

(define rows2 (build-rows (model-with) (cons "wf:1001" EXP) ""))
(check "expanded workflow shows runs" (list (list-ref (keys rows2) 2) (list-ref (keys rows2) 3)) '("run:9003" "run:9002"))
(check "run label" (hash-ref (list-ref rows2 2) 'label) "#31 feat: add panel")
(check "run detail" (hash-ref (list-ref rows2 2) 'detail) "main · 2m ago")
(check "run depth" (hash-ref (list-ref rows2 2) 'depth) 2)

(define rows3 (build-rows (model-with) (append '("wf:1001" "run:9002") EXP) ""))
(check "expanded run without jobs loaded" (hash-ref (list-ref rows3 4) 'kind) 'empty)
(define jobs-map (hash "9002" jobs))
(define rows4 (build-rows (model-with 'jobs jobs-map) (append '("wf:1001" "run:9002") EXP) ""))
(check "jobs under the run" (list (list-ref (labels rows4) 4) (list-ref (labels rows4) 5)) '("build" "lint"))
(check "job duration" (hash-ref (list-ref rows4 4) 'detail) "2m 30s")
(check "running job" (hash-ref (list-ref rows4 5) 'face) 'running)
(check "job without steps is a leaf" (hash-ref (list-ref rows4 5) 'open) 'leaf)
(check "collapsed job" (hash-ref (list-ref rows4 4) 'open) #f)
(define rows5 (build-rows (model-with 'jobs jobs-map) (append '("wf:1001" "run:9002" "job:9002:7001") EXP) ""))
(check "steps under the job" (list-ref (labels rows5) 5) "Set up job")
(check "failed step" (hash-ref (list-ref rows5 6) 'face) 'failure)
(check "step key" (hash-ref (list-ref rows5 6) 'key) "step:9002:7001:2")
(check "row-by-key" (row-by-key rows5 "step:9002:7001:2") 6)
(check "row-by-key missing" (row-by-key rows5 "nope") #f)

(define rows6 (build-rows (model-with) EXP "flaky"))
(check "filter keeps matching workflow only" (list-ref (labels rows6) 1) "CI")
(check "filter drops others" (length (filter (lambda (r) (equal? (hash-ref r 'kind) 'workflow)) rows6)) 1)
(check "filter hides secrets" (length (filter (lambda (r) (equal? (hash-ref r 'kind) 'secret)) rows6)) 0)
(define rows7 (build-rows (model-with) EXP "npm"))
(check "filter secret by name" (map (lambda (r) (hash-ref r 'label)) (filter (lambda (r) (equal? (hash-ref r 'kind) 'secret)) rows7)) '("NPM_TOKEN"))

(define rows8 (build-rows (model-with 'errors (hash "secrets" "Not allowed: admin rights")) EXP ""))
(check "section error" (list (list-ref (labels rows8) 5) (list-ref (labels rows8) 6)) '("Secrets" "Not allowed: admin rights"))
(define rows9 (build-rows (model-with) (list "sec:workflows") ""))
(check "collapsed sections" (labels rows9) '("Workflows" "CI" "Release" "Nightly" "Removed workflow" "Secrets" "Variables" "Environments"))
(define rows10 (build-rows (model-with 'secrets '() 'variables '()) EXP ""))
(check "empty secrets note" (list-ref (labels rows10) 6) "No secrets (a to add)")

(if (> failures 0) (error "tests failed") (displayln "all passed"))
