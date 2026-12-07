;; Headless tests for model.scm. Run: plugins/cloudflare/tests/run.sh
(require "../model.scm")
(require "../json.scm")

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

(define NOW 1715342400) ; 2024-05-10T12:00:00Z

;; A fixture as an API answer with status 200.
(define (answer name) (parse-response (cons 200 (read-fixture (string-append name ".json"))) name 'user #f))
(define (result name) (list-ref (answer name) 1))
(define (items section file) (parse-section section (result file) NOW))
(define (ref it k) (hash-ref it k))
(define (names xs) (map (lambda (x) (ref x 'name)) xs))
(define (details xs) (map (lambda (x) (ref x 'detail)) xs))

;;; --- responses ---
(check "ok answer" (car (answer "accounts")) 'ok)
(check "invalid token" (parse-response (cons 400 (read-fixture "invalid-token.json")) "accounts" 'user #f)
       (list 'error 'auth "Cloudflare rejected the API token (Invalid API Token). It may be wrong, expired or disabled"))
(check "forbidden section" (parse-response (cons 403 (read-fixture "forbidden.json")) "workers" 'user #f)
       (list 'error 'permission "The token can't do this. It needs Account › Workers Scripts › Read"))
(check "no token" (cadr (parse-response (cons 0 "cf: no api token") "accounts" 'user #f)) 'no-token)
(check "network" (parse-response (cons 0 "curl: (6) Could not resolve host: api.cloudflare.com") "accounts" 'user #f)
       (list 'error 'network "Cannot reach api.cloudflare.com: curl: (6) Could not resolve host: api.cloudflare.com"))
(check "raw kv value" (parse-response (cons 200 "s3cret") "kv" 'user #t) (list 'ok "s3cret" 'none))
(check "raw kv 404" (cadr (parse-response (cons 404 "{\"success\":false,\"errors\":[{\"code\":10009,\"message\":\"get: 'key not found'\"}]}") "kv" 'user #t)) 'not-found)
(check "html error" (parse-response (cons 502 "<html>bad gateway</html>") "zones" 'user #f) (list 'error 'other "HTTP 502: <html>bad gateway</html>"))

;;; --- verify and accounts ---
(let ([t (parse-verify (result "verify") 'user)])
  (check "verify" (list (ref t 'id) (ref t 'status)) (list "tok1" "active"))
  (check "token summary" (token-summary t NOW) "token active · expires in 30d"))
(let ([accts (items "accounts" "accounts")])
  (check "accounts" (names accts) '("Kratos Labs" "Side Project"))
  (check "pick wanted" (ref (pick-account accts "acc222" #f) 'id) "acc222")
  (check "pick previous" (ref (pick-account accts "nope" "acc222") 'id) "acc222")
  (check "pick first" (ref (pick-account accts #f #f) 'id) "acc111")
  (check "pick none" (pick-account '() #f #f) #f))

;;; --- tokens ---
(let ([toks (items "tokens" "tokens")])
  (check "token names" (names toks) '("helix panel" "ci deploy" "old" "gone"))
  (check "token faces" (map (lambda (t) (ref t 'face)) toks) '(success warning skipped failure))
  (check "token details" (details toks)
         '("expires in 30d · used 1h ago" "expires in 2d · never used" "disabled · used 16mo ago" "expired · never used"))
  (let ([body (safe-json (token-status-body (ref (car toks) 'raw) "disabled"))])
    (check "status body parses" (car body) #t)
    (check "status body" (json-ref (cdr body) "status" #f) "disabled")
    (check "status body keeps condition" (hash? (json-ref (cdr body) "condition" #f)) #t)
    (check "status body groups are ids" (json-ref (cdr body) "policies" #f)
           (list (hash "effect" "allow" "resources" (hash "com.cloudflare.api.account.acc111" "*")
                       "permission_groups" (list (hash "id" "g1") (hash "id" "g2")))
                 (hash "effect" "allow" "resources" (hash "com.cloudflare.api.account.acc111" (hash "com.cloudflare.api.account.zone.*" "*"))
                       "permission_groups" (list (hash "id" "g3")))))
    (check "status body no expiry kept" (json-ref (cdr body) "not_before" 'missing) 'missing)))

(define groups (items "perm-groups" "perm-groups"))
(check "match exact" (map (lambda (g) (ref g 'id)) (car (match-permissions groups "dns read, workers scripts write"))) '("g3" "g4"))
(check "match partial" (map (lambda (g) (ref g 'id)) (car (match-permissions groups "dns wr"))) '("g5"))
(check "match ambiguous" (match-permissions groups "workers") (cons '() '("workers")))
(let* ([m (match-permissions groups "Workers Scripts Write, DNS Write")]
       [b (token-create-body "deploy" (car m) "acc111")]
       [v (safe-json (cdr b))])
  (check "create body ok" (car b) #t)
  (check "create body" (cdr v)
         (hash "name" "deploy"
               "policies" (list (hash "effect" "allow" "resources" (hash "com.cloudflare.api.account.acc111" "*")
                                      "permission_groups" (list (hash "id" "g4")))
                                (hash "effect" "allow" "resources" (hash "com.cloudflare.api.account.acc111" (hash "com.cloudflare.api.account.zone.*" "*"))
                                      "permission_groups" (list (hash "id" "g5")))))))
(check "create body user scope" (car (token-create-body "x" (car (match-permissions groups "API Tokens Write")) "acc111")) #f)
(check "create body no name" (token-create-body " " (car (match-permissions groups "DNS Read")) "acc111") (cons #f "the token needs a name"))

;;; --- resources ---
(check "workers" (map (lambda (w) (list (ref w 'name) (ref w 'service) (ref w 'env) (ref w 'detail))) (items "workers" "workers"))
       '(("api-gateway" "api-gateway" #f "deployed 1d ago") ("cron-job" "cron-job" #f "deployed 2mo ago")
         ("api-gateway-staging" "api-gateway" "staging" "deployed 2h ago") ("shop-production" "shop" "production" "deployed 2h ago")))
(define wset (parse-section "wsettings:api-gateway" (result "wsettings") NOW))
(check "worker settings" (list (ref wset 'compat-date) (ref wset 'compat-flags) (ref wset 'observability) (ref wset 'logpush) (ref wset 'placement))
       '("2024-05-01" ("nodejs_compat") #t #f "smart"))
(check "worker vars" (map (lambda (v) (list (ref v 'name) (ref v 'type) (ref v 'value))) (ref wset 'vars))
       '(("API_URL" "plain_text" "https://api.example.com") ("LIMITS" "json" "{ \"rpm\": 60 }")))
(check "worker secrets" (names (ref wset 'secrets)) '("DB_URL"))
(check "worker bindings" (details (ref wset 'bindings)) '("KV → ns1" "D1 → d1-uuid"))
(check "var bindings keep the rest" (worker-var-bindings (ref wset 'raw-bindings) "API_URL" (hash "type" "plain_text" "name" "API_URL" "text" "x"))
       (list (hash "type" "inherit" "name" "LIMITS") (hash "type" "inherit" "name" "DB_URL") (hash "type" "inherit" "name" "CACHE")
             (hash "type" "inherit" "name" "DB") (hash "type" "plain_text" "name" "API_URL" "text" "x")))
(check "var bindings remove" (length (worker-var-bindings (ref wset 'raw-bindings) "LIMITS" #f)) 4)
(check "json var" (worker-var-binding "L" "{\"a\": 1}" #t) (cons #t (hash "type" "json" "name" "L" "json" (hash "a" 1))))
(check "json var bad" (car (worker-var-binding "L" "{nope" #t)) #f)
(check "setting date" (worker-setting-body 'compat-date "2024-09-23" wset) (cons #t (hash "compatibility_date" "2024-09-23")))
(check "setting date bad" (car (worker-setting-body 'compat-date "2024-9-23" wset)) #f)
(check "setting flags" (worker-setting-body 'compat-flags "nodejs_compat, url_standard" wset)
       (cons #t (hash "compatibility_flags" '("nodejs_compat" "url_standard"))))
(check "setting observability keeps sampling" (worker-setting-body 'observability "" wset)
       (cons #t (hash "observability" (hash "enabled" #f "head_sampling_rate" 1))))
(check "settings patch" (let ([r (worker-settings-patch "acc111" "api" (hash "logpush" #t))]) (list (car r) (cadr r) (list-ref r 3)))
       '("PATCH" "/accounts/acc111/workers/scripts/api/settings" "form:settings"))
(define ctx (hash 'account "acc111" 'kind 'user))
;;; --- builds ---
(define trigs (items "triggers:tagstaging" "triggers"))
(check "triggers" (map (lambda (t) (list (ref t 'name) (ref t 'detail) (ref t 'repo))) trigs)
       '(("Deploy default" "branch main · npx wrangler deploy" "kratos/evite") ("Branch builds" "branch dev · npx wrangler versions upload" "kratos/evite")))
(define bvars (parse-section "buildvars:t-dev" (result "buildvars") NOW))
(check "build vars" (map (lambda (v) (list (ref v 'name) (ref v 'value))) (ref bvars 'vars)) '(("NODE_ENV" "development")))
(check "build secrets" (names (ref bvars 'secrets)) '("SENTRY_TOKEN"))
(check "trigger body keeps the rest" (trigger-setting-body 'branches "dev, staging" (cadr trigs))
       (cons #t (hash "trigger_name" "Branch builds" "branch_includes" '("dev" "staging") "branch_excludes" '("main")
                      "build_command" "pnpm build" "deploy_command" "npx wrangler versions upload" "root_directory" "/"
                      "path_includes" '("*") "path_excludes" '())))
(check "trigger body no branch" (car (trigger-setting-body 'branches " " (cadr trigs))) #f)
(check "build var put" (let ([r (build-var-put "acc111" "t-dev" "X" "1" #t)]) (list (cadr r) (cdr (safe-json (caddr r)))))
       (list "/accounts/acc111/builds/triggers/t-dev/environment_variables" (hash "X" (hash "value" "1" "is_secret" #t))))
(check "build var delete" (build-var-delete "acc111" "t-dev" "X") (list "DELETE" "/accounts/acc111/builds/triggers/t-dev/environment_variables/X" #f))
(check "req triggers" (section-request "triggers:tagstaging" ctx) (list "GET" "/accounts/acc111/builds/workers/tagstaging/triggers" #f))

;;; --- Worker Previews ---
(define (sec name file) (parse-section name (result file) NOW))
(define wb (sec "wbase:api-gateway-staging" "wbase"))
(define wpv (sec "wpreviews:api-gateway-staging" "wpreviews"))
(define pdep (sec "pdeploy:api-gateway-staging:dev" "pdeploy"))
(define bset (sec "bsettings:tagstaging" "bsettings"))
(define bpvs (sec "bpreviews:tagstaging" "bpreviews"))
(define bpv (sec "bpreview:tagstaging:pv1" "bpreview"))
(check "base env" (list (names (ref wb 'vars)) (names (ref wb 'secrets))) '(("APP_ENV") ("DB_URL")))
(check "previews" (map (lambda (p) (list (ref p 'name) (ref p 'slug) (ref p 'url))) wpv) '(("dev" "dev" "https://dev-api.example.workers.dev")))
(check "preview env" (list (map (lambda (v) (ref v 'value)) (ref pdep 'vars)) (names (ref pdep 'secrets)) (details (ref pdep 'bindings)))
       '(("dev") ("DB_URL") ("Assets" "KV → ns-dev")))
(check "build settings" (list (ref bset 'previews-enabled) (ref bset 'deploy-command)) '(#t "npx wrangler preview"))
(check "build preview" (list (ref bpv 'auto-build) (ref bpv 'build-command) (names (ref bpv 'vars)) (names (ref bpv 'secrets)))
       '(#t "bun run migrate && bun run build" ("NODE_ENV") ("DATABASE_URL")))
(check "req pdeploy" (section-request "pdeploy:my-w:dev" ctx) (list "GET" "/accounts/acc111/workers/workers/my-w/previews/dev/deployments/latest" #f))
(check "req bpreview" (section-request "bpreview:tag1:pv1" ctx) (list "GET" "/accounts/acc111/builds/workers/tag1/previews/pv1" #f))
(define W (car (filter (lambda (w) (equal? (ref w 'name) "api-gateway-staging")) (items "workers" "workers"))))
(define (req-of r) (let ([q (cdr r)]) (list (car q) (cadr q) (cdr (safe-json (caddr q))) (list-ref q 3))))
(check "preview var request" (req-of (var-change-request (hash 'kind 'preview 'worker W 'slug "dev") "acc111" "APP_ENV" "plain_text" "x"))
       (list "PATCH" "/accounts/acc111/workers/workers/api-gateway-staging/previews/dev/deployments/latest"
             (hash "env" (hash "APP_ENV" (hash "type" "plain_text" "text" "x"))) "merge"))
(check "preview secret delete" ((lambda (x) x) (caddr (cdr (var-change-request (hash 'kind 'preview 'worker W 'slug "dev") "acc111" "DB_URL" "secret_text" #f))))
       (json-stringify (hash "env" (hash "DB_URL" 'null))))
(check "base secret request" (req-of (var-change-request (hash 'kind 'base 'worker W) "acc111" "K" "secret_text" "v"))
       (list "PATCH" "/accounts/acc111/workers/workers/api-gateway-staging"
             (hash "previews_base_config" (hash "env" (hash "K" (hash "type" "secret_text" "text" "v")))) "merge"))
(check "preview build var" (req-of (var-change-request (hash 'kind 'bpreview 'worker W 'tag "tag1" 'id "pv1") "acc111" "DATABASE_URL" "secret_text" "pg://"))
       (list "PATCH" "/accounts/acc111/builds/workers/tag1/previews/pv1"
             (hash "settings" (hash "environment_variables" (hash "DATABASE_URL" (hash "value" "pg://" "is_secret" #t)))) "json"))
(check "prod secret" (cadr (cdr (var-change-request (hash 'kind 'prod 'worker W 'cfg wset) "acc111" "S" "secret_text" "v")))
       "/accounts/acc111/workers/scripts/api-gateway-staging/secrets")
(check "auto build toggle" (req-of (setting-change-request (hash 'kind 'bpreview 'worker W 'tag "tag1" 'id "pv1" 'cfg bpv) "acc111" 'auto-build ""))
       (list "PATCH" "/accounts/acc111/builds/workers/tag1/previews/pv1" (hash "auto_build" #f) "json"))
(check "base build command" (req-of (setting-change-request (hash 'kind 'bbase 'worker W 'tag "tag1" 'cfg bset) "acc111" 'build-command " make "))
       (list "PATCH" "/accounts/acc111/builds/workers/tag1" (hash "previews_base_config" (hash "build_command" "make")) "json"))

(define proj (parse-section "pages-project:site" (result "pages-project") NOW))
(check "pages build" (list (ref proj 'branch) (ref proj 'build-command) (ref proj 'dest) (ref proj 'root)) '("main" "npm run build" "dist" ""))
(check "pages prod vars" (map (lambda (v) (list (ref v 'name) (ref v 'value))) (ref (ref proj 'production) 'vars)) '(("API_URL" "https://api.example.com")))
(check "pages prod secrets" (names (ref (ref proj 'production) 'secrets)) '("STRIPE_KEY"))
(check "pages preview vars" (map (lambda (v) (ref v 'value)) (ref (ref proj 'preview) 'vars)) '("https://staging.example.com"))
(check "pages bindings" (details (ref (ref proj 'production) 'bindings)) '("KV → ns1"))
(check "pages var body" (pages-var-body "preview" "X" "plain_text" "1")
       (hash "deployment_configs" (hash "preview" (hash "env_vars" (hash "X" (hash "type" "plain_text" "value" "1"))))))
(check "pages var delete" (json-stringify (pages-var-body "production" "X" "plain_text" #f))
       (json-stringify (hash "deployment_configs" (hash "production" (hash "env_vars" (hash "X" 'null))))))
(check "pages build body keeps the rest" (pages-setting-body 'build-command #f " make " proj)
       (cons #t (hash "build_config" (hash "build_command" "make" "destination_dir" "dist" "root_dir" "" "web_analytics_tag" "abc"))))
(check "pages env date" (pages-setting-body 'compat-date "preview" "2024-09-23" proj)
       (cons #t (hash "deployment_configs" (hash "preview" (hash "compatibility_date" "2024-09-23")))))
(check "kv" (names (items "kv" "kv")) '("SESSIONS" "CONFIG"))
(check "kv keys" (details (items "kv-keys:ns1" "kv-keys")) '("" "expires in 2h"))
(check "r2" (details (items "r2" "r2")) '("WEUR · 7d ago"))
(check "d1" (details (items "d1" "d1")) '("4 tables · 1.5 MB"))
(let ([pages (items "pages" "pages")])
  (check "pages" (map (lambda (p) (list (ref p 'face) (ref p 'detail) (ref p 'address))) pages)
         '((success "success · 3h ago" "https://site.pages.dev") (failure "failure · 10m ago" "https://docs.pages.dev"))))
(check "zones" (map (lambda (z) (list (ref z 'face) (ref z 'detail))) (items "zones" "zones"))
       '((success "Free Website") (warning "pending · Free Website")))
(check "dns" (map (lambda (r) (list (ref r 'name) (ref r 'detail))) (items "dns:z1" "dns"))
       '(("A     example.com" "192.0.2.1 · proxied") ("CNAME www.example.com" "example.com")))
(check "tunnels" (map (lambda (t) (list (ref t 'face) (ref t 'detail))) (items "tunnels" "tunnels"))
       '((success "healthy · 2 connections") (failure "down")))

;;; --- requests and URLs ---
(check "url-encode" (url-encode "a/b c:é") "a%2Fb%20c%3A%C3%A9")
(check "req workers" (section-request "workers" ctx) (list "GET" "/accounts/acc111/workers/scripts" #f))
(check "req no account" (section-request "workers" (hash 'account #f 'kind 'user)) #f)
(check "req zones" (section-request "zones" ctx) (list "GET" "/zones?per_page=50&account.id=acc111" #f))
(check "req zones no account" (section-request "zones" (hash 'account #f 'kind 'user)) (list "GET" "/zones?per_page=50" #f))
(check "req tokens" (section-request "tokens" ctx) (list "GET" "/user/tokens?per_page=50" #f))
(check "req account tokens" (section-request "tokens" (hash 'account "acc111" 'kind 'account)) (list "GET" "/accounts/acc111/tokens?per_page=50" #f))
(check "req settings" (section-request "wsettings:my worker" ctx) (list "GET" "/accounts/acc111/workers/scripts/my%20worker/settings" #f))
(check "req pages project" (section-request "pages-project:site" ctx) (list "GET" "/accounts/acc111/pages/projects/site" #f))
(check "req kv keys" (section-request "kv-keys:ns1" ctx) (list "GET" "/accounts/acc111/storage/kv/namespaces/ns1/keys?limit=100" #f))
(check "verify user" (verify-request 'user #f) (list "GET" "/user/tokens/verify" #f))
(check "roll" (roll-request 'user #f "tok1") (list "PUT" "/user/tokens/tok1/value" "{}"))
(check "secret put" (let ([r (secret-put-request "acc111" "api" "K" "v\"1")]) (list (car r) (cadr r) (cdr (safe-json (caddr r)))))
       (list "PUT" "/accounts/acc111/workers/scripts/api/secrets" (hash "name" "K" "text" "v\"1" "type" "secret_text")))
(check "kv delete" (kv-delete-request "acc111" "ns1" "user:1") (list "DELETE" "/accounts/acc111/storage/kv/namespaces/ns1/values/user%3A1" #f))
(check "secret names" (map valid-secret-name? '("DB_URL" "1X" "a-b" "")) '(#t #f #f #f))
(check "dash worker" (dash-url "workers" (car (items "workers" "workers")) "acc111" 'user)
       "https://dash.cloudflare.com/acc111/workers/services/view/api-gateway/production")
(check "dash tokens" (section-url "tokens" "acc111" 'user) "https://dash.cloudflare.com/profile/api-tokens")

;;; --- the tree ---
(define (model)
  (hash 'data (hash "tokens" (items "tokens" "tokens") "workers" (items "workers" "workers")
                    "wsettings:api-gateway-staging" wset "triggers:tagstaging" trigs "buildvars:t-dev" bvars
                    "wbase:api-gateway-staging" wb "wpreviews:api-gateway-staging" wpv "pdeploy:api-gateway-staging:dev" pdep
                    "bsettings:tagstaging" bset "bpreviews:tagstaging" bpvs "bpreview:tagstaging:pv1" bpv "pages" (items "pages" "pages") "pages-project:site" proj
                    "zones" (items "zones" "zones"))
        'errors (hash "kv" "The token can't do this. It needs Account › Workers KV Storage › Read")
        'loaded (hash "tokens" #t "workers" #t "wsettings:api-gateway-staging" #t "triggers:tagstaging" #t "buildvars:t-dev" #t
                        "wbase:api-gateway-staging" #t "wpreviews:api-gateway-staging" #t "pdeploy:api-gateway-staging:dev" #t
                        "bsettings:tagstaging" #t "bpreviews:tagstaging" #t "bpreview:tagstaging:pv1" #t "zones" #t "kv" #t "pages" #t "pages-project:site" #t)
        'info (hash "zones" (hash "count" 2 "total_count" 60))
        'account "acc111" 'token-id "tok1" 'names (hash "acc111" "Kratos Labs") 'now NOW))

(define rows (build-rows (model) '("sec:tokens" "sec:workers" "sec:kv" "sec:pages" "item:tokens:tok1" "svc:workers:api-gateway"
                                   "item:workers:api-gateway-staging" "prod:api-gateway-staging" "trig:t-dev"
                                   "base:api-gateway-staging" "pv:api-gateway-staging:dev:pv1:tagstaging" "item:pages:site" "env:pages:site:preview") ""))
(define (labels rs) (map (lambda (r) (hash-ref r 'label)) rs))
(check "tree labels" (labels rows)
       '("API tokens" "helix panel" "allow · account Kratos Labs" "Workers Scripts Read" "API Tokens Write"
         "allow · account Kratos Labs › all zones" "DNS Read" "ci deploy" "old" "gone"
         "Workers" "api-gateway" "top-level" "staging"
         "Production" "Runtime settings" "compatibility date" "compatibility flags" "observability" "logpush" "placement" "usage model"
         "Variables" "API_URL" "LIMITS" "Secrets" "DB_URL" "Bindings" "CACHE" "DB"
         "Build" "branch main" "branch dev" "branches" "excluded branches" "build command" "deploy command" "root directory"
         "Build variables" "NODE_ENV" "Build secrets" "SENTRY_TOKEN"
         "Previews base" "Variables" "APP_ENV" "Secrets" "DB_URL"
         "Build" "build command" "deploy command" "root directory" "Preview builds"
         "Build variables" "No variables (a adds one)" "Build secrets" "No secrets (a adds one)"
         "Preview · dev" "Variables" "APP_ENV" "Secrets" "DB_URL" "Bindings" "ASSETS" "CACHE"
         "Build" "build command" "deploy command" "root directory" "build on push"
         "Build variables" "NODE_ENV" "Build secrets" "DATABASE_URL"
         "cron-job" "shop"
         "KV namespaces" "The token can't do this. It needs Account › Workers KV Storage › Read"
         "R2 buckets" "D1 databases"
         "Pages" "site" "Build settings" "production branch" "build command" "output directory" "root directory"
         "Production" "Preview" "compatibility date" "compatibility flags" "Variables" "API_URL" "Secrets" "No secrets (a adds one)"
         "docs" "Zones & DNS" "Tunnels" "Accounts"))
(define pv-row (list-ref rows (row-by-key rows "pv:api-gateway-staging:dev:pv1:tagstaging")))
(check "preview row" (list (hash-ref pv-row 'label) (hash-ref pv-row 'detail)) '("Preview · dev" "branch dev · dev-api.example.workers.dev · deployed 2h ago"))
(define (target-at key) (hash-ref (hash-ref (list-ref rows (row-by-key rows key)) 'data) 'target))
(check "targets" (map (lambda (k) (target-label (target-at k)))
                      '("grp:vars:prod:api-gateway-staging" "grp:vars:base:api-gateway-staging" "grp:vars:pvrt:pv1" "grp:vars:bpv:pv1" "grp:vars:trig:t-dev"))
       '("api-gateway · staging · Production" "api-gateway · staging · Previews base" "api-gateway · staging · Preview dev"
         "api-gateway · staging · Preview dev build" "api-gateway · staging · Production build"))
(check "pages env detail" (hash-ref (list-ref rows (row-by-key rows "env:pages:site:production")) 'detail) "1 variable · 1 secret")
(check "pages var row env" (let ([r (list-ref rows (- (row-by-key rows "sec:zones") 4))]) (list (hash-ref r 'label) (hash-ref (hash-ref r 'data) 'env)))
       '("API_URL" "preview"))
(check "current token" (hash-ref (list-ref rows 1) 'detail) "this panel's token · expires in 30d · used 1h ago")
(check "zones count truncated" (hash-ref (list-ref rows (row-by-key rows "sec:zones")) 'detail) "2+")
(check "filter" (labels (build-rows (model) '("sec:workers") "cron"))
       '("API tokens" "Workers" "cron-job" "KV namespaces" "R2 buckets" "D1 databases" "Pages" "Zones & DNS" "Tunnels" "Accounts"))
(check "summary" (summary (hash-ref (model) 'data)) "4 tokens · 4 workers · 2 zones")

(if (= failures 0)
    (displayln "all passed")
    (error! (string-append (number->string failures) " failed")))
