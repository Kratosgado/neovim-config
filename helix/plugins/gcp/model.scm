;; model.scm: pure logic of gcp: parsing the JSON of the gcloud CLI (APIs, API keys, service
;; accounts and their keys and roles, resources), status icons, relative times, console URLs,
;; gcloud arguments, error classification and the tree of rows.
;; Nothing here needs Helix, so it is tested headless (tests/run.sh).
;; Part of gcp, see gcp.scm.

(require "json.scm")

(provide SECTIONS
         section-title
         section-args
         api-search-args
         config-args
         parse-config
         parse-section
         describe-args
         log-args
         console-url
         section-url
         item-address
         vm-action
         enable-api-args
         disable-api-args
         create-api-key-args
         delete-api-key-args
         key-string-args
         parse-api-list
         restrict-api-key-args
         sa-member
         sa-toggle-args
         sa-delete-args
         sa-create-args
         valid-sa-id?
         sa-key-delete-args
         normalize-role
         grant-role-args
         revoke-role-args
         default-key-path
         roles-of
         key-state
         find-api
         classify-error
         build-rows
         row-by-key
         default-expanded
         safe-json
         contains-ci?
         parse-iso
         relative-time
         summary)

;;; --- helpers ---------------------------------------------------------------------------

(define (contains-ci? s sub)
  (or (equal? sub "") (and (string-contains? (string-downcase s) (string-downcase sub)) #t)))

(define (->str v)
  (cond [(string? v) v] [(number? v) (number->string v)] [else ""]))

;; Parse JSON text: (cons #t value) or (cons #f message).
(define (safe-json text)
  (with-handler
   (lambda (e) (cons #f (->str (to-string e))))
   (cons #t (json-parse text))))

(define (list-of v) (if (list? v) v '()))

(define (first-of v) (if (and (list? v) (pair? v)) (car v) (hash)))

;; (dig obj '("a" "b")) -> the value at obj.a.b, or 'none.
(define (dig obj path)
  (if (null? path) obj (dig (json-ref obj (car path) 'none) (cdr path))))

(define (dig-str obj path) (->str (dig obj path)))

;; The first non-empty string among several paths (a path is a key or a list of keys).
(define (dig-first obj paths)
  (let loop ([ps paths])
    (let ([v (and (pair? ps) (dig-str obj (if (string? (car ps)) (list (car ps)) (car ps))))])
      (cond [(null? ps) ""]
            [(not (equal? v "")) v]
            [else (loop (cdr ps))]))))

(define (last-segment s)
  (let ([parts (split-many s "/")])
    (if (null? parts) "" (list-ref parts (- (length parts) 1)))))

;; "projects/p/locations/europe-west1/functions/f" -> "europe-west1"
(define (segment-after s key)
  (let loop ([parts (split-many s "/")])
    (cond [(or (null? parts) (null? (cdr parts))) ""]
          [(equal? (car parts) key) (cadr parts)]
          [else (loop (cdr parts))])))

(define (join-parts parts sep)
  (string-join (filter (lambda (s) (not (equal? s ""))) parts) sep))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

;; Every element satisfies `pred`.
(define (all? pred xs) (or (null? xs) (and (pred (car xs)) (all? pred (cdr xs)))))

;; Strings in ascending order (insertion sort: the lists here are short).
(define (sort-strings xs)
  (let insert-all ([xs xs] [acc '()])
    (if (null? xs)
        acc
        (insert-all (cdr xs)
                    (let ins ([ys acc])
                      (cond [(null? ys) (list (car xs))]
                            [(string<? (car xs) (car ys)) (cons (car xs) ys)]
                            [else (cons (car ys) (ins (cdr ys)))]))))))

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

;; "2024-01-02T03:04:05.123Z" -> seconds since the epoch, or #f. The offset is ignored: gcloud
;; prints UTC for the timestamps shown here.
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

;;; --- faces -----------------------------------------------------------------------------

;; Faces: success failure running queued warning skipped neutral.
(define (icon-of face)
  (cond
    [(equal? face 'success) "✓"]
    [(equal? face 'failure) "✗"]
    [(equal? face 'running) "●"]
    [(equal? face 'queued) "◌"]
    [(equal? face 'warning) "!"]
    [else "○"]))

(define (face-of-run ready)
  (cond [(equal? ready "True") 'success]
        [(equal? ready "False") 'failure]
        [(equal? ready "Unknown") 'running]
        [else 'neutral]))

(define (face-of-function state)
  (cond [(equal? state "ACTIVE") 'success]
        [(member state '("FAILED" "STATE_UNSPECIFIED")) 'failure]
        [(member state '("DEPLOYING" "DELETING")) 'running]
        [(equal? state "") 'neutral]
        [else 'warning]))

(define (face-of-vm status)
  (cond [(equal? status "RUNNING") 'success]
        [(member status '("PROVISIONING" "STAGING" "STOPPING" "SUSPENDING" "REPAIRING")) 'running]
        [(member status '("TERMINATED" "STOPPED" "SUSPENDED")) 'skipped]
        [else 'neutral]))

(define (face-of-cluster status)
  (cond [(equal? status "RUNNING") 'success]
        [(member status '("PROVISIONING" "RECONCILING" "STOPPING")) 'running]
        [(member status '("ERROR" "DEGRADED")) 'failure]
        [else 'neutral]))

;;; --- sections --------------------------------------------------------------------------

;; Section names, in the order of the panel. A section loads the first time it is expanded; the
;; credential sections start expanded, the resource sections start collapsed.
(define SECTIONS
  '("projects" "apis" "api-keys" "service-accounts" "oauth" "secrets" "run" "functions" "compute" "gke" "buckets"))

(define (section-title name)
  (cond [(equal? name "projects") "Projects"]
        [(equal? name "apis") "Enabled APIs & services"]
        [(equal? name "api-keys") "API keys"]
        [(equal? name "service-accounts") "Service accounts"]
        [(equal? name "oauth") "OAuth clients"]
        [(equal? name "secrets") "Secret Manager"]
        [(equal? name "run") "Cloud Run"]
        [(equal? name "functions") "Cloud Functions"]
        [(equal? name "compute") "Compute Engine"]
        [(equal? name "gke") "Kubernetes Engine"]
        [else "Cloud Storage"]))

(define (default-expanded)
  (map (lambda (s) (string-append "sec:" s)) '("apis" "api-keys" "service-accounts" "oauth" "secrets")))

(define (project-flag project) (if project (list (string-append "--project=" project)) '()))

;; `gcloud config list --format=json`
(define (config-args) (list "config" "list" "--format=json"))

;; {"core": {"account": ..., "project": ...}} -> (hash 'account 'project), empty strings when unset.
(define (parse-config v)
  (hash 'account (dig-str v '("core" "account")) 'project (dig-str v '("core" "project"))))

;; gcloud arguments that list a section as JSON, or #f for a section with nothing to load
;; (OAuth clients: gcloud has no command for them). "iam" is the project's IAM policy, loaded with
;; the service accounts for their roles; "sa-keys:EMAIL" are the keys of one service account.
(define (section-args name project)
  (cond
    [(equal? name "oauth") #f]
    [(starts-with-str? name "sa-keys:")
     (append (list "iam" "service-accounts" "keys" "list"
                   (string-append "--iam-account=" (substring name 8 (string-length name)))
                   "--managed-by=user" "--format=json")
             (project-flag project))]
    [(equal? name "iam") (list "projects" "get-iam-policy" (or project "") "--format=json")]
    [else
     (append
      (cond
        [(equal? name "projects") (list "projects" "list" "--limit=300")]
        [(equal? name "apis") (list "services" "list" "--enabled")]
        [(equal? name "api-keys") (list "services" "api-keys" "list")]
        [(equal? name "service-accounts") (list "iam" "service-accounts" "list")]
        [(equal? name "run") (list "run" "services" "list")]
        [(equal? name "functions") (list "functions" "list")]
        [(equal? name "compute") (list "compute" "instances" "list")]
        [(equal? name "gke") (list "container" "clusters" "list")]
        [(equal? name "buckets") (list "storage" "buckets" "list")]
        [else (list "secrets" "list")])
      (list "--format=json")
      (if (equal? name "projects") '() (project-flag project)))]))

;; Search the APIs that can be enabled: names or titles that contain `term`.
(define (api-search-args term project)
  (append (list "services" "list" "--available" "--limit=60" "--format=json"
                (string-append "--filter=config.name:" (gcloud-filter-value term)
                               " OR config.title:" (gcloud-filter-value term)))
          (project-flag project)))

;; A value for a gcloud --filter, quoted so spaces and operators stay literal.
(define (gcloud-filter-value s)
  (string-append "\"" (list->string (filter (lambda (c) (not (member c '(#\" #\\)))) (string->list s))) "\""))

;;; --- parsing the gcloud JSON -----------------------------------------------------------

;; Every item has: 'key (unique in its section) 'name 'detail (dim text on the right) 'face 'icon
;; 'status (raw text) 'address (URL or IP, or "") 'updated (ISO time or "") and, as the section needs,
;; 'region 'zone 'id.

(define (parse-run v)
  (map (lambda (o)
         (let* ([name (dig-str o '("metadata" "name"))]
                [region (dig-str o '("metadata" "labels" "cloud.googleapis.com/location"))]
                [conds (list-of (dig o '("status" "conditions")))]
                [ready (let loop ([cs conds])
                         (cond [(null? cs) ""]
                               [(equal? (dig-str (car cs) '("type")) "Ready") (dig-str (car cs) '("status"))]
                               [else (loop (cdr cs))]))]
                [face (face-of-run ready)])
           (hash 'key (string-append region "/" name) 'name name 'region region
                 'detail region 'face face 'icon (icon-of face) 'status ready
                 'address (dig-str o '("status" "url")) 'updated "")))
       (list-of v)))

(define (parse-functions v)
  (map (lambda (o)
         (let* ([full (dig-str o '("name"))]
                [name (last-segment full)]
                [region (segment-after full "locations")]
                [state (dig-str o '("state"))]
                [face (face-of-function state)])
           (hash 'key (string-append region "/" name) 'name name 'region region
                 'detail (join-parts (list region (dig-first o '("runtime" ("buildConfig" "runtime")))) " · ")
                 'face face 'icon (icon-of face) 'status state
                 'address (dig-first o '(("serviceConfig" "uri") ("httpsTrigger" "url")))
                 'updated (dig-first o '("updateTime")))))
       (list-of v)))

(define (parse-compute v)
  (map (lambda (o)
         (let* ([name (dig-str o '("name"))]
                [zone (last-segment (dig-str o '("zone")))]
                [status (dig-str o '("status"))]
                [face (face-of-vm status)]
                [ni (first-of (dig o '("networkInterfaces")))]
                [nat (dig-str (first-of (dig ni '("accessConfigs"))) '("natIP"))]
                [internal (dig-str ni '("networkIP"))])
           (hash 'key (string-append zone "/" name) 'name name 'zone zone 'id (dig-str o '("id"))
                 'detail (join-parts (list zone (last-segment (dig-str o '("machineType")))) " · ")
                 'face face 'icon (icon-of face) 'status status
                 'address (if (equal? nat "") internal nat) 'updated "")))
       (list-of v)))

(define (parse-gke v)
  (map (lambda (o)
         (let* ([name (dig-str o '("name"))]
                [location (dig-first o '("location" "zone"))]
                [status (dig-str o '("status"))]
                [face (face-of-cluster status)]
                [nodes (dig-str o '("currentNodeCount"))])
           (hash 'key (string-append location "/" name) 'name name 'region location
                 'detail (join-parts (list location (dig-str o '("currentMasterVersion"))
                                           (if (equal? nodes "") "" (string-append nodes " nodes")))
                                     " · ")
                 'face face 'icon (icon-of face) 'status status
                 'address (dig-str o '("endpoint")) 'updated "")))
       (list-of v)))

(define (parse-buckets v)
  (map (lambda (o)
         (let ([name (dig-first o '("name" "id"))])
           (hash 'key name 'name name
                 'detail (join-parts (list (dig-str o '("location"))
                                           (dig-first o '("storage_class" "storageClass" "default_storage_class")))
                                     " · ")
                 'face 'neutral 'icon "▣" 'status "" 'address (string-append "gs://" name) 'updated "")))
       (list-of v)))

(define (parse-secrets v)
  (map (lambda (o)
         (let ([name (last-segment (dig-str o '("name")))])
           (hash 'key name 'name name 'detail "" 'face 'neutral 'icon "◆" 'status ""
                 'address "" 'updated (dig-first o '("createTime" "create_time")))))
       (list-of v)))

(define (parse-projects v)
  (map (lambda (o)
         (let ([id (dig-first o '("projectId" "project_id"))])
           (hash 'key id 'name id 'id id 'detail (dig-str o '("name")) 'face 'neutral 'icon "○"
                 'status (dig-str o '("lifecycleState")) 'address "" 'updated "")))
       (filter (lambda (o) (not (equal? (dig-str o '("lifecycleState")) "DELETE_REQUESTED"))) (list-of v))))

;;; --- parsing: APIs and credentials -----------------------------------------------------

;; `services list` (enabled or available): each API with its name and title.
(define (parse-apis v)
  (map (lambda (o)
         (let* ([name (dig-first o '(("config" "name") "name"))]
                [name (last-segment name)]
                [title (dig-str o '("config" "title"))]
                [enabled? (equal? (dig-str o '("state")) "ENABLED")])
           (hash 'key name 'name name 'title (if (equal? title "") name title)
                 'enabled enabled?
                 'detail name 'face (if enabled? 'success 'neutral) 'icon (if enabled? "✓" "+")
                 'status (dig-str o '("state")) 'address "" 'updated "")))
       (list-of v)))

;; The restriction of an API key, as gcloud flags that set it again (one kind at most), so
;; changing the API targets keeps it.
(define (app-restriction-flags r)
  (let ([browser (list-of (dig r '("browserKeyRestrictions" "allowedReferrers")))]
        [server (list-of (dig r '("serverKeyRestrictions" "allowedIps")))]
        [android (list-of (dig r '("androidKeyRestrictions" "allowedApplications")))]
        [ios (list-of (dig r '("iosKeyRestrictions" "allowedBundleIds")))])
    (cond
      [(pair? browser) (list (string-append "--allowed-referrers=" (string-join (map ->str browser) ",")))]
      [(pair? server) (list (string-append "--allowed-ips=" (string-join (map ->str server) ",")))]
      [(pair? android)
       (map (lambda (a)
              (string-append "--allowed-application=sha1_fingerprint=" (dig-str a '("sha1Fingerprint"))
                             ",package_name=" (dig-str a '("packageName"))))
            android)]
      [(pair? ios) (list (string-append "--allowed-bundle-ids=" (string-join (map ->str ios) ",")))]
      [else '()])))

(define (app-restriction-text r)
  (cond
    [(pair? (list-of (dig r '("browserKeyRestrictions" "allowedReferrers")))) "websites"]
    [(pair? (list-of (dig r '("serverKeyRestrictions" "allowedIps")))) "IP addresses"]
    [(pair? (list-of (dig r '("androidKeyRestrictions" "allowedApplications")))) "Android apps"]
    [(pair? (list-of (dig r '("iosKeyRestrictions" "allowedBundleIds")))) "iOS apps"]
    [else ""]))

;; `services api-keys list`. 'targets: list of (cons service methods) the key may call.
(define (parse-api-keys v)
  (map (lambda (o)
         (let* ([full (dig-str o '("name"))]
                [r (dig o '("restrictions"))]
                [targets (map (lambda (t) (cons (dig-str t '("service")) (map ->str (list-of (dig t '("methods"))))))
                              (list-of (dig r '("apiTargets"))))]
                [app (app-restriction-text r)]
                [api-text (cond [(null? targets) ""]
                                [(= (length targets) 1) (car (car targets))]
                                [else (string-append (number->string (length targets)) " APIs")])]
                [restricted? (or (pair? targets) (not (equal? app "")))]
                [label (dig-str o '("displayName"))])
           (hash 'key (last-segment full) 'name (if (equal? label "") (last-segment full) label)
                 'full full 'uid (dig-first o '("uid" ("name")))
                 'targets targets 'app-flags (app-restriction-flags r)
                 'restricted restricted?
                 'detail (if restricted? (join-parts (list api-text app) " · ") "unrestricted")
                 'face (if restricted? 'success 'warning) 'icon (if restricted? "⚿" "!")
                 'status "" 'address "" 'updated (dig-str o '("createTime")))))
       (list-of v)))

;; `iam service-accounts list`
(define (parse-service-accounts v)
  (map (lambda (o)
         (let ([email (dig-str o '("email"))]
               [disabled? (equal? (dig o '("disabled")) #true)])
           (hash 'key email 'name email 'email email 'id (dig-str o '("uniqueId"))
                 'title (dig-str o '("displayName")) 'disabled disabled?
                 'detail (if disabled? (join-parts (list "disabled" (dig-str o '("displayName"))) " · ") (dig-str o '("displayName")))
                 'face (if disabled? 'skipped 'neutral) 'icon (if disabled? "○" "◎")
                 'status (if disabled? "DISABLED" "ENABLED") 'address "" 'updated "")))
       (list-of v)))

;; `iam service-accounts keys list`: user-managed keys.
(define (parse-sa-keys v)
  (map (lambda (o)
         (let ([id (last-segment (dig-str o '("name")))])
           (hash 'key id 'name id 'id id
                 'created (dig-str o '("validAfterTime"))
                 'expires (dig-str o '("validBeforeTime"))
                 'disabled (equal? (dig o '("disabled")) #true))))
       (list-of v)))

;; `projects get-iam-policy`: the bindings as (hash 'role 'members).
(define (parse-iam v)
  (map (lambda (b) (hash 'role (dig-str b '("role")) 'members (map ->str (list-of (dig b '("members"))))))
       (list-of (dig v '("bindings")))))

;; The project roles of a member ("serviceAccount:EMAIL"), sorted.
(define (roles-of bindings who)
  (sort-strings (map (lambda (b) (hash-ref b 'role))
                     (filter (lambda (b) (member who (hash-ref b 'members))) bindings))))

;; A user-managed key: (list face icon detail). Keys older than 90 days get a warning, like the
;; console's key age recommendation; expired keys are failures.
(define KEY-OLD-DAYS 90)

(define (key-state k now)
  (let* ([created (parse-iso (hash-ref k 'created))]
         [expires (parse-iso (hash-ref k 'expires))]
         [never? (or (not expires) (> expires (+ now (* 86400 365 100))))]
         [age-days (if created (quotient (max 0 (- now created)) 86400) 0)]
         [created-text (let ([t (relative-time (hash-ref k 'created) now)]) (if (equal? t "") "" (string-append "created " t)))]
         [expires-text (cond [never? "never expires"]
                             [(< expires now) "expired"]
                             [else (string-append "expires in " (number->string (quotient (- expires now) 86400)) "d")])])
    (cond
      [(hash-ref k 'disabled) (list 'skipped "○" (join-parts (list "disabled" created-text) " · "))]
      [(and (not never?) (< expires now)) (list 'failure "✗" (join-parts (list created-text "expired") " · "))]
      [(> age-days KEY-OLD-DAYS)
       (list 'warning "!" (join-parts (list created-text (string-append "older than " (number->string KEY-OLD-DAYS) "d") expires-text) " · "))]
      [else (list 'neutral "⚿" (join-parts (list created-text expires-text) " · "))])))

;; Parsed JSON of a section -> list of items.
(define (parse-section name v)
  (cond [(equal? name "projects") (parse-projects v)]
        [(member name '("apis" "api-search")) (parse-apis v)]
        [(equal? name "api-keys") (parse-api-keys v)]
        [(equal? name "service-accounts") (parse-service-accounts v)]
        [(equal? name "iam") (parse-iam v)]
        [(starts-with-str? name "sa-keys:") (parse-sa-keys v)]
        [(equal? name "run") (parse-run v)]
        [(equal? name "functions") (parse-functions v)]
        [(equal? name "compute") (parse-compute v)]
        [(equal? name "gke") (parse-gke v)]
        [(equal? name "buckets") (parse-buckets v)]
        [else (parse-secrets v)]))

;;; --- per-item commands and links -------------------------------------------------------

(define CONSOLE "https://console.cloud.google.com")

(define (with-project url project)
  (string-append url (if (string-contains? url "?") "&" "?") "project=" (or project "")))

;; The console page of one item.
(define (console-url section item project)
  (let ([name (hash-ref item 'name)])
    (cond
      [(equal? section "projects") (string-append CONSOLE "/home/dashboard?project=" (hash-ref item 'id))]
      [(member section '("apis" "api-search")) (with-project (string-append CONSOLE "/apis/api/" name "/metrics") project)]
      [(equal? section "api-keys") (with-project (string-append CONSOLE "/apis/credentials/key/" (hash-ref item 'key)) project)]
      [(equal? section "service-accounts")
       (with-project (string-append CONSOLE "/iam-admin/serviceaccounts/details/" (hash-ref item 'id)) project)]
      [(equal? section "run")
       (with-project (string-append CONSOLE "/run/detail/" (hash-ref item 'region) "/" name "/metrics") project)]
      [(equal? section "functions")
       (with-project (string-append CONSOLE "/functions/details/" (hash-ref item 'region) "/" name) project)]
      [(equal? section "compute")
       (with-project (string-append CONSOLE "/compute/instancesDetail/zones/" (hash-ref item 'zone) "/instances/" name) project)]
      [(equal? section "gke")
       (with-project (string-append CONSOLE "/kubernetes/clusters/details/" (hash-ref item 'region) "/" name "/details") project)]
      [(equal? section "buckets") (with-project (string-append CONSOLE "/storage/browser/" name) project)]
      [else (with-project (string-append CONSOLE "/security/secret-manager/secret/" name "/versions") project)])))

;; The console page of a whole section.
(define (section-url section project)
  (cond
    [(equal? section "projects") (string-append CONSOLE "/cloud-resource-manager")]
    [(equal? section "apis") (with-project (string-append CONSOLE "/apis/dashboard") project)]
    [(equal? section "api-search") (with-project (string-append CONSOLE "/apis/library") project)]
    [(member section '("api-keys" "oauth")) (with-project (string-append CONSOLE "/apis/credentials") project)]
    [(equal? section "service-accounts") (with-project (string-append CONSOLE "/iam-admin/serviceaccounts") project)]
    [(equal? section "run") (with-project (string-append CONSOLE "/run") project)]
    [(equal? section "functions") (with-project (string-append CONSOLE "/functions/list") project)]
    [(equal? section "compute") (with-project (string-append CONSOLE "/compute/instances") project)]
    [(equal? section "gke") (with-project (string-append CONSOLE "/kubernetes/list/overview") project)]
    [(equal? section "buckets") (with-project (string-append CONSOLE "/storage/browser") project)]
    [else (with-project (string-append CONSOLE "/security/secret-manager") project)]))

;; gcloud arguments that print one item as YAML, or #f (gcloud can't describe an API).
(define (describe-args section item project)
  (let ([name (hash-ref item 'name)])
    (and
     (not (member section '("apis" "api-search")))
     (append
      (cond
        [(equal? section "projects") (list "projects" "describe" (hash-ref item 'id))]
        [(equal? section "api-keys") (list "services" "api-keys" "describe" (hash-ref item 'full))]
        [(equal? section "service-accounts") (list "iam" "service-accounts" "describe" (hash-ref item 'email))]
        [(equal? section "run") (list "run" "services" "describe" name "--region" (hash-ref item 'region))]
        [(equal? section "functions") (list "functions" "describe" name "--region" (hash-ref item 'region))]
        [(equal? section "compute") (list "compute" "instances" "describe" name "--zone" (hash-ref item 'zone))]
        [(equal? section "gke") (list "container" "clusters" "describe" name "--location" (hash-ref item 'region))]
        [(equal? section "buckets") (list "storage" "buckets" "describe" (string-append "gs://" name))]
        [else (list "secrets" "describe" name)])
      (list "--format=yaml")
      (if (member section '("projects" "api-keys")) '() (project-flag project))))))

(define (quoted s) (string-append "\"" s "\""))

(define AUDIT-FORMAT
  "value(timestamp,severity,protoPayload.methodName,protoPayload.authenticationInfo.principalEmail,protoPayload.resourceName,protoPayload.status.message)")
(define APP-FORMAT "value(timestamp,severity,textPayload,jsonPayload.message)")

;; The Cloud Logging filter of an item and its output format, or #f when it has no logs.
;; APIs and service accounts show their audit logs: the calls made to the API, the calls the
;; account made.
(define (log-filter section item)
  (let ([name (quoted (hash-ref item 'name))])
    (cond
      [(equal? section "apis") (cons (string-append "protoPayload.serviceName=" name) AUDIT-FORMAT)]
      [(equal? section "service-accounts")
       (cons (string-append "protoPayload.authenticationInfo.principalEmail=" (quoted (hash-ref item 'email))) AUDIT-FORMAT)]
      [(equal? section "run")
       (cons (string-append "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=" name) APP-FORMAT)]
      [(equal? section "functions")
       (cons (string-append "(resource.type=\"cloud_run_revision\" AND resource.labels.service_name=" name
                            ") OR (resource.type=\"cloud_function\" AND resource.labels.function_name=" name ")")
             APP-FORMAT)]
      [(equal? section "compute")
       (cons (string-append "resource.type=\"gce_instance\" AND resource.labels.instance_id=" (quoted (hash-ref item 'id))) APP-FORMAT)]
      [(equal? section "gke")
       (cons (string-append "resource.type=\"k8s_cluster\" AND resource.labels.cluster_name=" name) APP-FORMAT)]
      [else #f])))

;; gcloud arguments that print the recent log lines of an item (newest first), or #f.
(define (log-args section item project)
  (let ([f (log-filter section item)])
    (and f
         (append (list "logging" "read" (car f) "--limit=200" "--freshness=7d" (string-append "--format=" (cdr f)))
                 (project-flag project)))))

;; The URL, IP or gs:// address of an item, or "".
(define (item-address section item) (hash-ref item 'address))

;; What the s key does to a VM: (cons verb gcloud-args), or (cons #f reason).
(define (vm-action item project)
  (let ([status (hash-ref item 'status)]
        [base (lambda (verb)
                (append (list "compute" "instances" verb (hash-ref item 'name) "--zone" (hash-ref item 'zone))
                        (project-flag project)))])
    (cond
      [(equal? status "RUNNING") (cons "stop" (base "stop"))]
      [(member status '("TERMINATED" "STOPPED")) (cons "start" (base "start"))]
      [(equal? status "SUSPENDED") (cons "resume" (base "resume"))]
      [else (cons #f (string-append (hash-ref item 'name) " is " (string-downcase status)))])))

;;; --- credential commands ---------------------------------------------------------------

(define (enable-api-args name project) (append (list "services" "enable" name) (project-flag project)))
(define (disable-api-args name project) (append (list "services" "disable" name) (project-flag project)))

(define (create-api-key-args display-name project)
  (append (list "services" "api-keys" "create" (string-append "--display-name=" display-name) "--format=json")
          (project-flag project)))

(define (delete-api-key-args key) (list "services" "api-keys" "delete" (hash-ref key 'full)))

(define (key-string-args key) (list "services" "api-keys" "get-key-string" (hash-ref key 'full) "--format=value(keyString)"))

;; "a.googleapis.com, b" -> ("a.googleapis.com" "b.googleapis.com")
(define (parse-api-list text)
  (map (lambda (s) (if (string-contains? s ".") s (string-append s ".googleapis.com")))
       (filter (lambda (s) (not (equal? s ""))) (map trim (split-many text ",")))))

;; Restrict a key to `services`. The existing app restriction (websites, IPs, apps) and the
;; methods of a target that stays are passed again, because update replaces the restrictions.
(define (restrict-api-key-args key services)
  (append (list "services" "api-keys" "update" (hash-ref key 'full))
          (map (lambda (s)
                 (let ([old (assoc s (hash-ref key 'targets))])
                   (string-append "--api-target=service=" s
                                  (if (and old (pair? (cdr old))) (string-append ",methods=" (string-join (cdr old) ":")) ""))))
               services)
          (hash-ref key 'app-flags)))

(define (sa-member sa) (string-append "serviceAccount:" (hash-ref sa 'email)))

(define (sa-toggle-args sa project)
  (append (list "iam" "service-accounts" (if (hash-ref sa 'disabled) "enable" "disable") (hash-ref sa 'email))
          (project-flag project)))

(define (sa-delete-args sa project)
  (append (list "iam" "service-accounts" "delete" (hash-ref sa 'email)) (project-flag project)))

;; "deployer" or "deployer Deploy bot": the account id, then an optional display name.
(define (sa-create-args text project)
  (let* ([words (filter (lambda (s) (not (equal? s ""))) (split-many (trim text) " "))]
         [id (if (pair? words) (car words) "")]
         [display (if (and (pair? words) (pair? (cdr words))) (string-join (cdr words) " ") id)])
    (append (list "iam" "service-accounts" "create" id (string-append "--display-name=" display))
            (project-flag project))))

;; A valid account id: 6 to 30 lowercase letters, digits and dashes, starting with a letter.
(define (valid-sa-id? id)
  (let ([cs (string->list id)])
    (and (>= (length cs) 6) (<= (length cs) 30)
         (member (car cs) (string->list "abcdefghijklmnopqrstuvwxyz"))
         (not (equal? (list-ref cs (- (length cs) 1)) #\-))
         (all? (lambda (c) (member c (string->list "abcdefghijklmnopqrstuvwxyz0123456789-"))) cs)
         #t)))

(define (sa-key-delete-args sa key project)
  (append (list "iam" "service-accounts" "keys" "delete" (hash-ref key 'id)
                (string-append "--iam-account=" (hash-ref sa 'email)))
          (project-flag project)))

;; "run.admin" -> "roles/run.admin"; "projects/p/roles/x" and "roles/x" stay.
(define (normalize-role text)
  (let ([t (trim text)])
    (if (or (starts-with-str? t "roles/") (starts-with-str? t "projects/") (starts-with-str? t "organizations/"))
        t
        (string-append "roles/" t))))

;; --condition=None: bindings without a condition, so gcloud never asks which condition.
(define (grant-role-args sa role project)
  (list "projects" "add-iam-policy-binding" (or project "") (string-append "--member=" (sa-member sa))
        (string-append "--role=" role) "--condition=None" "--format=none"))

(define (revoke-role-args sa role project)
  (list "projects" "remove-iam-policy-binding" (or project "") (string-append "--member=" (sa-member sa))
        (string-append "--role=" role) "--condition=None" "--format=none"))

;; Where a new key file goes by default: ~/.config/gcloud/keys/<account id>-<project>.json
(define (default-key-path home sa project)
  (string-append home "/.config/gcloud/keys/" (car (split-many (hash-ref sa 'email) "@")) "-" (or project "") ".json"))

;;; --- errors ----------------------------------------------------------------------------

(define (first-line s)
  (let ([ls (filter (lambda (l) (not (equal? (trim l) ""))) (split-many s "\n"))])
    (if (pair? ls) (trim (car ls)) "")))

(define (strip-error-prefix l)
  (cond [(starts-with-str? l "ERROR: ") (substring l 7 (string-length l))]
        [else l]))

;; The "foo.googleapis.com" word of a message, or "".
(define (find-api text)
  (let loop ([words (split-many (list->string (map (lambda (c) (if (member c '(#\[ #\] #\' #\" #\, #\( #\) #\space #\newline)) #\space c))
                                                    (string->list text)))
                                " ")])
    (cond [(null? words) ""]
          [(string-contains? (car words) ".googleapis.com")
           (let ([part (filter (lambda (x) (string-contains? x ".googleapis.com")) (split-many (car words) "/"))])
             (if (pair? part) (car part) ""))]
          [else (loop (cdr words))])))

;; Output of a failed gcloud call -> (cons kind message). Kinds: no-gcloud auth api-disabled
;; permission network other. The message is short and says what to do.
(define (classify-error text)
  (let ([t (string-downcase text)])
    (cond
      [(or (string-contains? t "command not found") (string-contains? t "gcloud: not found"))
       (cons 'no-gcloud "The gcloud CLI is not installed. See https://cloud.google.com/sdk/docs/install")]
      [(or (string-contains? t "gcloud auth login") (string-contains? t "do not currently have an active account")
           (string-contains? t "reauthentication") (string-contains? t "invalid_grant")
           (string-contains? t "gcloud auth application-default login"))
       (cons 'auth "Not logged in to Google Cloud. Run `gcloud auth login` in a terminal, then press r")]
      [(or (string-contains? t "service_disabled") (string-contains? t "has not been used in project")
           (string-contains? t "is not enabled") (string-contains? t "api has not been enabled"))
       (let ([api (find-api text)])
         (cons 'api-disabled (if (equal? api "")
                                 "API not enabled in this project"
                                 (string-append api " is not enabled. gcloud services enable " api))))]
      [(or (string-contains? t "permission_denied") (string-contains? t "permission denied")
           (string-contains? t "does not have permission") (string-contains? t "forbidden"))
       (cons 'permission "Permission denied for this account in this project")]
      [(or (string-contains? t "unable to reach") (string-contains? t "network is unreachable")
           (string-contains? t "name or service not known") (string-contains? t "timed out")
           (string-contains? t "connection reset"))
       (cons 'network "No network: cannot reach Google Cloud")]
      [else (cons 'other (let ([l (strip-error-prefix (first-line text))]) (if (equal? l "") "gcloud failed" l)))])))


;;; --- the tree --------------------------------------------------------------------------

(define (make-row kind key depth label detail face icon open data)
  (hash 'kind kind 'key key 'depth depth 'label label 'detail detail 'face face 'icon icon 'open open 'data data))

(define (row-by-key rows key)
  (let loop ([rs rows] [i 0])
    (cond [(null? rs) #f]
          [(equal? (hash-ref (car rs) 'key) key) i]
          [else (loop (cdr rs) (+ i 1))])))

;; A line of text in the tree. `data` says what ret does on it, for example (hash 'enable-api NAME).
(define (note-row key depth text face data)
  (make-row 'empty key depth text "" face "" 'leaf data))

;; A note for a section error: when an API is off, ret on it enables the API.
(define (error-note key depth text)
  (let ([api (find-api text)])
    (note-row key depth text 'warning (if (equal? api "") #f (hash 'enable-api api)))))

(define (item-detail item now)
  (join-parts (list (hash-ref item 'detail) (relative-time (hash-ref item 'updated) now)) " · "))

(define (item-label section item)
  (if (member section '("apis" "api-search")) (hash-ref item 'title) (hash-ref item 'name)))

(define (item-matches? item needle)
  (or (contains-ci? (hash-ref item 'name) needle)
      (contains-ci? (hash-ref item 'detail) needle)
      (and (hash-contains? item 'title) (contains-ci? (hash-ref item 'title) needle))))

(define (item-row section item depth current-project now open)
  (let ([current? (and (equal? section "projects") (equal? (hash-ref item 'id) current-project))])
    (make-row 'item (string-append "item:" section ":" (hash-ref item 'key)) depth (item-label section item)
              (item-detail item now)
              (if current? 'success (hash-ref item 'face))
              (if current? "✓" (hash-ref item 'icon))
              open (hash 'section section 'item item))))

;; Lookups in the model.
(define (m-items m name) (or (hash-try-get (hash-ref m 'data) name) '()))
(define (m-error m name) (hash-try-get (hash-ref m 'errors) name))
(define (m-loaded? m name) (and (hash-try-get (hash-ref m 'loaded) name) #t))

;; Keys and roles under an expanded service account.
(define (sa-children m sa now)
  (let* ([email (hash-ref sa 'email)]
         [keys-name (string-append "sa-keys:" email)]
         [keys (m-items m keys-name)]
         [bindings (m-items m "iam")]
         [roles (roles-of bindings (sa-member sa))]
         [grp (lambda (what title count)
                (make-row 'group (string-append "grp:" what ":" email) 2 title count 'neutral "" 'leaf
                          (hash 'section "service-accounts" 'sa sa 'group what)))])
    (append
     (list (grp "keys" "Keys" (if (m-loaded? m keys-name) (number->string (length keys)) "")))
     (cond
       [(m-error m keys-name) (list (error-note (string-append "note:keys:" email) 3 (m-error m keys-name)))]
       [(not (m-loaded? m keys-name)) (list (note-row (string-append "note:keys:" email) 3 "loading…" 'neutral #f))]
       [(null? keys) (list (note-row (string-append "note:keys:" email) 3 "No user-managed keys (K creates one)" 'neutral #f))]
       [else
        (map (lambda (k)
               (let ([st (key-state k now)])
                 (make-row 'sa-key (string-append "key:" email ":" (hash-ref k 'id)) 3
                           (if (> (string-length (hash-ref k 'id)) 12) (substring (hash-ref k 'id) 0 12) (hash-ref k 'id))
                           (list-ref st 2) (list-ref st 0) (list-ref st 1) 'leaf
                           (hash 'section "service-accounts" 'sa sa 'sa-key k))))
             keys)])
     (list (grp "roles" "Project roles" (if (and (m-loaded? m "iam") (not (m-error m "iam"))) (number->string (length roles)) "")))
     (cond
       [(m-error m "iam") (list (error-note (string-append "note:roles:" email) 3 (m-error m "iam")))]
       [(not (m-loaded? m "iam")) (list (note-row (string-append "note:roles:" email) 3 "loading…" 'neutral #f))]
       [(null? roles) (list (note-row (string-append "note:roles:" email) 3 "No roles in this project (+ grants one)" 'neutral #f))]
       [else
        (map (lambda (r)
               (make-row 'role (string-append "role:" email ":" r) 3 r "" 'neutral "◇" 'leaf
                         (hash 'section "service-accounts" 'sa sa 'role r)))
             roles)]))))

;; The API search results, under the enabled APIs.
(define (search-rows m needle now)
  (let ([term (hash-try-get (hash-ref m 'data) "api-search-term")])
    (if (not term)
        '()
        (let ([items (m-items m "api-search")])
          (cons (make-row 'search "search:apis" 1 (string-append "Search: " term)
                          (if (m-loaded? m "api-search") (number->string (length items)) "")
                          'neutral "" 'leaf (hash 'section "api-search"))
                (cond
                  [(m-error m "api-search") (list (error-note "note:api-search" 2 (m-error m "api-search")))]
                  [(not (m-loaded? m "api-search")) (list (note-row "note:api-search" 2 "searching…" 'neutral #f))]
                  [(null? items) (list (note-row "note:api-search" 2 "No API matches (a searches again)" 'neutral #f))]
                  [else (map (lambda (it) (item-row "api-search" it 2 #f now 'leaf))
                             (filter (lambda (it) (item-matches? it needle)) items))]))))))

(define (section-rows name m expanded needle)
  (let* ([now (hash-ref m 'now)]
         [project (hash-ref m 'project)]
         [items (m-items m name)]
         [error (m-error m name)]
         [loaded? (m-loaded? m name)]
         [open? (or (and (member (string-append "sec:" name) expanded) #t)
                    (and (equal? name "projects") (not project)))]
         [shown (filter (lambda (it) (item-matches? it needle)) items)]
         [count (cond [error ""] [(equal? name "oauth") ""] [(not loaded?) ""] [else (number->string (length items))])]
         [note (lambda (text face) (list (note-row (string-append "note:" name) 1 text face #f)))])
    (cons
     (make-row 'section (string-append "sec:" name) 0 (section-title name) count 'neutral "" open? (hash 'section name 'error error))
     (cond
       [(not open?) '()]
       [(equal? name "oauth") (note "gcloud can't list OAuth clients: w opens the Credentials page" 'neutral)]
       [error (append (list (error-note (string-append "note:" name) 1 error))
                      (if (equal? name "apis") (search-rows m needle now) '()))]
       [(not loaded?) (note "loading…" 'neutral)]
       [(null? items)
        (append (note (cond [(equal? name "apis") "No APIs enabled (a searches and enables one)"]
                            [(equal? name "api-keys") "No API keys (a creates one)"]
                            [(equal? name "service-accounts") "No service accounts (a creates one)"]
                            [else "None in this project"])
                      'neutral)
                (if (equal? name "apis") (search-rows m needle now) '()))]
       [(equal? name "service-accounts")
        (apply append
               (map (lambda (sa)
                      (let* ([key (string-append "item:service-accounts:" (hash-ref sa 'key))]
                             [sa-open? (and (member key expanded) #t)])
                        (cons (item-row name sa 1 project now sa-open?)
                              (if sa-open? (sa-children m sa now) '()))))
                    shown))]
       [else
        (append (map (lambda (it) (item-row name it 1 project now 'leaf)) shown)
                (if (equal? name "apis") (search-rows m needle now) '()))]))))

;; The visible rows of the whole panel.
;; m: (hash 'data 'errors 'loaded 'project 'now). `expanded` holds the keys of open nodes.
(define (build-rows m expanded needle)
  (let ([project (hash-ref m 'project)])
    (append
     (if project '() (list (note-row "note:no-project" 1 "No project selected: pick one below (ret)" 'warning #f)))
     (apply append
            (map (lambda (name) (section-rows name m expanded needle))
                 (if project SECTIONS '("projects")))))))

(define (plural n one many) (string-append (number->string n) " " (if (= n 1) one many)))

;; "38 APIs · 2 keys (1 unrestricted) · 3 service accounts" for the header, from what has loaded.
(define (summary data)
  (let* ([get (lambda (n) (hash-try-get data n))]
         [apis (get "apis")]
         [keys (get "api-keys")]
         [sas (get "service-accounts")]
         [open-keys (and keys (length (filter (lambda (k) (not (hash-ref k 'restricted))) keys)))])
    (join-parts
     (list (if apis (plural (length apis) "API" "APIs") "")
           (if keys
               (string-append (plural (length keys) "key" "keys")
                              (if (> open-keys 0) (string-append " (" (number->string open-keys) " unrestricted)") ""))
               "")
           (if sas (plural (length sas) "service account" "service accounts") ""))
     " · ")))
