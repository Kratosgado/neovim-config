;; actions.scm: what the panel does: load the data with gh, expand nodes, show logs, re-run,
;; cancel, dispatch, and manage secrets and variables. gh runs on worker threads (gh.scm).
;; Part of gh-actions, see gh-actions.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require-builtin steel/time)
(require "model.scm")
(require "state.scm")
(require "gh.scm")

(provide message!
         visible-rows
         current-row
         move!
         ask!
         ask-input!
         refresh-all!
         refresh-runs!
         toggle-row!
         collapse-row!
         jump-to-key!
         jump-section!
         row-run
         latest-run
         show-logs!
         rerun!
         cancel-run!
         delete-run!
         open-web!
         copy-row!
         copy-id!
         dispatch-row!
         toggle-workflow!
         new-secret!
         update-secret!
         new-variable!
         update-variable!
         delete-row!
         view-variable!
         section-of-row
         schedule-tick!)

;;; --- small helpers ---------------------------------------------------------------------

(define (message! level text)
  (set-box! *message* (cons level text))
  (if (equal? level 'error) (set-error! text) (set-status! text)))

(define (now) (current-second))

(define (file-parent path)
  (let ([parts (split-many path "/")])
    (if (< (length parts) 2) "." (string-join (reverse (cdr (reverse parts))) "/"))))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

;; Where gh runs: the focused file's directory (a repository's checkout), else the workspace. The
;; scratch log files of this plugin don't count.
(define (resolve-dir)
  (let* ([path (with-handler (lambda (_) #f) (editor-document->path (editor->doc-id (editor-focus))))]
         [dir (and (string? path) (file-parent path))])
    (cond
      [(and dir (path-exists? dir) (not (starts-with-str? dir (tmp-dir)))) dir]
      [(unbox *root*) (unbox *root*)]
      [else (helix-find-workspace)])))

(define (root-dir) (or (unbox *root*) (resolve-dir)))

(define (error-text res) (cdr (classify-error (cdr res))))

(define (model)
  (hash 'workflows (unbox *workflows*)
        'runs (unbox *runs*)
        'jobs (unbox *jobs*)
        'secrets (unbox *secrets*)
        'variables (unbox *variables*)
        'envs (unbox *envs*)
        'now (now)
        'errors (unbox *errors*)
        'loaded (unbox *loaded*)))

;; Panel rows with the filter applied.
(define (visible-rows) (build-rows (model) (unbox *expanded*) (unbox *filter*)))

(define (current-row rows)
  (and (pair? rows) (list-ref rows (max 0 (min (unbox *cursor*) (- (length rows) 1))))))

(define (move! d count)
  (set-box! *cursor* (max 0 (min (- count 1) (+ (unbox *cursor*) d)))))

;; A confirmation prompt: `action` runs on y / enter.
(define (ask! message action)
  (set-box! *confirm* (hash 'message message 'action action))
  (set-box! *mode* 'confirm))

;; A bottom-row text prompt; `submit` gets the text on enter. With secret? the text is masked.
(define (ask-input! label initial secret? submit)
  (set-box! *input-spec* (hash 'label label 'secret? secret? 'submit submit))
  (set-box! *input-text* initial)
  (set-box! *input-caret* (string-length initial))
  (set-box! *focused?* #t)
  (set-box! *mode* 'input))

(define (set-add xs x) (if (member x xs) xs (cons x xs)))
(define (set-remove xs x) (filter (lambda (y) (not (equal? y x))) xs))

;;; --- loading ---------------------------------------------------------------------------

(define RUN-FIELDS "databaseId,displayTitle,status,conclusion,workflowName,headBranch,event,createdAt,updatedAt,url,number")

;; (list args parse store!) of a section.
(define (section-spec name)
  (cond
    [(equal? name "workflows")
     (list (list "workflow" "list" "--all" "--limit" "100" "--json" "id,name,path,state")
           parse-workflows
           (lambda (v) (set-box! *workflows* v)))]
    [(equal? name "runs")
     (list (list "run" "list" "--limit" "40" "--json" RUN-FIELDS)
           parse-runs
           (lambda (v) (set-box! *runs* v)))]
    [(equal? name "secrets")
     (list (list "secret" "list" "--json" "name,updatedAt")
           parse-secrets
           (lambda (v) (set-box! *secrets* v)))]
    [(equal? name "variables")
     (list (list "variable" "list" "--json" "name,value,updatedAt")
           parse-variables
           (lambda (v) (set-box! *variables* v)))]
    [else
     (list (list "api" "repos/{owner}/{repo}/environments")
           parse-environments
           (lambda (v) (set-box! *envs* v)))]))

;; The section a loader name belongs to in the tree (runs live under workflows).
(define (tree-section name) (if (equal? name "runs") "workflows" name))

(define (set-error-for! section text)
  (set-box! *errors* (hash-insert (unbox *errors*) section text)))

(define (clear-error-for! section)
  (set-box! *errors* (hash-insert (unbox *errors*) section #f)))

(define (mark-loaded! section)
  (set-box! *loaded* (hash-insert (unbox *loaded*) section #t)))

(define (clamp-cursor!)
  (set-box! *cursor* (max 0 (min (unbox *cursor*) (- (length (visible-rows)) 1)))))

(define (section-result! name res)
  (let* ([spec (section-spec name)]
         [section (tree-section name)])
    (cond
      [(car res)
       (let ([parsed (safe-json (cdr res))])
         (if (car parsed)
             (begin ((list-ref spec 2) ((list-ref spec 1) (cdr parsed)))
                    (clear-error-for! section))
             (set-error-for! section "unexpected output from gh")))]
      [else
       (let ([c (classify-error (cdr res))])
         (if (member (car c) '(no-gh auth network not-repo))
             (set-box! *fatal* c)
             (set-error-for! section (cdr c))))])
    (mark-loaded! section)))

(define (load-section! g dir name)
  (let ([spec (section-spec name)])
    (set-box! *loading* (+ 1 (unbox *loading*)))
    (gh-async dir (car spec) #f
              (lambda (res)
                (when (equal? g (unbox *gen*))
                  (set-box! *loading* (max 0 (- (unbox *loading*) 1)))
                  (keep-cursor! (lambda () (section-result! name res)))
                  (when (equal? name "runs") (reload-expanded-jobs!))
                  (when (= 0 (unbox *loading*)) (after-load!))
                  (helix.redraw))))))

;; Jobs of one run, for the expanded run nodes.
(define (load-jobs! id)
  (let ([dir (root-dir)])
    (gh-async dir (list "run" "view" id "--json" "jobs") #f
              (lambda (res)
                (cond
                  [(car res)
                   (let ([parsed (safe-json (cdr res))])
                     (when (car parsed)
                       (set-box! *jobs* (hash-insert (unbox *jobs*) id (parse-jobs (cdr parsed))))))]
                  [else (message! 'error (string-append "gh-actions: " (error-text res)))])
                (helix.redraw)))))

;; Ids of the runs whose node is expanded.
(define (expanded-run-ids)
  (map (lambda (k) (substring k 4 (string-length k)))
       (filter (lambda (k) (and (starts-with-str? k "run:") (not (string-contains? k "loading"))))
               (unbox *expanded*))))

(define (reload-expanded-jobs!)
  (let ([ids (map (lambda (r) (hash-ref r 'id)) (unbox *runs*))])
    (for-each load-jobs! (filter (lambda (id) (member id ids)) (expanded-run-ids)))))

(define (after-load!)
  (when (unbox *jump*)
    (jump-to-key! (unbox *jump*))
    (set-box! *jump* #f))
  (clamp-cursor!)
  (schedule-tick!))

;; Run `thunk` (which changes the data) and keep the cursor on the same row.
(define (keep-cursor! thunk)
  (let* ([row (current-row (visible-rows))]
         [key (and row (hash-ref row 'key))])
    (thunk)
    (let ([i (and key (row-by-key (visible-rows) key))])
      (when i (set-box! *cursor* i)))))

;; Everything: the repository first (it tells whether gh works here), then every section.
(define (refresh-all! then)
  (let ([g (+ 1 (unbox *gen*))]
        [dir (resolve-dir)])
    (set-box! *gen* g)
    (set-box! *root* dir)
    (set-box! *loading* 1)
    (gh-async dir (list "repo" "view" "--json" "nameWithOwner,url,defaultBranchRef") #f
              (lambda (res)
                (when (equal? g (unbox *gen*))
                  (set-box! *loading* 0)
                  (cond
                    [(not (car res))
                     (let ([c (classify-error (cdr res))])
                       (set-box! *fatal* c)
                       (set-box! *workflows* '())
                       (set-box! *runs* '())
                       (set-box! *secrets* '())
                       (set-box! *variables* '())
                       (set-box! *envs* '())
                       (set-box! *repo* #f)
                       (helix.redraw))]
                    [else
                     (let* ([parsed (safe-json (cdr res))]
                            [v (if (car parsed) (cdr parsed) (hash))])
                       (set-box! *fatal* #f)
                       (set-box! *errors* (hash))
                       (set-box! *repo* (let ([n (json-ref* v "nameWithOwner")]) (and (not (equal? n "")) n)))
                       (set-box! *repo-url* (json-ref* v "url"))
                       (set-box! *default-branch*
                                 (let ([b (json-ref* (hash-try-get* v "defaultBranchRef") "name")])
                                   (if (equal? b "") "main" b)))
                       (for-each (lambda (n) (load-section! g dir n))
                                 '("workflows" "runs" "secrets" "variables" "environments"))
                       (when then (then))
                       (helix.redraw))])))))
  (helix.redraw))

(define (json-ref* v key)
  (if (and (hash? v) (hash-contains? v key) (string? (hash-ref v key))) (hash-ref v key) ""))

(define (hash-try-get* v key) (if (and (hash? v) (hash-contains? v key)) (hash-ref v key) (hash)))

;; The runs and the jobs of expanded runs: what changes while a run is in progress.
(define (refresh-runs!)
  (unless (unbox *fatal*)
    (load-section! (unbox *gen*) (root-dir) "runs")))

(define (schedule-tick!)
  (when (and (unbox *open?*)
             (not (unbox *tick-pending?*))
             (not (unbox *fatal*))
             (> (unbox *refresh-seconds*) 0)
             (any-active? (unbox *runs*)))
    (set-box! *tick-pending?* #t)
    (enqueue-thread-local-callback-with-delay
     (* 1000 (unbox *refresh-seconds*))
     (lambda ()
       (set-box! *tick-pending?* #f)
       (when (and (unbox *open?*) (not (unbox *fatal*))) (refresh-runs!))))))

;; Reload one section (or the runs) after a change.
(define (reload! name)
  (unless (unbox *fatal*)
    (load-section! (unbox *gen*) (root-dir) name)))

(define (reload-runs-soon!)
  (enqueue-thread-local-callback-with-delay 1500 (lambda () (when (unbox *open?*) (refresh-runs!)))))

;;; --- the tree --------------------------------------------------------------------------

(define (toggle-row! row)
  (let ([key (hash-ref row 'key)]
        [open (hash-ref row 'open)])
    (unless (equal? open 'leaf)
      (if open
          (set-box! *expanded* (set-remove (unbox *expanded*) key))
          (begin
            (set-box! *expanded* (set-add (unbox *expanded*) key))
            (when (equal? (hash-ref row 'kind) 'run)
              (load-jobs! (hash-ref (hash-ref (hash-ref row 'data) 'run) 'id))))))))

;; Collapse the row, or jump to its parent when it is closed already.
(define (collapse-row! rows row)
  (if (equal? (hash-ref row 'open) #t)
      (toggle-row! row)
      (let ([depth (hash-ref row 'depth)])
        (let loop ([i (- (unbox *cursor*) 1)])
          (when (>= i 0)
            (if (< (hash-ref (list-ref rows i) 'depth) depth)
                (set-box! *cursor* i)
                (loop (- i 1))))))))

(define (jump-to-key! key)
  (let ([i (row-by-key (visible-rows) key)])
    (when i (set-box! *cursor* i))))

;; Expand a section and put the cursor on its header.
(define (jump-section! name)
  (set-box! *expanded* (set-add (unbox *expanded*) (string-append "sec:" name)))
  (set-box! *filter* "")
  (set-box! *jump* (string-append "sec:" name))
  (jump-to-key! (string-append "sec:" name)))

;; The section ("workflows" "secrets" ...) a row belongs to.
(define (section-of-row row)
  (let ([k (hash-ref row 'kind)])
    (cond
      [(equal? k 'section) (hash-ref (hash-ref row 'data) 'section)]
      [(equal? k 'secret) "secrets"]
      [(equal? k 'variable) "variables"]
      [(equal? k 'env) "environments"]
      [else "workflows"])))

;;; --- runs ------------------------------------------------------------------------------

;; The run a run, job or step row belongs to, else #f.
(define (row-run row)
  (and row
       (member (hash-ref row 'kind) '(run job step))
       (hash-ref (hash-ref row 'data) 'run)))

(define (row-job row)
  (and row (member (hash-ref row 'kind) '(job step)) (hash-ref (hash-ref row 'data) 'job)))

(define (latest-run) (let ([rs (unbox *runs*)]) (and (pair? rs) (car rs))))

(define (run-name run) (string-append "#" (hash-ref run 'number) " " (hash-ref run 'title)))

(define (open-file! path)
  (set-box! *focused?* #f)
  (with-handler
   (lambda (e) (message! 'error (string-append "gh-actions: cannot open the log: " (to-string e))))
   (begin
     (helix.open path)
     (helix.reload))))

;; Fetch the log of a run (or of one job) into a scratch file and open it.
(define (show-logs! row failed?)
  (let* ([run (or (row-run row) (latest-run))]
         [job (row-job row)])
    (if (not run)
        (message! 'error "gh-actions: select a run first")
        (let* ([id (hash-ref run 'id)]
               [out (string-append (tmp-dir) "/hx-gh-actions/"
                                   (if job (string-append "job-" (hash-ref job 'id)) (string-append "run-" id))
                                   (if failed? "-failed" "") ".log")]
               [args (append (list "run" "view" id)
                             (if job (list "--job" (hash-ref job 'id)) '())
                             (list (if failed? "--log-failed" "--log")))])
          (message! 'info (string-append "fetching the log of " (if job (hash-ref job 'name) (run-name run)) "…"))
          (gh-log-async (root-dir) out args
                        (lambda (res)
                          (if (car res)
                              (open-file! out)
                              (message! 'error (string-append "gh-actions: " (cdr (classify-error (cdr res))))))))))))

(define (gh-then! args done reload)
  (gh-async (root-dir) args #f
            (lambda (res)
              (if (car res)
                  (message! 'info done)
                  (message! 'error (string-append "gh-actions: " (error-text res))))
              (reload)
              (helix.redraw))))

;; Re-run every job (or only the failed ones, or one job).
(define (rerun! row failed?)
  (let ([run (or (row-run row) (latest-run))]
        [job (row-job row)])
    (cond
      [(not run) (message! 'error "gh-actions: select a run first")]
      [(active-status? (hash-ref run 'status)) (message! 'error "gh-actions: the run is still in progress")]
      [else
       (let ([id (hash-ref run 'id)])
         (ask! (string-append "Re-run " (cond [job (string-append "job " (hash-ref job 'name) " of ")]
                                              [failed? "the failed jobs of "]
                                              [else "all jobs of "])
                              (run-name run) "?")
               (lambda ()
                 (gh-then! (append (list "run" "rerun" id)
                                   (cond [job (list "--job" (hash-ref job 'id))] [failed? (list "--failed")] [else '()]))
                           "re-run started"
                           reload-runs-soon!))))])))

(define (cancel-run! row)
  (let ([run (row-run row)])
    (cond
      [(not run) (message! 'error "gh-actions: select a run first")]
      [(not (active-status? (hash-ref run 'status))) (message! 'error "gh-actions: the run is not in progress")]
      [else
       (ask! (string-append "Cancel " (run-name run) "?")
             (lambda () (gh-then! (list "run" "cancel" (hash-ref run 'id)) "cancel requested" reload-runs-soon!)))])))

(define (delete-run! row)
  (let ([run (row-run row)])
    (cond
      [(not run) (message! 'error "gh-actions: select a run first")]
      [else
       (ask! (string-append "Delete " (run-name run) " and its logs?")
             (lambda () (gh-then! (list "run" "delete" (hash-ref run 'id)) "run deleted" (lambda () (reload! "runs")))))])))

;;; --- browser and clipboard -------------------------------------------------------------

(define (file-base path)
  (let ([parts (split-many path "/")]) (list-ref parts (- (length parts) 1))))

(define (repo-path suffix)
  (let ([u (unbox *repo-url*)])
    (and u (not (equal? u "")) (string-append u suffix))))

;; The web page of a row, or #f.
(define (row-url row)
  (let ([k (hash-ref row 'kind)]
        [data (hash-ref row 'data)])
    (cond
      [(equal? k 'run) (hash-ref (hash-ref data 'run) 'url)]
      [(member k '(job step)) (let ([u (hash-ref (hash-ref data 'job) 'url)]) (if (equal? u "") (hash-ref (hash-ref data 'run) 'url) u))]
      [(equal? k 'workflow)
       (let ([wf (hash-ref data 'workflow)])
         (if wf (repo-path (string-append "/actions/workflows/" (file-base (hash-ref wf 'path)))) (repo-path "/actions")))]
      [(equal? k 'secret) (repo-path "/settings/secrets/actions")]
      [(equal? k 'variable) (repo-path "/settings/variables/actions")]
      [(equal? k 'env) (let ([u (hash-ref (hash-ref data 'env) 'url)]) (if (equal? u "") (repo-path "/settings/environments") u))]
      [(equal? k 'section)
       (let ([s (hash-ref data 'section)])
         (cond [(equal? s "workflows") (repo-path "/actions")]
               [(equal? s "secrets") (repo-path "/settings/secrets/actions")]
               [(equal? s "variables") (repo-path "/settings/variables/actions")]
               [else (repo-path "/settings/environments")]))]
      [else #f])))

(define (open-web! row)
  (let ([url (and row (row-url row))])
    (if (and url (starts-with-str? url "https://"))
        (open-url-async url (lambda (res)
                              (if (car res)
                                  (message! 'info (string-append "opened " url))
                                  (message! 'error "gh-actions: could not open the browser"))))
        (message! 'error "gh-actions: nothing to open here"))))

(define (copy! text)
  (set-register! #\+ (list text))
  (message! 'info (string-append "copied " (if (> (string-length text) 60) (string-append (substring text 0 57) "…") text))))

;; y: the URL of a run or job, a workflow's file, a secret's name, a variable's value.
(define (copy-row! row)
  (let ([k (hash-ref row 'kind)]
        [data (hash-ref row 'data)])
    (cond
      [(member k '(run job step)) (let ([u (row-url row)]) (if u (copy! u) (message! 'error "gh-actions: no URL")))]
      [(equal? k 'workflow) (copy! (let ([wf (hash-ref data 'workflow)]) (if wf (hash-ref wf 'path) (hash-ref data 'name))))]
      [(equal? k 'secret) (copy! (hash-ref (hash-ref data 'secret) 'name))]
      [(equal? k 'variable) (copy! (hash-ref (hash-ref data 'variable) 'value))]
      [(equal? k 'env) (copy! (hash-ref (hash-ref data 'env) 'name))]
      [else (message! 'error "gh-actions: nothing to copy here")])))

;; Y: the id of a run, job or workflow, a variable's name.
(define (copy-id! row)
  (let ([k (hash-ref row 'kind)]
        [data (hash-ref row 'data)])
    (cond
      [(equal? k 'run) (copy! (hash-ref (hash-ref data 'run) 'id))]
      [(member k '(job step)) (copy! (hash-ref (hash-ref data 'job) 'id))]
      [(equal? k 'workflow) (let ([wf (hash-ref data 'workflow)]) (copy! (if wf (hash-ref wf 'id) (hash-ref data 'name))))]
      [(equal? k 'variable) (copy! (hash-ref (hash-ref data 'variable) 'name))]
      [else (message! 'error "gh-actions: nothing to copy here")])))

;;; --- workflows -------------------------------------------------------------------------

(define (find-workflow name)
  (let ([ws (filter (lambda (w) (equal? (hash-ref w 'name) name)) (unbox *workflows*))])
    (and (pair? ws) (car ws))))

(define (run-dispatch! wf ref fields)
  (let ([args (append (list "workflow" "run" (hash-ref wf 'id) "--ref" ref)
                      (apply append
                             (map (lambda (f) (list "-f" (string-append (car f) "=" (cdr f))))
                                  (filter (lambda (f) (not (equal? (cdr f) ""))) fields))))])
    (gh-then! args (string-append "dispatched " (hash-ref wf 'name) " on " ref) reload-runs-soon!)))

(define (input-label i)
  (string-append (hash-ref i 'name)
                 (if (hash-ref i 'required) "*" "")
                 (if (equal? (hash-ref i 'description) "") "" (string-append " (" (hash-ref i 'description) ")"))
                 ": "))

(define (collect-inputs! wf ref inputs acc)
  (if (null? inputs)
      (run-dispatch! wf ref (reverse acc))
      (let ([i (car inputs)])
        (ask-input! (input-label i) (hash-ref i 'default) #f
                    (lambda (v) (collect-inputs! wf ref (cdr inputs) (cons (cons (hash-ref i 'name) v) acc)))))))

;; d on a workflow or run: read the workflow's inputs, ask for the ref and each input, run it.
(define (dispatch-row! row)
  (let* ([k (hash-ref row 'kind)]
         [run (row-run row)]
         [wf (cond [(equal? k 'workflow) (hash-ref (hash-ref row 'data) 'workflow)]
                   [run (find-workflow (hash-ref run 'workflow))]
                   [else #f])])
    (if (not wf)
        (message! 'error "gh-actions: select a workflow")
        (gh-async (root-dir) (list "workflow" "view" (hash-ref wf 'id) "--yaml") #f
                  (lambda (res)
                    (if (not (car res))
                        (message! 'error (string-append "gh-actions: " (error-text res)))
                        (let ([inputs (parse-dispatch-inputs (cdr res))])
                          (if (not inputs)
                              (message! 'error (string-append "gh-actions: " (hash-ref wf 'name) " has no workflow_dispatch trigger"))
                              (ask-input! "ref: " (if run (hash-ref run 'branch) (unbox *default-branch*)) #f
                                          (lambda (ref)
                                            (collect-inputs! wf (if (equal? (trim ref) "") (unbox *default-branch*) (trim ref)) inputs '()))))))
                    (helix.redraw))))))

(define (toggle-workflow! row)
  (let ([wf (and (equal? (hash-ref row 'kind) 'workflow) (hash-ref (hash-ref row 'data) 'workflow))])
    (if (not wf)
        (message! 'error "gh-actions: select a workflow")
        (let ([on? (equal? (hash-ref wf 'state) "active")])
          (gh-then! (list "workflow" (if on? "disable" "enable") (hash-ref wf 'id))
                    (string-append (if on? "disabled " "enabled ") (hash-ref wf 'name))
                    (lambda () (reload! "workflows")))))))

;;; --- secrets and variables -------------------------------------------------------------

(define (digit? c) (and (char>=? c #\0) (char<=? c #\9)))

(define (name-char? c)
  (or (digit? c) (equal? c #\_) (and (char>=? c #\a) (char<=? c #\z)) (and (char>=? c #\A) (char<=? c #\Z))))

(define (valid-name? s)
  (and (> (string-length s) 0)
       (not (digit? (string-ref s 0)))
       (null? (filter (lambda (c) (not (name-char? c))) (string->list s)))))

;; The value goes to `gh secret set NAME` on stdin: it never appears in a command line, a message
;; or a log.
(define (set-secret! name value)
  (if (equal? value "")
      (message! 'error "gh-actions: empty value, the secret was not changed")
      (gh-async (root-dir) (list "secret" "set" name) value
                (lambda (res)
                  (if (car res)
                      (message! 'info (string-append "secret " name " saved"))
                      (message! 'error (string-append "gh-actions: " (error-text res))))
                  (reload! "secrets")
                  (helix.redraw)))))

(define (set-variable! name value)
  (if (equal? value "")
      (message! 'error "gh-actions: empty value, the variable was not changed")
      (gh-async (root-dir) (list "variable" "set" name) value
                (lambda (res)
                  (if (car res)
                      (message! 'info (string-append "variable " name " saved"))
                      (message! 'error (string-append "gh-actions: " (error-text res))))
                  (reload! "variables")
                  (helix.redraw)))))

(define (new-secret!)
  (ask-input! "new secret name: " "" #f
              (lambda (name)
                (if (valid-name? (trim name))
                    (ask-input! (string-append (trim name) " value: ") "" #t (lambda (v) (set-secret! (trim name) v)))
                    (message! 'error "gh-actions: a name has letters, digits and _, and does not start with a digit")))))

(define (update-secret! row)
  (let ([name (hash-ref (hash-ref (hash-ref row 'data) 'secret) 'name)])
    (ask-input! (string-append name " new value: ") "" #t (lambda (v) (set-secret! name v)))))

(define (new-variable!)
  (ask-input! "new variable name: " "" #f
              (lambda (name)
                (if (valid-name? (trim name))
                    (ask-input! (string-append (trim name) " value: ") "" #f (lambda (v) (set-variable! (trim name) v)))
                    (message! 'error "gh-actions: a name has letters, digits and _, and does not start with a digit")))))

(define (update-variable! row)
  (let* ([var (hash-ref (hash-ref row 'data) 'variable)]
         [name (hash-ref var 'name)])
    (ask-input! (string-append name " = ") (hash-ref var 'value) #f (lambda (v) (set-variable! name v)))))

(define (view-variable! row)
  (let ([var (hash-ref (hash-ref row 'data) 'variable)])
    (set-box! *view* (cons (hash-ref var 'name) (hash-ref var 'value)))
    (set-box! *mode* 'view)))

(define (delete-row! row)
  (let ([k (hash-ref row 'kind)]
        [data (hash-ref row 'data)])
    (cond
      [(equal? k 'secret)
       (let ([name (hash-ref (hash-ref data 'secret) 'name)])
         (ask! (string-append "Delete the secret " name "?")
               (lambda () (gh-then! (list "secret" "delete" name) (string-append "secret " name " deleted") (lambda () (reload! "secrets"))))))]
      [(equal? k 'variable)
       (let ([name (hash-ref (hash-ref data 'variable) 'name)])
         (ask! (string-append "Delete the variable " name "?")
               (lambda () (gh-then! (list "variable" "delete" name) (string-append "variable " name " deleted") (lambda () (reload! "variables"))))))]
      [(equal? k 'run) (delete-run! row)]
      [else (message! 'error "gh-actions: nothing to delete here")])))
