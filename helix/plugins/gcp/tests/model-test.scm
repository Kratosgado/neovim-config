;; Headless tests for model.scm. Run: plugins/gcp/tests/run.sh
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

(define (items section) (parse-section section (json-fixture (string-append section ".json"))))
(define (ref it k) (hash-ref it k))

(define NOW 1715342400) ; 2024-05-10T12:00:00Z

;;; --- config ---
(check "config" (let ([c (parse-config (json-fixture "config.json"))]) (list (ref c 'account) (ref c 'project)))
       '("dev@example.com" "my-proj"))
(check "empty config" (let ([c (parse-config (hash))]) (list (ref c 'account) (ref c 'project))) '("" ""))

;;; --- parsing ---
(define run (items "run"))
(check "run: names" (map (lambda (i) (ref i 'name)) run) '("api" "worker"))
(check "run: ready" (map (lambda (i) (ref i 'face)) run) '(success failure))
(check "run: region and url" (list (ref (car run) 'region) (ref (car run) 'address)) '("europe-west1" "https://api-abc-ew.a.run.app"))

(define fns (items "functions"))
(check "function" (let ([f (car fns)]) (list (ref f 'name) (ref f 'region) (ref f 'face) (ref f 'detail) (ref f 'address)))
       '("resize" "us-central1" success "us-central1 · python312" "https://resize-xyz.a.run.app"))

(define vms (items "compute"))
(check "vm: running with external ip" (let ([v (car vms)]) (list (ref v 'name) (ref v 'zone) (ref v 'face) (ref v 'address) (ref v 'detail)))
       '("web-1" "us-central1-a" success "34.1.2.3" "us-central1-a · e2-small"))
(check "vm: stopped, internal ip only" (let ([v (cadr vms)]) (list (ref v 'face) (ref v 'address))) '(skipped "10.1.0.5"))

(define gke (items "gke"))
(check "gke" (let ([c (car gke)]) (list (ref c 'name) (ref c 'face) (ref c 'detail)))
       '("prod" success "europe-west1 · 1.29.4-gke.100 · 3 nodes"))

(check "bucket" (let ([b (car (items "buckets"))]) (list (ref b 'name) (ref b 'detail) (ref b 'address)))
       '("my-proj-assets" "EUROPE-WEST1 · STANDARD" "gs://my-proj-assets"))
(check "secret name is the last segment" (ref (car (items "secrets")) 'name) "DB_PASSWORD")
(check "projects hide deleted ones" (map (lambda (i) (ref i 'id)) (items "projects")) '("my-proj" "other-proj"))
(check "bad json is reported" (car (safe-json "{oops")) #f)

;;; --- time ---
(check "parse-iso" (parse-iso "2024-05-10T12:00:00.123Z") NOW)
(check "relative: hours" (relative-time "2024-05-10T09:00:00Z" NOW) "3h ago")
(check "relative: days" (relative-time "2024-05-08T12:00:00Z" NOW) "2d ago")
(check "relative: empty" (relative-time "" NOW) "")

;;; --- commands ---
(check "list args" (section-args "compute" "my-proj")
       '("compute" "instances" "list" "--format=json" "--project=my-proj"))
(check "projects list has no project flag" (section-args "projects" "my-proj")
       '("projects" "list" "--limit=300" "--format=json"))
(check "describe a vm" (describe-args "compute" (car vms) "my-proj")
       '("compute" "instances" "describe" "web-1" "--zone" "us-central1-a" "--format=yaml" "--project=my-proj"))
(check "describe a bucket" (describe-args "buckets" (car (items "buckets")) "p")
       '("storage" "buckets" "describe" "gs://my-proj-assets" "--format=yaml" "--project=p"))
(check "logs of a service" (let ([a (log-args "run" (car run) "p")]) (list-ref a 2))
       "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"api\"")
(check "logs of a vm use the instance id" (string-contains? (list-ref (log-args "compute" (car vms) "p") 2) "instance_id=\"1234567890\"") #t)
(check "buckets have no logs" (log-args "buckets" (car (items "buckets")) "p") #f)
(check "console: cloud run" (console-url "run" (car run) "my-proj")
       "https://console.cloud.google.com/run/detail/europe-west1/api/metrics?project=my-proj")
(check "console: vm" (console-url "compute" (car vms) "my-proj")
       "https://console.cloud.google.com/compute/instancesDetail/zones/us-central1-a/instances/web-1?project=my-proj")
(check "console: project" (console-url "projects" (car (items "projects")) "x")
       "https://console.cloud.google.com/home/dashboard?project=my-proj")
(check "vm action: stop a running vm" (car (vm-action (car vms) "p")) "stop")
(check "vm action: start a stopped vm" (car (vm-action (cadr vms) "p")) "start")
(check "vm action: busy vm" (car (vm-action (hash 'name "x" 'zone "z" 'status "STOPPING") "p")) #f)

;;; --- errors ---
(check "api disabled" (classify-error (read-fixture "api-disabled.txt"))
       (cons 'api-disabled "compute.googleapis.com is not enabled. gcloud services enable compute.googleapis.com"))
(check "not logged in" (car (classify-error (read-fixture "unauth.txt"))) 'auth)
(check "no gcloud" (car (classify-error "gcloud: command not found")) 'no-gcloud)
(check "permission" (car (classify-error "ERROR: PERMISSION_DENIED: caller does not have access")) 'permission)
(check "other: first line without the prefix" (classify-error "ERROR: (gcloud.x) boom\nmore") (cons 'other "(gcloud.x) boom"))

;;; --- APIs and credentials ---
(define apis (items "apis"))
(check "apis" (map (lambda (a) (list (ref a 'name) (ref a 'title) (ref a 'face))) apis)
       '(("run.googleapis.com" "Cloud Run Admin API" success) ("iam.googleapis.com" "Identity and Access Management (IAM) API" success)))
(define found (parse-section "api-search" (json-fixture "api-search.json")))
(check "search results: enabled and not" (map (lambda (a) (list (ref a 'name) (ref a 'enabled) (ref a 'icon))) found)
       '(("translate.googleapis.com" #f "+") ("run.googleapis.com" #t "✓")))
(check "search args" (api-search-args "trans late" "p")
       '("services" "list" "--available" "--limit=60" "--format=json"
         "--filter=config.name:\"trans late\" OR config.title:\"trans late\"" "--project=p"))

(define keys (items "api-keys"))
(check "api keys: names" (map (lambda (k) (ref k 'name)) keys) '("Maps (web)" "9f9f-2222" "Android"))
(check "api keys: restrictions" (map (lambda (k) (list (ref k 'detail) (ref k 'face))) keys)
       '(("2 APIs · websites" success) ("unrestricted" warning) ("Android apps" success)))
(check "restrict keeps websites and methods" (restrict-api-key-args (car keys) '("places.googleapis.com" "geocoding-backend.googleapis.com"))
       '("services" "api-keys" "update" "projects/123/locations/global/keys/0a1b2c3d-1111"
         "--api-target=service=places.googleapis.com,methods=Get*:List*"
         "--api-target=service=geocoding-backend.googleapis.com"
         "--allowed-referrers=https://example.com/*,https://www.example.com/*"))
(check "restrict keeps android apps" (list-ref (restrict-api-key-args (caddr keys) '("a.googleapis.com")) 5)
       "--allowed-application=sha1_fingerprint=DA:39,package_name=com.example.app")
(check "api list" (parse-api-list " translate, places.googleapis.com,, ") '("translate.googleapis.com" "places.googleapis.com"))
(check "key string args" (key-string-args (car keys))
       '("services" "api-keys" "get-key-string" "projects/123/locations/global/keys/0a1b2c3d-1111" "--format=value(keyString)"))

(define sas (items "service-accounts"))
(check "service accounts" (map (lambda (a) (list (ref a 'email) (ref a 'disabled) (ref a 'detail))) sas)
       '(("deployer@my-proj.iam.gserviceaccount.com" #f "Deploy bot") ("old-bot@my-proj.iam.gserviceaccount.com" #t "disabled")))
(define iam (parse-section "iam" (json-fixture "iam.json")))
(check "roles of a service account, sorted" (roles-of iam (sa-member (car sas))) '("roles/iam.serviceAccountUser" "roles/run.admin"))
(check "no roles" (roles-of iam (sa-member (cadr sas))) '())
(define sa-keys (parse-section "sa-keys:x" (json-fixture "sa-keys.json")))
(check "key states" (map (lambda (k) (let ([s (key-state k NOW)]) (list (car s) (caddr s)))) sa-keys)
       '((warning "created 4mo ago · older than 90d · never expires")
         (neutral "created 1d ago · expires in 29d")
         (failure "created 2mo ago · expired")))
(check "sa id validation" (map valid-sa-id? '("deployer" "ab" "Deployer" "ci-bot-" "ci-bot-1")) '(#t #f #f #f #t))
(check "sa create with display name" (sa-create-args " ci-bot  CI robot " "p")
       '("iam" "service-accounts" "create" "ci-bot" "--display-name=CI robot" "--project=p"))
(check "toggle a disabled account enables it" (list-ref (sa-toggle-args (cadr sas) "p") 2) "enable")
(check "role names" (map normalize-role '("run.admin" "roles/owner" "projects/p/roles/custom")) '("roles/run.admin" "roles/owner" "projects/p/roles/custom"))
(check "grant" (grant-role-args (car sas) "roles/run.admin" "p")
       '("projects" "add-iam-policy-binding" "p" "--member=serviceAccount:deployer@my-proj.iam.gserviceaccount.com"
         "--role=roles/run.admin" "--condition=None" "--format=none"))
(check "key path" (default-key-path "/home/u" (car sas) "p") "/home/u/.config/gcloud/keys/deployer-p.json")
(check "keys of an account" (section-args "sa-keys:a@b.com" "p")
       '("iam" "service-accounts" "keys" "list" "--iam-account=a@b.com" "--managed-by=user" "--format=json" "--project=p"))
(check "audit logs of an account" (list-ref (log-args "service-accounts" (car sas) "p") 2)
       "protoPayload.authenticationInfo.principalEmail=\"deployer@my-proj.iam.gserviceaccount.com\"")
(check "apis can't be described" (describe-args "apis" (car apis) "p") #f)
(check "console: api key" (console-url "api-keys" (car keys) "p") "https://console.cloud.google.com/apis/credentials/key/0a1b2c3d-1111?project=p")

;;; --- rows ---
(define (labels rows) (map (lambda (r) (hash-ref r 'label)) rows))
(define (model data loaded project)
  (hash 'data data 'errors (hash) 'loaded loaded 'project project 'now NOW))
(define data (hash "apis" apis "api-keys" keys "service-accounts" sas "iam" iam
                   "sa-keys:deployer@my-proj.iam.gserviceaccount.com" sa-keys
                   "run" run "compute" vms "projects" (items "projects")))
(define all-loaded (hash "apis" #t "api-keys" #t "service-accounts" #t "iam" #t
                         "sa-keys:deployer@my-proj.iam.gserviceaccount.com" #t "run" #t "compute" #t "projects" #t))

(define rows (build-rows (model data all-loaded "my-proj") (default-expanded) ""))
(check "row labels" (labels rows)
       '("Projects" "Enabled APIs & services" "Cloud Run Admin API" "Identity and Access Management (IAM) API"
         "API keys" "Maps (web)" "9f9f-2222" "Android"
         "Service accounts" "deployer@my-proj.iam.gserviceaccount.com" "old-bot@my-proj.iam.gserviceaccount.com"
         "OAuth clients" "gcloud can't list OAuth clients: w opens the Credentials page"
         "Secret Manager" "loading…"
         "Cloud Run" "Cloud Functions" "Compute Engine" "Kubernetes Engine" "Cloud Storage"))
(check "section counts" (map (lambda (r) (hash-ref r 'detail)) (filter (lambda (r) (equal? (hash-ref r 'kind) 'section)) rows))
       '("2" "2" "3" "2" "" "" "2" "" "2" "" ""))

(define deployer-key "item:service-accounts:deployer@my-proj.iam.gserviceaccount.com")
(define open-sa (build-rows (model data all-loaded "my-proj") (cons deployer-key (default-expanded)) ""))
(define (rows-after rows key n) (let ([i (row-by-key rows key)]) (take (list-tail rows (+ i 1)) n)))
(check "an open service account shows keys and roles"
       (map (lambda (r) (list (hash-ref r 'kind) (hash-ref r 'label) (hash-ref r 'depth))) (rows-after open-sa deployer-key 7))
       '((group "Keys" 2) (sa-key "abcdef012345" 3) (sa-key "fresh01" 3) (sa-key "gone01" 3)
         (group "Project roles" 2) (role "roles/iam.serviceAccountUser" 3) (role "roles/run.admin" 3)))
(define old-key "item:service-accounts:old-bot@my-proj.iam.gserviceaccount.com")
(define open-old (build-rows (model data all-loaded "my-proj") (cons old-key (default-expanded)) ""))
(check "an account whose keys are loading, without roles" (labels (rows-after open-old old-key 4))
       '("Keys" "loading…" "Project roles" "No roles in this project (+ grants one)"))

(define filtered (build-rows (model data all-loaded "my-proj") (cons "sec:compute" (default-expanded)) "web-"))
(check "filter" (map (lambda (r) (hash-ref r 'label)) (filter (lambda (r) (equal? (hash-ref r 'kind) 'item)) filtered)) '("web-1"))
(check "filter matches api titles" (labels (filter (lambda (r) (equal? (hash-ref r 'kind) 'item))
                                                   (build-rows (model data all-loaded "my-proj") (default-expanded) "access management")))
       '("Identity and Access Management (IAM) API"))

(define searched (build-rows (model (hash-insert (hash-insert data "api-search-term" "trans") "api-search" found)
                                    (hash-insert all-loaded "api-search" #t) "my-proj")
                             (default-expanded) ""))
(check "search results sit under the enabled APIs" (labels (rows-after searched "item:apis:iam.googleapis.com" 3))
       '("Search: trans" "Cloud Translation API" "Cloud Run Admin API"))

(define with-projects (build-rows (model data all-loaded "my-proj") (cons "sec:projects" (default-expanded)) ""))
(check "current project is marked" (let ([r (list-ref with-projects 1)]) (list (hash-ref r 'label) (hash-ref r 'icon) (hash-ref r 'face)))
       '("my-proj" "✓" success))

(define no-project (build-rows (model (hash "projects" (items "projects")) (hash "projects" #t) #f) '() ""))
(check "no project: only the projects, open" (labels no-project)
       '("No project selected: pick one below (ret)" "Projects" "my-proj" "other-proj"))

(define api-off (build-rows (hash 'data (hash) 'loaded (hash "api-keys" #t) 'project "p" 'now NOW
                                  'errors (hash "api-keys" "apikeys.googleapis.com is not enabled. gcloud services enable apikeys.googleapis.com"))
                            (default-expanded) ""))
(check "a disabled API's note can enable it" (hash-ref (list-ref api-off (row-by-key api-off "note:api-keys")) 'data)
       (hash 'enable-api "apikeys.googleapis.com"))
(check "summary" (summary data) "2 APIs · 3 keys (1 unrestricted) · 2 service accounts")

(if (> failures 0)
    (error! (string-append (number->string failures) " tests failed"))
    (displayln "all passed"))
