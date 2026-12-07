;; actions.scm: what the panel does: load the data with gcloud, expand nodes, and act on rows:
;; enable and disable APIs, manage API keys, service accounts, their keys and project roles,
;; describe and read logs, start and stop VMs, switch project, open the console, copy.
;; gcloud runs on worker threads (gcloud.scm).
;; Part of gcp, see gcp.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require-builtin steel/time)
(require "model.scm")
(require "state.scm")
(require "gcloud.scm")

(provide message!
         visible-rows
         current-row
         move!
         ask!
         ask-input!
         refresh-all!
         toggle-row!
         collapse-row!
         jump-section!
         row-section
         row-item
         row-sa
         describe!
         show-logs!
         toggle-vm!
         use-project!
         open-web!
         copy-name!
         copy-address!
         copy-value!
         add-in-section!
         delete-row!
         enable-row!
         restrict-api-key!
         toggle-sa!
         create-sa-key!
         grant-role!)

;;; --- small helpers ---------------------------------------------------------------------

(define (message! level text)
  (set-box! *message* (cons level text))
  (if (equal? level 'error) (set-error! text) (set-status! text)))

(define (now) (current-second))

(define (error-text res) (cdr (classify-error (cdr res))))

(define (project) (unbox *project*))

(define (model)
  (hash 'data (unbox *data*)
        'errors (unbox *errors*)
        'loaded (unbox *loaded*)
        'project (project)
        'now (now)))

;; Panel rows with the filter applied.
(define (visible-rows) (build-rows (model) (unbox *expanded*) (unbox *filter*)))

(define (current-row rows)
  (and (pair? rows) (list-ref rows (max 0 (min (unbox *cursor*) (- (length rows) 1))))))

(define (move! d count)
  (set-box! *cursor* (max 0 (min (- count 1) (+ (unbox *cursor*) d)))))

;; A confirmation prompt: `action` runs on y / enter.
(define (ask! message action)
  (set-box! *confirm* (hash 'message message 'action action))
  (set-box! *focused?* #t)
  (set-box! *mode* 'confirm))

;; A bottom-row text prompt; `submit` gets the text on enter.
(define (ask-input! label initial submit)
  (set-box! *input-spec* (hash 'label label 'submit submit))
  (set-box! *input-text* initial)
  (set-box! *input-caret* (string-length initial))
  (set-box! *focused?* #t)
  (set-box! *mode* 'input))

(define (set-add xs x) (if (member x xs) xs (cons x xs)))
(define (set-remove xs x) (filter (lambda (y) (not (equal? y x))) xs))

(define (row-data row)
  (let ([d (and row (hash-ref row 'data))]) (and (hash? d) d)))

;; The section name of a row, or #f.
(define (row-section row)
  (let ([d (row-data row)]) (and d (hash-try-get d 'section))))

;; The parsed item of a resource row, or #f for sections, notes and the rows under an account.
(define (row-item row)
  (and row (equal? (hash-ref row 'kind) 'item) (hash-ref (row-data row) 'item)))

;; The service account of a row: the account itself, or one of its keys, roles or groups.
(define (row-sa row)
  (let ([d (row-data row)])
    (cond [(not d) #f]
          [(and (equal? (hash-ref row 'kind) 'item) (equal? (hash-try-get d 'section) "service-accounts")) (hash-ref d 'item)]
          [else (hash-try-get d 'sa)])))

(define (kind-of row) (and row (hash-ref row 'kind)))

(define SAFE-CHARS (string->list "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."))

;; A resource key as a file name: anything but letters, digits, - _ . becomes _.
(define (safe-name s)
  (list->string (map (lambda (c) (if (member c SAFE-CHARS) c #\_)) (string->list s))))

(define (need-item! row)
  (or (row-item row)
      (begin (message! 'error "gcp: select a resource first") #f)))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

;;; --- loading ---------------------------------------------------------------------------

(define (set-error-for! section text)
  (set-box! *errors* (hash-insert (unbox *errors*) section text)))

(define (clear-error-for! section)
  (set-box! *errors* (hash-insert (unbox *errors*) section #f)))

(define (mark-loaded! section)
  (set-box! *loaded* (hash-insert (unbox *loaded*) section #t)))

(define (loaded? section) (and (hash-try-get (unbox *loaded*) section) #t))

(define (set-data! name v) (set-box! *data* (hash-insert (unbox *data*) name v)))

(define (clamp-cursor!)
  (set-box! *cursor* (max 0 (min (unbox *cursor*) (- (length (visible-rows)) 1)))))

;; Run `thunk` (which changes the data) and keep the cursor on the same row.
(define (keep-cursor! thunk)
  (let* ([row (current-row (visible-rows))]
         [key (and row (hash-ref row 'key))])
    (thunk)
    (let ([i (and key (row-by-key (visible-rows) key))])
      (when i (set-box! *cursor* i)))))

(define (section-result! name res)
  (cond
    [(car res)
     (let ([parsed (safe-json (cdr res))])
       (if (car parsed)
           (begin
             (set-data! name (parse-section name (cdr parsed)))
             (clear-error-for! name))
           (set-error-for! name "unexpected output from gcloud")))]
    [else
     (let ([c (classify-error (cdr res))])
       (if (member (car c) '(no-gcloud auth))
           (set-box! *fatal* c)
           (set-error-for! name (cdr c))))])
  (mark-loaded! name))

;; Load `name` with `args` (default: section-args). Results of an older refresh are dropped.
(define (load-with! g name args)
  (set-box! *loading* (+ 1 (unbox *loading*)))
  (gcloud-async args
                (lambda (res)
                  (when (equal? g (unbox *gen*))
                    (set-box! *loading* (max 0 (- (unbox *loading*) 1)))
                    (keep-cursor! (lambda () (section-result! name res)))
                    (clamp-cursor!)
                    (helix.redraw)))))

(define (load-section! g name)
  (let ([args (section-args name (project))])
    (if args
        (load-with! g name args)
        (mark-loaded! name))
    ;; the roles of the service accounts come from the project's IAM policy
    (when (equal? name "service-accounts") (load-with! g "iam" (section-args "iam" (project))))))

(define (reload! name) (load-section! (unbox *gen*) name))

(define (expanded? key) (and (member key (unbox *expanded*)) #t))
(define (section-expanded? name) (expanded? (string-append "sec:" name)))

(define SA-PREFIX "item:service-accounts:")

;; Emails of the expanded service accounts.
(define (expanded-sas)
  (map (lambda (k) (substring k (string-length SA-PREFIX) (string-length k)))
       (filter (lambda (k) (starts-with-str? k SA-PREFIX)) (unbox *expanded*))))

(define (load-sa-keys! g email) (load-section! g (string-append "sa-keys:" email)))

(define (load-search! g term)
  (set-data! "api-search-term" term)
  (set-box! *loaded* (hash-insert (unbox *loaded*) "api-search" #f))
  (clear-error-for! "api-search")
  (load-with! g "api-search" (api-search-args term (project))))

;; Everything: the gcloud configuration first (it tells whether gcloud works and which project is
;; active), then every expanded section, the keys of expanded accounts and the API search.
(define (refresh-all!)
  (let ([g (+ 1 (unbox *gen*))])
    (set-box! *gen* g)
    (set-box! *loading* 1)
    (gcloud-async
     (config-args)
     (lambda (res)
       (when (equal? g (unbox *gen*))
         (set-box! *loading* 0)
         (cond
           [(not (car res))
            (set-box! *fatal* (classify-error (cdr res)))
            (set-box! *data* (hash))]
           [else
            (let* ([parsed (safe-json (cdr res))]
                   [cfg (parse-config (if (car parsed) (cdr parsed) (hash)))]
                   [id (hash-ref cfg 'project)])
              (set-box! *account* (hash-ref cfg 'account))
              (set-box! *errors* (hash))
              (set-box! *loaded* (hash))
              (cond
                [(equal? (hash-ref cfg 'account) "")
                 (set-box! *fatal* (cons 'auth "Not logged in to Google Cloud. Run `gcloud auth login` in a terminal, then press r"))]
                [else
                 (set-box! *fatal* #f)
                 (set-box! *project* (and (not (equal? id "")) id))
                 (if (project)
                     (begin
                       (for-each (lambda (n) (load-section! g n)) (filter section-expanded? SECTIONS))
                       (when (section-expanded? "service-accounts")
                         (for-each (lambda (e) (load-sa-keys! g e)) (expanded-sas)))
                       (let ([term (hash-try-get (unbox *data*) "api-search-term")])
                         (when (and term (section-expanded? "apis")) (load-search! g term))))
                     (load-section! g "projects"))]))])
         (helix.redraw))))
    (helix.redraw)))

;;; --- the tree --------------------------------------------------------------------------

(define (toggle-row! row)
  (let ([key (hash-ref row 'key)]
        [open (hash-ref row 'open)])
    (unless (equal? open 'leaf)
      (if open
          (set-box! *expanded* (set-remove (unbox *expanded*) key))
          (begin
            (set-box! *expanded* (set-add (unbox *expanded*) key))
            (cond
              ;; a section loads the first time it opens
              [(equal? (kind-of row) 'section)
               (let ([name (row-section row)])
                 (unless (loaded? name) (reload! name)))]
              ;; an account's keys load each time it opens
              [(row-sa row) (load-sa-keys! (unbox *gen*) (hash-ref (row-sa row) 'email))]
              [else void]))))))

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

;; Expand a section and put the cursor on its header.
(define (jump-section! name)
  (set-box! *filter* "")
  (unless (section-expanded? name)
    (set-box! *expanded* (set-add (unbox *expanded*) (string-append "sec:" name)))
    (unless (loaded? name) (reload! name)))
  (let ([i (row-by-key (visible-rows) (string-append "sec:" name))])
    (when i (set-box! *cursor* i))))

;;; --- describe and logs -----------------------------------------------------------------

(define (open-file! path)
  (set-box! *focused?* #f)
  (with-handler
   (lambda (e) (message! 'error (string-append "gcp: cannot open the file: " (to-string e))))
   (begin
     (helix.open path)
     (helix.reload))))

;; Write the output of a gcloud call to a scratch file and open it.
(define (open-output! label out args)
  (message! 'info (string-append "fetching " label "…"))
  (gcloud-file-async out args
                     (lambda (res)
                       (if (car res)
                           (open-file! out)
                           (message! 'error (string-append "gcp: " (cdr (classify-error (cdr res)))))))))

;; The account's own row stands for its keys and roles.
(define (item-or-sa row)
  (cond [(row-item row) (cons (row-section row) (row-item row))]
        [(row-sa row) (cons "service-accounts" (row-sa row))]
        [else #f]))

(define (describe! row)
  (let ([it (item-or-sa row)])
    (if (not it)
        (message! 'error "gcp: select a resource first")
        (let ([args (describe-args (car it) (cdr it) (project))])
          (if args
              (open-output! (string-append "details of " (hash-ref (cdr it) 'name))
                            (string-append (tmp-dir) "/hx-gcp/describe-" (car it) "-" (safe-name (hash-ref (cdr it) 'key)) ".yaml")
                            args)
              (message! 'error "gcp: gcloud can't describe an API: w opens its console page, L its audit logs"))))))

(define (show-logs! row)
  (let ([it (item-or-sa row)])
    (if (not it)
        (message! 'error "gcp: select a resource first")
        (let ([args (log-args (car it) (cdr it) (project))])
          (if args
              (open-output! (string-append "the logs of " (hash-ref (cdr it) 'name))
                            (string-append (tmp-dir) "/hx-gcp/logs-" (car it) "-" (safe-name (hash-ref (cdr it) 'key)) ".log")
                            args)
              (message! 'error "gcp: no logs for this kind of resource"))))))

;;; --- changes ---------------------------------------------------------------------------

;; Run a gcloud command that changes something, then reload `sections`.
(define (gcloud-then! args doing done sections)
  (message! 'info (string-append doing "…"))
  (gcloud-async args
                (lambda (res)
                  (if (car res)
                      (message! 'info done)
                      (message! 'error (string-append "gcp: " (error-text res))))
                  (for-each reload! sections)
                  (helix.redraw))))

(define (capitalize s)
  (if (equal? s "") s (string-append (string-upcase (substring s 0 1)) (substring s 1 (string-length s)))))

;; Start, stop or resume the VM under the cursor (asks first).
(define (toggle-vm! row)
  (let ([item (need-item! row)])
    (when item
      (if (not (equal? (row-section row) "compute"))
          (message! 'error "gcp: s starts and stops Compute Engine instances")
          (let* ([action (vm-action item (project))]
                 [name (hash-ref item 'name)])
            (if (not (car action))
                (message! 'error (string-append "gcp: " (cdr action)))
                (ask! (string-append (capitalize (car action)) " the instance " name "?")
                      (lambda ()
                        (gcloud-then! (cdr action) (string-append (car action) " " name)
                                      (string-append name ": " (car action) " done") '("compute"))))))))))

;; Make a project the active one (`gcloud config set project`, which every terminal shares).
(define (use-project! row)
  (let ([item (need-item! row)])
    (when item
      (let ([id (hash-ref item 'id)])
        (if (equal? id (project))
            (message! 'info (string-append id " is already the active project"))
            (begin
              (message! 'info (string-append "switching to " id "…"))
              (gcloud-async (list "config" "set" "project" id)
                            (lambda (res)
                              (if (car res)
                                  (begin
                                    (set-box! *data* (hash))
                                    (refresh-all!)
                                    (message! 'info (string-append "active project: " id)))
                                  (message! 'error (string-append "gcp: " (error-text res))))))))))))

;;; --- APIs ------------------------------------------------------------------------------

(define (enable-api! name title)
  (ask! (string-append "Enable " (if (equal? title name) name (string-append title " (" name ")")) " in " (project) "?")
        (lambda ()
          (message! 'info (string-append "enabling " name "… (this can take a minute)"))
          (gcloud-async (enable-api-args name (project))
                        (lambda (res)
                          (if (car res)
                              (message! 'info (string-append name " enabled"))
                              (message! 'error (string-append "gcp: " (error-text res))))
                          ;; everything that failed because of this API can load now
                          (refresh-all!))))))

(define (disable-api! item)
  (let ([name (hash-ref item 'name)])
    (ask! (string-append "Disable " name " in " (project) "? Anything that calls it stops working.")
          (lambda ()
            (gcloud-then! (disable-api-args name (project)) (string-append "disabling " name)
                          (string-append name " disabled") '("apis"))))))

;; a in the APIs: search the APIs that can be enabled, or enable one typed in full.
(define (search-apis!)
  (ask-input! "enable API (search): " ""
              (lambda (text)
                (let ([t (trim text)])
                  (cond
                    [(equal? t "") void]
                    [(string-contains? t ".googleapis.com") (enable-api! t t)]
                    [else
                     (set-box! *expanded* (set-add (unbox *expanded*) "sec:apis"))
                     (load-search! (unbox *gen*) t)
                     (let ([i (row-by-key (visible-rows) "search:apis")])
                       (when i (set-box! *cursor* i)))])))))

;;; --- API keys --------------------------------------------------------------------------

(define (create-api-key!)
  (ask-input! "new API key name: " ""
              (lambda (text)
                (let ([t (trim text)])
                  (if (equal? t "")
                      (message! 'error "gcp: the key needs a name")
                      (gcloud-then! (create-api-key-args t (project)) (string-append "creating " t)
                                    (string-append t " created. It is unrestricted: R restricts it, v copies it")
                                    '("api-keys")))))))

(define (delete-api-key! key)
  (ask! (string-append "Delete the API key " (hash-ref key 'name) "? Apps using it stop working. It can be restored for 30 days.")
        (lambda ()
          (gcloud-then! (delete-api-key-args key) (string-append "deleting " (hash-ref key 'name))
                        (string-append (hash-ref key 'name) " deleted") '("api-keys")))))

;; R: set the APIs a key may call. Its website, IP or app restriction stays.
(define (restrict-api-key! row)
  (let ([key (row-item row)])
    (if (not (and key (equal? (row-section row) "api-keys")))
        (message! 'error "gcp: R restricts an API key, move to one")
        (ask-input! "allowed APIs (comma separated): "
                    (string-join (map car (hash-ref key 'targets)) ", ")
                    (lambda (text)
                      (let ([services (parse-api-list text)])
                        (if (null? services)
                            (message! 'error "gcp: list at least one API, e.g. maps-backend.googleapis.com")
                            (gcloud-then! (restrict-api-key-args key services)
                                          (string-append "restricting " (hash-ref key 'name))
                                          (string-append (hash-ref key 'name) " may call: " (string-join services ", "))
                                          '("api-keys")))))))))

;;; --- service accounts ------------------------------------------------------------------

(define (create-sa!)
  (ask-input! "new service account (id, then display name): " ""
              (lambda (text)
                (let* ([args (sa-create-args text (project))]
                       [id (list-ref args 3)])
                  (if (not (valid-sa-id? id))
                      (message! 'error "gcp: the id needs 6-30 lowercase letters, digits or dashes, starting with a letter")
                      (gcloud-then! args (string-append "creating " id) (string-append id " created") '("service-accounts")))))))

(define (toggle-sa! row)
  (let ([sa (row-sa row)])
    (if (not sa)
        (message! 'error "gcp: e enables or disables a service account, move to one")
        (let* ([email (hash-ref sa 'email)]
               [disabled? (hash-ref sa 'disabled)]
               [run (lambda ()
                      (gcloud-then! (sa-toggle-args sa (project))
                                    (string-append (if disabled? "enabling " "disabling ") email)
                                    (string-append email (if disabled? " enabled" " disabled"))
                                    '("service-accounts")))])
          (if disabled?
              (run)
              (ask! (string-append "Disable " email "? Everything that runs as it loses access until you enable it again.") run))))))

(define (delete-sa! sa)
  (let ([email (hash-ref sa 'email)])
    (ask! (string-append "Delete the service account " email "? Everything that runs as it loses access. "
                         "It can be restored for 30 days with gcloud iam service-accounts undelete.")
          (lambda ()
            (set-box! *expanded* (set-remove (unbox *expanded*) (string-append SA-PREFIX email)))
            (gcloud-then! (sa-delete-args sa (project)) (string-append "deleting " email)
                          (string-append email " deleted") '("service-accounts"))))))

(define (expand-path p)
  (if (starts-with-str? p "~/") (string-append (env-var "HOME") (substring p 1 (string-length p))) p))

;; K: create a JSON key for the account, in a file only you can read. The key is never opened.
(define (create-sa-key! row)
  (let ([sa (row-sa row)])
    (if (not sa)
        (message! 'error "gcp: K creates a key for a service account, move to one")
        (ask-input! "key file: " (default-key-path "~" sa (project))
                    (lambda (text)
                      (let ([out (expand-path (trim text))]
                            [email (hash-ref sa 'email)])
                        (if (equal? out "")
                            (message! 'error "gcp: the key needs a file name")
                            (begin
                              (message! 'info (string-append "creating a key for " email "…"))
                              (gcloud-key-async out
                                                (append (list (string-append "--iam-account=" email))
                                                        (if (project) (list (string-append "--project=" (project))) '()))
                                                (lambda (res)
                                                  (if (car res)
                                                      (message! 'info (string-append "key written to " out " (only you can read it). Keep it out of git"))
                                                      (message! 'error (string-append "gcp: " (error-text res))))
                                                  (load-sa-keys! (unbox *gen*) email)
                                                  (helix.redraw)))))))))))

(define (delete-sa-key! sa key)
  (ask! (string-append "Delete the key " (hash-ref key 'id) " of " (hash-ref sa 'email) "? Anything using it loses access.")
        (lambda ()
          (gcloud-then! (sa-key-delete-args sa key (project)) "deleting the key" "key deleted"
                        (list (string-append "sa-keys:" (hash-ref sa 'email)))))))

;; +: grant the account a role on the project.
(define (grant-role! row)
  (let ([sa (row-sa row)])
    (if (not sa)
        (message! 'error "gcp: + grants a role to a service account, move to one")
        (ask-input! (string-append "grant " (car (split-many (hash-ref sa 'email) "@")) " the role: ") "roles/"
                    (lambda (text)
                      (let ([role (normalize-role text)])
                        (if (equal? role "roles/")
                            (message! 'error "gcp: type a role, e.g. roles/run.invoker")
                            (gcloud-then! (grant-role-args sa role (project)) (string-append "granting " role)
                                          (string-append "granted " role) '("iam")))))))))

(define (revoke-role! sa role)
  (ask! (string-append "Remove " role " from " (hash-ref sa 'email) "?")
        (lambda ()
          (gcloud-then! (revoke-role-args sa role (project)) (string-append "removing " role)
                        (string-append "removed " role) '("iam")))))

;;; --- keys that depend on the row -------------------------------------------------------

;; a / n: add something to the section of the row.
(define (add-in-section! row)
  (let ([section (row-section row)])
    (cond
      [(member section '("apis" "api-search")) (search-apis!)]
      [(equal? section "api-keys") (create-api-key!)]
      [(equal? section "service-accounts") (create-sa!)]
      [else (message! 'error "gcp: a adds in APIs, API keys and service accounts, move to one of those")])))

;; x: delete or disable what the row is, after asking.
(define (delete-row! row)
  (let ([kind (kind-of row)]
        [section (row-section row)]
        [d (row-data row)])
    (cond
      [(equal? kind 'search)
       (set-data! "api-search-term" #f)
       (set-data! "api-search" '())]
      [(and (equal? kind 'item) (equal? section "apis")) (disable-api! (row-item row))]
      [(and (equal? kind 'item) (equal? section "api-keys")) (delete-api-key! (row-item row))]
      [(and (equal? kind 'item) (equal? section "service-accounts")) (delete-sa! (row-item row))]
      [(equal? kind 'sa-key) (delete-sa-key! (hash-ref d 'sa) (hash-ref d 'sa-key))]
      [(equal? kind 'role) (revoke-role! (hash-ref d 'sa) (hash-ref d 'role))]
      [else (message! 'error "gcp: x disables an API, or deletes an API key, a service account, a key or a role")])))

;; ret on a search result or on a "not enabled" note: enable that API.
(define (enable-row! row)
  (let ([d (row-data row)])
    (cond
      [(and (row-item row) (equal? (row-section row) "api-search"))
       (let ([it (row-item row)])
         (if (hash-ref it 'enabled)
             (message! 'info (string-append (hash-ref it 'name) " is already enabled"))
             (enable-api! (hash-ref it 'name) (hash-ref it 'title))))
       #t]
      [(and d (hash-try-get d 'enable-api)) (enable-api! (hash-ref d 'enable-api) (hash-ref d 'enable-api)) #t]
      [else #f])))

;;; --- browser and clipboard -------------------------------------------------------------

(define (row-url row)
  (cond
    [(not row) #f]
    [(row-item row) (console-url (row-section row) (row-item row) (project))]
    [(row-sa row) (console-url "service-accounts" (row-sa row) (project))]
    [(row-section row) (section-url (row-section row) (project))]
    [else #f]))

(define (open-web! row)
  (let ([url (row-url row)])
    (if (and url (starts-with-str? url "https://"))
        (open-url-async url (lambda (res)
                              (if (car res)
                                  (message! 'info (string-append "opened " url))
                                  (message! 'error "gcp: could not open the browser"))))
        (message! 'error "gcp: nothing to open here"))))

(define (copy! text)
  (set-register! #\+ (list text))
  (message! 'info (string-append "copied " (if (> (string-length text) 60) (string-append (substring text 0 57) "…") text))))

;; y: the name of the resource, the email of an account, a key id or a role.
(define (copy-name! row)
  (let ([kind (kind-of row)] [d (row-data row)])
    (cond
      [(equal? kind 'sa-key) (copy! (hash-ref (hash-ref d 'sa-key) 'id))]
      [(equal? kind 'role) (copy! (hash-ref d 'role))]
      [(row-item row) (copy! (hash-ref (row-item row) 'name))]
      [(row-sa row) (copy! (hash-ref (row-sa row) 'email))]
      [else (message! 'error "gcp: select a resource first")])))

;; Y: its URL, IP or gs:// address; an account's IAM member; else its console page.
(define (copy-address! row)
  (let ([item (row-item row)])
    (cond
      [(row-sa row) (copy! (sa-member (row-sa row)))]
      [(not item) (message! 'error "gcp: select a resource first")]
      [(not (equal? (item-address (row-section row) item) "")) (copy! (item-address (row-section row) item))]
      [else (copy! (console-url (row-section row) item (project)))])))

(define (copy-secret-output! args what)
  (gcloud-async args
                (lambda (res)
                  (if (car res)
                      (begin (set-register! #\+ (list (if (equal? what "the API key") (trim (cdr res)) (cdr res))))
                             (message! 'info (string-append "copied " what)))
                      (message! 'error (string-append "gcp: " (error-text res)))))))

;; v: copy the value of an API key, or the latest version of a secret (asks first). The value
;; goes to the clipboard only, never to the screen.
(define (copy-value! row)
  (let ([item (row-item row)]
        [section (row-section row)])
    (cond
      [(and item (equal? section "api-keys"))
       (copy-secret-output! (key-string-args item) "the API key")]
      [(and item (equal? section "secrets"))
       (let ([name (hash-ref item 'name)])
         (ask! (string-append "Copy the latest value of " name " to the clipboard?")
               (lambda ()
                 (copy-secret-output! (append (list "secrets" "versions" "access" "latest" (string-append "--secret=" name))
                                              (if (project) (list (string-append "--project=" (project))) '()))
                                      (string-append "the latest value of " name)))))]
      [else (message! 'error "gcp: v copies an API key or a secret's value, move to one")])))
