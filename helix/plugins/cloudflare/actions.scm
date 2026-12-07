;; actions.scm: what the panel does: check the token, load the sections from the Cloudflare
;; API, expand nodes, and act on rows: create, roll, disable and delete API tokens, add and
;; Worker secrets, change the variables, secrets and settings of Workers (each wrangler
;; environment) and of Pages projects (Production and Preview), copy and delete KV values,
;; switch account, open the dashboard, copy.
;; Requests run on worker threads (api.scm).
;; Part of cloudflare, see cloudflare.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require-builtin steel/time)
(require "json.scm")
(require "model.scm")
(require "state.scm")
(require "api.scm")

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
         describe!
         use-account!
         open-web!
         copy-name!
         copy-address!
         copy-value!
         add-in-section!
         edit-row!
         delete-row!
         roll-token!
         toggle-token!)

;;; --- small helpers ---------------------------------------------------------------------

(define (message! level text)
  (set-box! *message* (cons level text))
  (if (equal? level 'error) (set-error! text) (set-status! text)))

(define (fail! text) (message! 'error (string-append "cloudflare: " text)))

(define (now) (current-second))

(define (account-id) (let ([a (unbox *account*)]) (and a (hash-ref a 'id))))

(define (token-kind) (let ([t (unbox *token*)]) (if t (hash-ref t 'kind) 'user)))

(define (ctx) (hash 'account (account-id) 'kind (token-kind)))

;; Account id -> name, for the resources of token policies.
(define (account-names)
  (let ([accts (or (hash-try-get (unbox *data*) "accounts") '())])
    (foldl (lambda (a h) (hash-insert h (hash-ref a 'id) (hash-ref a 'name))) (hash) accts)))

(define (model)
  (hash 'data (unbox *data*)
        'errors (unbox *errors*)
        'loaded (unbox *loaded*)
        'info (or (hash-try-get (unbox *data*) "__info") (hash))
        'account (account-id)
        'token-id (let ([t (unbox *token*)]) (and t (hash-ref t 'id)))
        'names (account-names)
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

;; A bottom-row text prompt; `submit` gets the text on enter. With secret? the text is masked.
(define (ask-input! label initial secret? submit)
  (set-box! *input-spec* (hash 'label label 'secret? secret? 'submit submit))
  (set-box! *input-text* initial)
  (set-box! *input-caret* (string-length initial))
  (set-box! *focused?* #t)
  (set-box! *mode* 'input))

(define (set-add xs x) (if (member x xs) xs (cons x xs)))
(define (set-remove xs x) (filter (lambda (y) (not (equal? y x))) xs))

(define (row-data row)
  (let ([d (and row (hash-ref row 'data))]) (and (hash? d) d)))

(define (kind-of row) (and row (hash-ref row 'kind)))

;; The section name of a row ("tvars", "kv-keys", "dns"... for child rows), or #f.
(define (row-section row)
  (let ([d (row-data row)]) (and d (hash-try-get d 'section))))

;; The parsed item of an item or child row, or #f.
(define (row-item row)
  (let ([d (row-data row)]) (and d (member (kind-of row) '(item child)) (hash-try-get d 'item))))

;; The item a child row (or a policy row) belongs to.
(define (row-parent row)
  (let ([d (row-data row)]) (and d (hash-try-get d 'parent))))

;; The item of a row, or the item it belongs to, with its section: (cons section item) or #f.
(define (row-owner row)
  (cond
    [(and (equal? (kind-of row) 'item) (row-item row)) (cons (row-section row) (row-item row))]
    [(row-parent row)
     (cons (let ([s (row-section row)])
             (cond [(member s '("tvars" "tsecrets" "tbindings" "tset")) "workers"]
                   [(member s '("pvars" "psecrets" "pbindings" "psettings")) "pages"]
                   [(equal? s "kv-keys") "kv"]
                   [(equal? s "dns") "zones"]
                   [else s]))
           (row-parent row))]
    [else #f]))

(define (in-section? row section) (equal? (row-section row) section))

(define SAFE-CHARS (string->list "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."))

(define (safe-name s) (list->string (map (lambda (c) (if (member c SAFE-CHARS) c #\_)) (string->list s))))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

;;; --- requests --------------------------------------------------------------------------

;; Send (method path body); the callback gets (list 'ok result info) or (list 'error kind text).
(define (request! req section raw? callback)
  (api-async (unbox *token-file*) (car req) (cadr req) (caddr req) (if (> (length req) 3) (list-ref req 3) "json")
             (lambda (res) (callback (parse-response res section (token-kind) raw?)))))

(define FATAL-KINDS '(no-token bad-token no-curl auth))

;; Send a change, then reload `sections`. on-ok gets the result.
(define (change! req doing on-ok sections)
  (message! 'info (string-append doing "…"))
  (request! req (if (pair? sections) (car sections) "") #f
            (lambda (r)
              (if (equal? (car r) 'ok)
                  (on-ok (cadr r))
                  (fail! (caddr r)))
              (for-each reload! sections)
              (helix.redraw))))

;;; --- loading ---------------------------------------------------------------------------

(define (set-error-for! section text) (set-box! *errors* (hash-insert (unbox *errors*) section text)))
(define (clear-error-for! section) (set-box! *errors* (hash-insert (unbox *errors*) section #f)))
(define (mark-loaded! section) (set-box! *loaded* (hash-insert (unbox *loaded*) section #t)))
(define (loaded? section) (and (hash-try-get (unbox *loaded*) section) #t))
(define (set-data! name v) (set-box! *data* (hash-insert (unbox *data*) name v)))

(define (set-info! name info)
  (set-data! "__info" (hash-insert (or (hash-try-get (unbox *data*) "__info") (hash)) name info)))

(define (clamp-cursor!)
  (set-box! *cursor* (max 0 (min (unbox *cursor*) (- (length (visible-rows)) 1)))))

;; Run `thunk` (which changes the data) and keep the cursor on the same row.
(define (keep-cursor! thunk)
  (let* ([row (current-row (visible-rows))]
         [key (and row (hash-ref row 'key))])
    (thunk)
    (let ([i (and key (row-by-key (visible-rows) key))])
      (when i (set-box! *cursor* i)))))

(define (builds-data? name)
  (or (starts-with-str? name "triggers:") (starts-with-str? name "buildvars:") (starts-with-str? name "bsettings:")
      (starts-with-str? name "bpreviews:") (starts-with-str? name "bpreview:")))

;; Data that is simply absent when a Worker doesn't use it (Builds, Previews).
(define (optional-data? name)
  (or (builds-data? name) (starts-with-str? name "wbase:") (starts-with-str? name "wpreviews:")))

(define (section-result! name r)
  (cond
    ;; a Worker that isn't connected to Git has no triggers
    [(and (starts-with-str? name "pdeploy:") (equal? (car r) 'error) (equal? (cadr r) 'not-found))
     (set-error-for! name "This Preview has no deployment yet")
     (mark-loaded! name)]
    [(and (optional-data? name) (equal? (car r) 'error) (equal? (cadr r) 'not-found))
     (set-data! name (if (member (car (split-many name ":")) '("triggers" "wpreviews" "bpreviews")) '() (parse-section name (hash) (now))))
     (clear-error-for! name)
     (mark-loaded! name)]
    ;; the Builds API only takes user-owned tokens: that must not close the panel
    [(and (builds-data? name) (equal? (car r) 'error) (member (cadr r) '(auth permission)))
     (set-error-for! name "Builds need a user-owned token with Account › Workers Builds Configuration › Read (Edit to change them)")
     (mark-loaded! name)]
    [else (section-result-plain! name r)]))

(define (section-result-plain! name r)
  (if (equal? (car r) 'ok)
      (begin
        (set-data! name (parse-section name (cadr r) (now)))
        (set-info! name (caddr r))
        (clear-error-for! name))
      (if (member (cadr r) FATAL-KINDS)
          (set-box! *fatal* (cons (cadr r) (caddr r)))
          (set-error-for! name (caddr r))))
  (mark-loaded! name))

;; Load `name` (a section or the children of an item). Results of an older refresh are dropped.
(define (load-section! g name)
  (let ([req (section-request name (ctx))])
    (if (not req)
        (begin (set-error-for! name "No account: pick one under Accounts") (mark-loaded! name))
        (begin
          (set-box! *loading* (+ 1 (unbox *loading*)))
          (request! req name #f
                    (lambda (r)
                      (when (equal? g (unbox *gen*))
                        (set-box! *loading* (max 0 (- (unbox *loading*) 1)))
                        (keep-cursor! (lambda () (section-result! name r)))
                        (clamp-cursor!)
                        (helix.redraw))))))))

(define (reload! name) (load-section! (unbox *gen*) name))

(define (expanded? key) (and (member key (unbox *expanded*)) #t))
(define (section-expanded? name) (expanded? (string-append "sec:" name)))

(define (worker-tag name)
  (let ([w (filter (lambda (w) (equal? (hash-ref w 'name) name)) (or (hash-try-get (unbox *data*) "workers") '()))])
    (and (pair? w) (not (equal? (hash-ref (car w) 'tag) "")) (hash-ref (car w) 'tag))))

;; What an open node needs loaded. An expanded Worker: its production settings, Previews and
;; Builds; a Preview: its deployment and its build settings; a build trigger: its variables.
(define (loads-for-key key)
  (let ([after (lambda (p) (substring key (string-length p) (string-length key)))])
    (cond
      [(starts-with-str? key "item:workers:")
       (let* ([n (after "item:workers:")] [tag (worker-tag n)])
         (append (list (string-append "wsettings:" n) (string-append "wbase:" n) (string-append "wpreviews:" n))
                 (if tag (list (string-append "triggers:" tag) (string-append "bsettings:" tag) (string-append "bpreviews:" tag)) '())))]
      [(starts-with-str? key "item:pages:") (list (string-append "pages-project:" (after "item:pages:")))]
      [(starts-with-str? key "item:kv:") (list (string-append "kv-keys:" (after "item:kv:")))]
      [(starts-with-str? key "item:zones:") (list (string-append "dns:" (after "item:zones:")))]
      [(starts-with-str? key "trig:") (list (string-append "buildvars:" (after "trig:")))]
      ;; pv:WORKER:SLUG:ID:TAG
      [(starts-with-str? key "pv:")
       (let ([parts (split-many (after "pv:") ":")])
         (append (list (string-append "pdeploy:" (list-ref parts 0) ":" (list-ref parts 1)))
                 (if (and (> (length parts) 3) (not (equal? (list-ref parts 3) "")))
                     (list (string-append "bpreview:" (list-ref parts 3) ":" (list-ref parts 2)))
                     '())))]
      [else '()])))

;; The section a node key lives in.
(define (key-section key)
  (cond [(starts-with-str? key "item:") (cadr (split-many key ":"))]
        [(or (starts-with-str? key "trig:") (starts-with-str? key "pv:")) "workers"]
        [else #f]))

;; Everything the open nodes of open sections need.
(define (expanded-children)
  (apply append
         (map loads-for-key
              (filter (lambda (k) (let ([sec (key-section k)]) (and sec (section-expanded? sec)))) (unbox *expanded*)))))

(define (env-or-false name)
  (let ([v (with-handler (lambda (_) #f) (env-var name))])
    (and (string? v) (not (equal? v "")) v)))

(define (wanted-account) (or (unbox *account-id*) (env-or-false "CLOUDFLARE_ACCOUNT_ID")))

(define (load-everything! g)
  ;; the accounts are loaded already (load-accounts!)
  (for-each (lambda (n) (load-section! g n))
            (filter (lambda (n) (and (section-expanded? n) (not (equal? n "accounts")))) SECTIONS))
  (for-each (lambda (n) (load-section! g n)) (expanded-children)))

;; The accounts, then the open sections. `then` runs once the account is known.
(define (load-accounts! g then)
  (request! (section-request "accounts" (ctx)) "accounts" #f
            (lambda (r)
              (when (equal? g (unbox *gen*))
                (section-result! "accounts" r)
                (let* ([accts (or (hash-try-get (unbox *data*) "accounts") '())]
                       [wanted (wanted-account)]
                       [picked (pick-account accts wanted (account-id))])
                  ;; a configured id still works when the token can't list accounts
                  (set-box! *account* (or picked (and wanted (hash 'id wanted 'name wanted)))))
                (then)
                (helix.redraw)))))

;; Everything: verify the token (it tells whether the API can be used at all, and whether it is
;; a user or an account token), the accounts, then every open section and child list.
(define (refresh-all!)
  (let ([g (+ 1 (unbox *gen*))])
    (set-box! *gen* g)
    (set-box! *loading* 1)
    (set-box! *errors* (hash))
    (set-box! *loaded* (hash))
    (let ([done! (lambda ()
                   (set-box! *loading* 0)
                   (load-everything! g))]
          [fatal! (lambda (r)
                    (set-box! *loading* 0)
                    (set-box! *token* #f)
                    (set-box! *fatal* (cons (cadr r) (caddr r))))])
      (request! (verify-request 'user #f) "tokens" #f
                (lambda (r)
                  (when (equal? g (unbox *gen*))
                    (cond
                      [(equal? (car r) 'ok)
                       (set-box! *fatal* #f)
                       (set-box! *token* (parse-verify (cadr r) 'user))
                       (load-accounts! g done!)]
                      ;; not a user token: an account-owned token verifies under its account
                      [(member (cadr r) '(auth permission))
                       (set-box! *token* (hash 'id "" 'status "" 'expires "" 'kind 'account))
                       (load-accounts! g
                                       (lambda ()
                                         (if (not (account-id))
                                             (fatal! r)
                                             (request! (verify-request 'account (account-id)) "tokens" #f
                                                       (lambda (r2)
                                                         (when (equal? g (unbox *gen*))
                                                           (if (equal? (car r2) 'ok)
                                                               (begin
                                                                 (set-box! *fatal* #f)
                                                                 (set-box! *token* (parse-verify (cadr r2) 'account))
                                                                 (done!))
                                                               (fatal! r))
                                                           (helix.redraw)))))))]
                      [else (fatal! r)])
                    (helix.redraw)))))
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
                 (if (loaded? name)
                     (for-each reload! (filter (lambda (c) (not (loaded? c))) (expanded-children)))
                     (begin (reload! name)
                            (for-each reload! (filter (lambda (c) (not (loaded? c))) (expanded-children))))))]
              ;; a Worker opens on its Production environment
              [(starts-with-str? key "item:workers:")
               (set-box! *expanded* (set-add (unbox *expanded*) (string-append "prod:" (substring key 13 (string-length key)))))
               (for-each reload! (loads-for-key key))]
              ;; config, keys and records load each time their node opens
              [else (for-each reload! (loads-for-key key))]))))))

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

;;; --- describe --------------------------------------------------------------------------

(define (open-file! path)
  (set-box! *focused?* #f)
  (with-handler
   (lambda (e) (fail! (string-append "cannot open the file: " (to-string e))))
   (begin
     (helix.open path)
     (helix.reload))))

;; d: the JSON the API returned for the row (a token's never holds its value).
(define (describe! row)
  (let* ([owner (row-owner row)]
         [it (or (row-item row) (row-parent row))]
         [section (or (row-section row) "")]
         ;; a Worker or a Pages project: its settings, once loaded
         [config (and owner (member (car owner) '("workers" "pages"))
                      (member (kind-of row) '(item group setting env))
                      (let ([c (hash-try-get (unbox *data*) (string-append (if (equal? (car owner) "workers") "wsettings:" "pages-project:")
                                                                           (hash-ref (cdr owner) 'name)))])
                        (and c (hash-ref c 'raw))))])
    (if (not it)
        (fail! "select an item first")
        (let* ([path (string-append (tmp-dir) "/hx-cloudflare/" section "-" (safe-name (hash-ref it 'key)) (if config "-settings" "") ".json")]
               [res (write-file! path (json-stringify (or config (hash-ref it 'raw))))])
          (if (equal? res #t)
              (open-file! path)
              (fail! (string-append "cannot write " path ": " res)))))))

;;; --- accounts --------------------------------------------------------------------------

(define (use-account! row)
  (let ([it (row-item row)])
    (cond
      [(not (and it (in-section? row "accounts"))) (fail! "u switches account, move to one under Accounts")]
      [(equal? (hash-ref it 'id) (account-id)) (message! 'info (string-append (hash-ref it 'name) " is already the active account"))]
      [else
       (set-box! *account-id* (hash-ref it 'id))
       (set-box! *account* it)
       (let ([accts (hash-try-get (unbox *data*) "accounts")])
         (set-box! *data* (if accts (hash "accounts" accts) (hash))))
       (set-box! *expanded* (filter (lambda (k) (not (starts-with-str? k "item:"))) (unbox *expanded*)))
       (refresh-all!)
       (message! 'info (string-append "account: " (hash-ref it 'name)))])))

;;; --- API tokens ------------------------------------------------------------------------

(define (current-token? it)
  (let ([t (unbox *token*)]) (and t (equal? (hash-ref t 'id) (hash-ref it 'id)))))

(define (copy-secret! value what)
  (set-register! #\+ (list value))
  (message! 'info (string-append what " copied to the clipboard. Cloudflare shows it only once")))

(define (token-value result)
  (cond [(string? result) result]
        [(hash? result) (json-ref result "value" "")]
        [else ""]))

;; a in API tokens: a name, then the permissions by name ("Workers Scripts Write, DNS Read").
;; Account permissions apply to the active account, zone permissions to all of its zones.
(define (create-token!)
  (ask-input! "new token name: " "" #f
              (lambda (name)
                (if (equal? (trim name) "")
                    (fail! "the token needs a name")
                    (with-perm-groups
                     (lambda (groups)
                       (ask-input! "permissions (comma separated, e.g. Workers Scripts Write, DNS Read): " "" #f
                                   (lambda (text)
                                     (let* ([m (match-permissions groups text)]
                                            [body (token-create-body name (car m) (account-id))])
                                       (cond
                                         [(pair? (cdr m)) (fail! (string-append "no permission (or several) named: " (string-join (cdr m) ", ")))]
                                         [(not (car body)) (fail! (cdr body))]
                                         [else
                                          (ask! (string-append "Create the token " (trim name) " with "
                                                               (string-join (map (lambda (g) (hash-ref g 'name)) (car m)) ", ")
                                                               " on " (hash-ref (unbox *account*) 'name)
                                                               "? Its value goes to the clipboard only.")
                                                (lambda ()
                                                  (change! (list "POST" (token-base (token-kind) (account-id)) (cdr body))
                                                           (string-append "creating " (trim name))
                                                           (lambda (result) (copy-secret! (token-value result) (string-append "token " (trim name))))
                                                           '("tokens"))))]))))))))))

;; Call `then` with the permission groups, loading them the first time.
(define (with-perm-groups then)
  (let ([groups (hash-try-get (unbox *data*) "perm-groups")])
    (if (and groups (pair? groups))
        (then groups)
        (begin
          (message! 'info "loading the permission names…")
          (request! (section-request "perm-groups" (ctx)) "perm-groups" #f
                    (lambda (r)
                      (if (equal? (car r) 'ok)
                          (let ([gs (parse-section "perm-groups" (cadr r) (now))])
                            (set-data! "perm-groups" gs)
                            (set-box! *message* #f)
                            (then gs))
                          (fail! (caddr r)))
                      (helix.redraw)))))))

(define (token-row-item row)
  (let ([o (row-owner row)]) (and o (equal? (car o) "tokens") (cdr o))))

;; R: a new value for the token; the old one stops working at once.
(define (roll-token! row)
  (let ([it (token-row-item row)])
    (if (not it)
        (fail! "R rolls an API token, move to one")
        (ask! (string-append "Roll " (hash-ref it 'name) "? The current value stops working now"
                             (if (current-token? it) ", including in this panel until you save the new one" "")
                             ". The new value goes to the clipboard.")
              (lambda ()
                (change! (roll-request (token-kind) (account-id) (hash-ref it 'id))
                         (string-append "rolling " (hash-ref it 'name))
                         (lambda (result) (copy-secret! (token-value result) (string-append "new value of " (hash-ref it 'name))))
                         '("tokens")))))))

;; e: disable an active token (asks), or enable a disabled one.
(define (toggle-token! row)
  (let ([it (token-row-item row)])
    (if (not it)
        (fail! "e enables or disables an API token, move to one")
        (let* ([active? (not (equal? (hash-ref it 'status) "disabled"))]
               [new (if active? "disabled" "active")]
               [run (lambda ()
                      (change! (list "PUT" (string-append (token-base (token-kind) (account-id)) "/" (url-encode (hash-ref it 'id)))
                                     (token-status-body (hash-ref it 'raw) new))
                               (string-append (if active? "disabling " "enabling ") (hash-ref it 'name))
                               (lambda (_) (message! 'info (string-append (hash-ref it 'name) (if active? " disabled" " enabled"))))
                               '("tokens")))])
          (if active?
              (ask! (string-append "Disable " (hash-ref it 'name) "? Everything using it gets refused"
                                   (if (current-token? it) ", including this panel" "") ".")
                    run)
              (run))))))

(define (delete-token! it)
  (ask! (string-append "Delete the token " (hash-ref it 'name) "? Everything using it gets refused"
                       (if (current-token? it) ", including this panel" "") ". This can't be undone.")
        (lambda ()
          (set-box! *expanded* (set-remove (unbox *expanded*) (string-append "item:tokens:" (hash-ref it 'key))))
          (change! (token-delete-request (token-kind) (account-id) (hash-ref it 'id))
                   (string-append "deleting " (hash-ref it 'name))
                   (lambda (_) (message! 'info (string-append (hash-ref it 'name) " deleted")))
                   '("tokens")))))

;;; --- Worker and Pages config ---------------------------------------------------------

(define (pages-label p env) (if env (string-append (hash-ref p 'name) " · " (env-title env)) (hash-ref p 'name)))

(define (pages-name p) (string-append "pages-project:" (hash-ref p 'name)))

(define (loaded-config name)
  (let ([c (hash-try-get (unbox *data*) name)])
    (or c (begin (fail! "the settings haven't loaded yet, press r") #f))))

(define (valid-name-or-fail! name what)
  (or (valid-secret-name? name)
      (begin (fail! (string-append "a " what " name has letters, digits and _, and does not start with a digit")) #f)))

(define (pages-change! p body doing done)
  (change! (pages-patch (account-id) (hash-ref p 'name) body) doing
           (lambda (_) (message! 'info (string-append done ". It applies from the next deployment")))
           (list (pages-name p))))

;;; --- Worker environments (targets, see model.scm) -----------------------------------------

;; Send a change built by var-change-request / setting-change-request, then reload its env.
(define (target-change! t r doing done)
  (if (car r)
      (change! (cdr r) doing (lambda (_) (message! 'info (string-append done (change-note t)))) (hash-ref t 'reload))
      (fail! (cdr r))))

(define (set-target-var! t name type value)
  (if (and (secret-type? type) (equal? value ""))
      (fail! "empty value, the secret was not changed")
      (target-change! t (var-change-request t (account-id) name type value)
                      (string-append "saving " name) (string-append name " saved in " (target-label t)))))

(define (new-target-var! t secret?)
  (let ([what (if secret? "secret" "variable")])
    (ask-input! (string-append "new " what " in " (target-label t) ": ") "" #f
                (lambda (name)
                  (let ([name (trim name)])
                    (when (valid-name-or-fail! name what)
                      (ask-input! (string-append name " value (" (target-label t) "): ") "" secret?
                                  (lambda (v) (set-target-var! t name (if secret? "secret_text" "plain_text") v)))))))))

(define (edit-target-var! t var)
  (let* ([name (hash-ref var 'name)]
         [type (let ([ty (hash-ref var 'type)]) (if (equal? ty "") "plain_text" ty))]
         [secret? (secret-type? type)])
    (ask-input! (string-append name (if secret? " new value (" (if (equal? type "json") " JSON (" " (")) (target-label t) "): ")
                (if secret? "" (hash-ref var 'value)) secret?
                (lambda (v) (set-target-var! t name type v)))))

(define (delete-target-var! t var)
  (let ([name (hash-ref var 'name)] [type (hash-ref var 'type)])
    (ask! (string-append "Remove " name " from " (target-label t) "?")
          (lambda ()
            (target-change! t (var-change-request t (account-id) name type #f)
                            (string-append "removing " name) (string-append name " removed from " (target-label t)))))))

(define (edit-target-setting! t field label value)
  (let ([send (lambda (text)
                (target-change! t (setting-change-request t (account-id) field text)
                                (string-append "updating " (target-label t)) (string-append (target-label t) " updated")))])
    (cond
      [(not (hash-try-get t 'kind)) (fail! "move to a setting")]
      [(member field TOGGLE-FIELDS)
       (ask! (string-append "Turn " label (if (equal? value "on") " off" " on") " for " (target-label t) "?") (lambda () (send "")))]
      [(member field '(placement usage-model)) (fail! "change this one in the dashboard (w)")]
      [else
       (ask-input! (string-append label (if (member field '(branches excludes compat-flags)) ", comma separated (" " (") (target-label t) "): ")
                   value #f send)])))

;; Pages variables and secrets belong to one environment: Production or Preview.
(define (set-pages-var! p env name type value)
  (if (and (equal? type "secret_text") (equal? value ""))
      (fail! "empty value, the secret was not changed")
      (pages-change! p (pages-var-body env name type value)
                     (string-append "saving " name)
                     (string-append name " saved in " (pages-label p env)))))

(define (new-pages-var! p env secret?)
  (let ([what (if secret? "secret" "variable")])
    (ask-input! (string-append "new " what " in " (pages-label p env) ": ") "" #f
                (lambda (name)
                  (let ([name (trim name)])
                    (when (valid-name-or-fail! name what)
                      (ask-input! (string-append name " value (" (pages-label p env) "): ") "" secret?
                                  (lambda (v) (set-pages-var! p env name (if secret? "secret_text" "plain_text") v)))))))))

(define (edit-pages-var! p env var secret?)
  (let ([name (hash-ref var 'name)])
    (ask-input! (string-append name (if secret? " new value (" " (") (pages-label p env) "): ") (if secret? "" (hash-ref var 'value)) secret?
                (lambda (v) (set-pages-var! p env name (if secret? "secret_text" "plain_text") v)))))

(define (delete-pages-var! p env var secret?)
  (let ([name (hash-ref var 'name)])
    (ask! (string-append "Remove the " (if secret? "secret " "variable ") name " from " (pages-label p env) "?")
          (lambda ()
            (pages-change! p (pages-var-body env name "plain_text" #f)
                           (string-append "removing " name) (string-append name " removed from " (pages-label p env)))))))

(define (edit-pages-setting! p env field label value)
  (let ([proj (loaded-config (pages-name p))])
    (when proj
      (if (not (member field '(branch build-command dest root compat-date compat-flags)))
          (fail! "change this one in the dashboard (w)")
          (ask-input! (string-append label " (" (pages-label p env) "): ") value #f
                      (lambda (text)
                        (let ([b (pages-setting-body field env text proj)])
                          (if (car b)
                              (pages-change! p (cdr b) (string-append "updating " (pages-label p env)) (string-append (pages-label p env) " updated"))
                              (fail! (cdr b))))))))))

;;; --- KV --------------------------------------------------------------------------------

(define (delete-kv-key! ns key)
  (ask! (string-append "Delete the key " (hash-ref key 'name) " from " (hash-ref ns 'name) "?")
        (lambda ()
          (change! (kv-delete-request (account-id) (hash-ref ns 'id) (hash-ref key 'name))
                   (string-append "deleting " (hash-ref key 'name))
                   (lambda (_) (message! 'info (string-append (hash-ref key 'name) " deleted")))
                   (list (string-append "kv-keys:" (hash-ref ns 'id)))))))

;;; --- keys that depend on the row -------------------------------------------------------

;; The row's data, or an empty hash.
(define (data-of row) (or (row-data row) (hash)))

;; a / n: add something where the row is: under Variables a variable, under Secrets a secret,
;; in the Worker or Pages environment the row belongs to.
(define (add-in-section! row)
  (let* ([section (row-section row)]
         [d (data-of row)]
         [parent (hash-try-get d 'parent)]
         [env (hash-try-get d 'env)])
    (cond
      [(equal? section "tokens") (create-token!)]
      [(equal? section "tvars") (new-target-var! (hash-ref d 'target) #f)]
      [(equal? section "tsecrets") (new-target-var! (hash-ref d 'target) #t)]
      [(equal? section "pvars") (new-pages-var! parent env #f)]
      [(equal? section "psecrets") (new-pages-var! parent env #t)]
      [(member section '("workers" "tset" "tbindings"))
       (fail! "move to Variables or Secrets of an environment (Production, Previews base, a Preview) or of a Build")]
      [(member section '("pages" "psettings" "pbindings")) (fail! "expand Production or Preview, then move to its Variables or Secrets")]
      [else (fail! "a creates an API token, or a variable or secret of a Worker or Pages project")])))

;; e / ret on a setting: change it. e on a variable or secret: a new value. e on a token: on / off.
(define (edit-row! row)
  (let* ([section (row-section row)]
         [d (data-of row)]
         [parent (hash-try-get d 'parent)]
         [env (hash-try-get d 'env)]
         [it (row-item row)])
    (cond
      [(and it (member section '("tvars" "tsecrets"))) (edit-target-var! (hash-ref d 'target) it)]
      [(and it (equal? section "pvars")) (edit-pages-var! parent env it #f)]
      [(and it (equal? section "psecrets")) (edit-pages-var! parent env it #t)]
      [(and (equal? (kind-of row) 'setting) (equal? section "tset"))
       (edit-target-setting! (hash-ref d 'target) (hash-ref d 'field) (hash-ref row 'label) (hash-ref d 'value))]
      [(and (equal? (kind-of row) 'setting) (equal? section "psettings"))
       (edit-pages-setting! parent env (hash-ref d 'field) (hash-ref row 'label) (hash-ref d 'value))]
      [(token-row-item row) (toggle-token! row)]
      [(member section '("tbindings" "pbindings")) (fail! "bindings are read-only here: w opens the dashboard")]
      [else (fail! "e changes a setting, a variable or a secret, or turns a token on or off")])))

;; x: delete what the row is, after asking.
(define (delete-row! row)
  (let* ([section (row-section row)]
         [d (data-of row)]
         [parent (hash-try-get d 'parent)]
         [env (hash-try-get d 'env)]
         [it (row-item row)])
    (cond
      [(and (equal? (kind-of row) 'item) (equal? section "tokens")) (delete-token! it)]
      [(and it (member section '("tvars" "tsecrets"))) (delete-target-var! (hash-ref d 'target) it)]
      [(and it (equal? section "pvars")) (delete-pages-var! parent env it #f)]
      [(and it (equal? section "psecrets")) (delete-pages-var! parent env it #t)]
      [(and it (equal? section "kv-keys")) (delete-kv-key! parent it)]
      [else (fail! "x deletes a token, a variable, a secret or a KV key")])))

;;; --- browser and clipboard -------------------------------------------------------------

(define (row-url row)
  (let ([o (row-owner row)])
    (cond
      [o (dash-url (car o) (cdr o) (account-id) (token-kind))]
      [(row-section row) (section-url (row-section row) (account-id) (token-kind))]
      [else #f])))

(define (open-web! row)
  (let ([url (and row (row-url row))])
    (if (and url (starts-with-str? url "https://"))
        (open-url-async url (lambda (res)
                              (if (car res)
                                  (message! 'info (string-append "opened " url))
                                  (fail! "could not open the browser"))))
        (fail! "nothing to open here"))))

(define (copy! text)
  (set-register! #\+ (list text))
  (message! 'info (string-append "copied " (if (> (string-length text) 60) (string-append (substring text 0 57) "…") text))))

;; y: the name (a DNS record's host name, a permission's name).
(define (copy-name! row)
  (let ([it (row-item row)] [d (row-data row)])
    (cond
      [(and it (in-section? row "dns")) (copy! (hash-ref it 'record-name))]
      [(equal? (kind-of row) 'setting) (copy! (hash-ref (row-data row) 'value))]
      [it (copy! (hash-ref it 'name))]
      [(and d (hash-try-get d 'permission)) (copy! (hash-ref d 'permission))]
      [else (fail! "select an item first")])))

;; Y: the URL or record content, else the id.
(define (copy-address! row)
  (let ([it (or (row-item row) (row-parent row))])
    (cond
      [(not it) (fail! "select an item first")]
      [(not (equal? (item-address it) "")) (copy! (item-address it))]
      [else (copy! (hash-ref it 'key))])))

;; v: copy a KV value. It goes to the clipboard only, never to the screen.
(define (copy-value! row)
  (if (not (in-section? row "kv-keys"))
      (fail! "v copies a KV value, move to a key (Worker secrets can't be read back)")
      (let ([ns (row-parent row)] [key (row-item row)])
        (request! (kv-value-request (account-id) (hash-ref ns 'id) (hash-ref key 'name)) "kv-keys" #t
                  (lambda (r)
                    (if (equal? (car r) 'ok)
                        (begin (set-register! #\+ (list (cadr r)))
                               (message! 'info (string-append "copied the value of " (hash-ref key 'name))))
                        (fail! (caddr r))))))))
