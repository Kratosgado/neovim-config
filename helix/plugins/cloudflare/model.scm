;; model.scm: pure logic of cloudflare: the API requests of each section, parsing the JSON
;; responses (API tokens and their policies, Workers and their secrets, KV, R2, D1, Pages, zones
;; and DNS records, tunnels, accounts), status icons, relative times, dashboard URLs, request
;; bodies for tokens and secrets, error classification and the tree of rows.
;; Nothing here needs Helix, so it is tested headless (tests/run.sh).
;; Part of cloudflare, see cloudflare.scm.

(require "json.scm")

(provide SECTIONS
         section-title
         default-expanded
         section-request
         verify-request
         token-base
         parse-response
         parse-section
         parse-verify
         pick-account
         classify-error
         permission-hint
         dash-url
         section-url
         item-address
         url-encode
         match-permissions
         token-create-body
         token-status-body
         roll-request
         var-change-request
         setting-change-request
         change-note
         target-label
         secret-type?
         TOGGLE-FIELDS
         worker-label
         trigger-setting-body
         trigger-patch
         build-var-put
         build-var-delete
         worker-settings-patch
         worker-var-bindings
         worker-var-binding
         worker-setting-body
         pages-patch
         pages-var-body
         pages-setting-body
         env-title
         secret-put-request
         secret-delete-request
         kv-value-request
         kv-delete-request
         token-delete-request
         valid-secret-name?
         build-rows
         row-by-key
         safe-json
         contains-ci?
         parse-iso
         relative-time
         summary
         token-summary)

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

;; (dig obj '("a" "b")) -> the value at obj.a.b, or 'none.
(define (dig obj path)
  (if (null? path) obj (dig (json-ref obj (car path) 'none) (cdr path))))

(define (dig-str obj path) (->str (dig obj path)))

(define (join-parts parts sep)
  (string-join (filter (lambda (s) (not (equal? s ""))) parts) sep))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

(define (ends-with-str? s suffix)
  (and (>= (string-length s) (string-length suffix))
       (equal? (substring s (- (string-length s) (string-length suffix)) (string-length s)) suffix)))

(define (after-prefix s prefix) (substring s (string-length prefix) (string-length s)))

(define (short-id s) (if (> (string-length s) 8) (substring s 0 8) s))

(define (plural n one many) (string-append (number->string n) " " (if (= n 1) one many)))

;; 1536 -> "1.5 KB"
(define (human-size n)
  (let ([fmt (lambda (v unit)
               (let* ([tenths (inexact->exact (round (* v 10)))]
                      [whole (quotient tenths 10)]
                      [frac (remainder tenths 10)])
                 (string-append (number->string whole) (if (= frac 0) "" (string-append "." (number->string frac))) " " unit)))])
    (cond [(not (number? n)) ""]
          [(< n 1024) (string-append (number->string n) " B")]
          [(< n 1048576) (fmt (/ n 1024) "KB")]
          [(< n 1073741824) (fmt (/ n 1048576) "MB")]
          [else (fmt (/ n 1073741824) "GB")])))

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

;; "2024-01-02T03:04:05.123Z" -> seconds since the epoch, or #f. The API prints UTC.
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

;; "in 3d", "in 5h", or "" when past.
(define (time-until iso now)
  (let ([t (parse-iso iso)])
    (cond [(not t) ""]
          [(<= t now) ""]
          [(< (- t now) 86400) (string-append "in " (number->string (max 1 (quotient (- t now) 3600))) "h")]
          [else (string-append "in " (number->string (quotient (- t now) 86400)) "d")])))

;;; --- URLs ------------------------------------------------------------------------------

(define HEX "0123456789ABCDEF")

(define UNRESERVED (string->list "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~"))

(define (utf8-bytes code)
  (cond
    [(< code #x80) (list code)]
    [(< code #x800) (list (+ #xC0 (quotient code 64)) (+ #x80 (modulo code 64)))]
    [(< code #x10000)
     (list (+ #xE0 (quotient code 4096)) (+ #x80 (modulo (quotient code 64) 64)) (+ #x80 (modulo code 64)))]
    [else
     (list (+ #xF0 (quotient code 262144)) (+ #x80 (modulo (quotient code 4096) 64))
           (+ #x80 (modulo (quotient code 64) 64)) (+ #x80 (modulo code 64)))]))

(define (pct b) (string #\% (string-ref HEX (quotient b 16)) (string-ref HEX (modulo b 16))))

;; A path segment or query value, percent-encoded ("a/b c" -> "a%2Fb%20c").
(define (url-encode s)
  (apply string-append
         (map (lambda (c)
                (if (member c UNRESERVED)
                    (string c)
                    (apply string-append (map pct (utf8-bytes (char->integer c))))))
              (string->list s))))

;;; --- sections --------------------------------------------------------------------------

;; Section names, in the order of the panel. A section loads the first time it is expanded.
(define SECTIONS '("tokens" "workers" "kv" "r2" "d1" "pages" "zones" "tunnels" "accounts"))

(define (section-title name)
  (cond [(equal? name "tokens") "API tokens"]
        [(equal? name "workers") "Workers"]
        [(equal? name "kv") "KV namespaces"]
        [(equal? name "r2") "R2 buckets"]
        [(equal? name "d1") "D1 databases"]
        [(equal? name "pages") "Pages"]
        [(equal? name "zones") "Zones & DNS"]
        [(equal? name "tunnels") "Tunnels"]
        [else "Accounts"]))

(define (default-expanded) (list "sec:tokens" "sec:workers"))

;; The permission a section needs, named as in the dashboard's token editor.
(define (permission-hint name kind)
  (cond
    [(member name '("tokens" "perm-groups"))
     (if (equal? kind 'account) "Account › Account API Tokens › Read" "User › API Tokens › Read")]
    [(or (equal? name "workers") (starts-with-str? name "wsettings:")) "Account › Workers Scripts › Read"]
    [(or (equal? name "kv") (starts-with-str? name "kv-keys:")) "Account › Workers KV Storage › Read"]
    [(equal? name "r2") "Account › Workers R2 Storage › Read"]
    [(equal? name "d1") "Account › D1 › Read"]
    [(or (equal? name "pages") (starts-with-str? name "pages-project:")) "Account › Cloudflare Pages › Read"]
    [(or (starts-with-str? name "triggers:") (starts-with-str? name "buildvars:") (starts-with-str? name "bsettings:")
         (starts-with-str? name "bpreviews:") (starts-with-str? name "bpreview:"))
     "Account › Workers Builds Configuration › Read"]
    [(or (starts-with-str? name "wbase:") (starts-with-str? name "wpreviews:") (starts-with-str? name "pdeploy:")) "Account › Workers Scripts › Read"]
    [(equal? name "zones") "Zone › Zone › Read"]
    [(starts-with-str? name "dns:") "Zone › DNS › Read"]
    [(equal? name "tunnels") "Account › Cloudflare Tunnel › Read"]
    [else "Account › Account Settings › Read"]))

;; The token endpoints: user tokens live under /user, account-owned tokens under the account.
(define (token-base kind account-id)
  (if (equal? kind 'account) (string-append "/accounts/" (url-encode (or account-id "")) "/tokens") "/user/tokens"))

(define (verify-request kind account-id)
  (list "GET" (string-append (token-base kind account-id) "/verify") #f))

(define (acct-path account-id rest) (string-append "/accounts/" (url-encode account-id) rest))

;; (list method path body) that lists a section, or #f when it needs an account and there is
;; none. ctx: (hash 'account ID-or-#f 'kind 'user-or-'account).
(define (section-request name ctx)
  (let ([a (hash-ref ctx 'account)]
        [kind (hash-ref ctx 'kind)])
    (define (get path) (list "GET" path #f))
    (define (acct rest) (and a (get (acct-path a rest))))
    (cond
      [(equal? name "accounts") (get "/accounts?per_page=50")]
      [(equal? name "tokens") (and (or a (not (equal? kind 'account))) (get (string-append (token-base kind a) "?per_page=50")))]
      [(equal? name "perm-groups") (and (or a (not (equal? kind 'account))) (get (string-append (token-base kind a) "/permission_groups")))]
      [(equal? name "zones") (get (string-append "/zones?per_page=50" (if a (string-append "&account.id=" (url-encode a)) "")))]
      [(starts-with-str? name "dns:") (get (string-append "/zones/" (url-encode (after-prefix name "dns:")) "/dns_records?per_page=100"))]
      [(equal? name "workers") (acct "/workers/scripts")]
      [(starts-with-str? name "wsettings:")
       (acct (string-append "/workers/scripts/" (url-encode (after-prefix name "wsettings:")) "/settings"))]
      [(starts-with-str? name "pages-project:")
       (acct (string-append "/pages/projects/" (url-encode (after-prefix name "pages-project:"))))]
      [(starts-with-str? name "triggers:")
       (acct (string-append "/builds/workers/" (url-encode (after-prefix name "triggers:")) "/triggers"))]
      [(starts-with-str? name "buildvars:")
       (acct (string-append "/builds/triggers/" (url-encode (after-prefix name "buildvars:")) "/environment_variables"))]
      [(starts-with-str? name "wbase:") (acct (string-append "/workers/workers/" (url-encode (after-prefix name "wbase:"))))]
      [(starts-with-str? name "wpreviews:") (acct (string-append "/workers/workers/" (url-encode (after-prefix name "wpreviews:")) "/previews"))]
      [(starts-with-str? name "pdeploy:")
       (let ([parts (split-many (after-prefix name "pdeploy:") ":")])
         (acct (string-append "/workers/workers/" (url-encode (car parts)) "/previews/" (url-encode (cadr parts)) "/deployments/latest")))]
      [(starts-with-str? name "bsettings:") (acct (string-append "/builds/workers/" (url-encode (after-prefix name "bsettings:"))))]
      [(starts-with-str? name "bpreviews:") (acct (string-append "/builds/workers/" (url-encode (after-prefix name "bpreviews:")) "/previews"))]
      [(starts-with-str? name "bpreview:")
       (let ([parts (split-many (after-prefix name "bpreview:") ":")])
         (acct (string-append "/builds/workers/" (url-encode (car parts)) "/previews/" (url-encode (cadr parts)))))]
      [(equal? name "kv") (acct "/storage/kv/namespaces?per_page=100")]
      [(starts-with-str? name "kv-keys:")
       (acct (string-append "/storage/kv/namespaces/" (url-encode (after-prefix name "kv-keys:")) "/keys?limit=100"))]
      [(equal? name "r2") (acct "/r2/buckets?per_page=100")]
      [(equal? name "d1") (acct "/d1/database?per_page=100")]
      [(equal? name "pages") (acct "/pages/projects")]
      [(equal? name "tunnels") (acct "/cfd_tunnel?is_deleted=false&per_page=100")]
      [else #f])))

;;; --- responses and errors --------------------------------------------------------------

(define (error-codes v) (map (lambda (e) (dig e '("code"))) (list-of (dig v '("errors")))))

(define (error-messages v)
  (filter (lambda (s) (not (equal? s "")))
          (map (lambda (e) (dig-str e '("message"))) (list-of (dig v '("errors"))))))

(define (first-line s)
  (let ([ls (filter (lambda (l) (not (equal? (trim l) ""))) (split-many s "\n"))])
    (if (pair? ls) (trim (car ls)) "")))

;; Codes the API uses for a token it doesn't accept at all.
(define BAD-TOKEN-CODES '(1000 1001 6003 6100 6101 6102 6103 6111 9103 9106))

;; A failed call -> (cons kind message). Kinds: no-token bad-token no-curl auth permission
;; not-found rate network other. `section` names what was asked for (for the permission hint).
(define (classify-error status text v section kind)
  (let ([codes (if v (error-codes v) '())]
        [msgs (if v (error-messages v) '())])
    (cond
      [(starts-with-str? text "cf: no api token")
       (cons 'no-token "No API token. Set CLOUDFLARE_API_TOKEN, or put the token in ~/.config/cloudflare/api-token (chmod 600), then press r")]
      [(starts-with-str? text "cf: bad api token")
       (cons 'bad-token "The API token has characters a token can't have. Check CLOUDFLARE_API_TOKEN or the token file")]
      [(starts-with-str? text "curl: command not found") (cons 'no-curl "curl is not installed")]
      [(= status 0)
       (cons 'network (let ([l (first-line text)])
                        (string-append "Cannot reach api.cloudflare.com" (if (equal? l "") "" (string-append ": " l)))))]
      [(pair? (filter (lambda (c) (member c BAD-TOKEN-CODES)) codes))
       (cons 'auth (string-append "Cloudflare rejected the API token"
                                  (if (pair? msgs) (string-append " (" (car msgs) ")") "")
                                  ". It may be wrong, expired or disabled"))]
      [(member 12040 codes) (cons 'not-found (if (pair? msgs) (car msgs) "Not found"))]
      [(or (= status 401) (= status 403) (member 10000 codes) (member 9109 codes))
       (cons 'permission (string-append "The token can't do this. It needs " (permission-hint section kind)))]
      [(or (= status 404) (member 12040 codes)) (cons 'not-found (if (pair? msgs) (car msgs) "Not found"))]
      [(= status 429) (cons 'rate "Rate limited by the Cloudflare API, try again in a minute")]
      [(pair? msgs) (cons 'other (car msgs))]
      [else (cons 'other (string-append "HTTP " (number->string status) (let ([l (first-line text)]) (if (equal? l "") "" (string-append ": " (if (> (string-length l) 120) (substring l 0 120) l))))))])))

;; (status . body) of a call -> (list 'ok result result-info) or (list 'error kind message).
;; `raw?`: the body is the value itself (KV values), not the JSON envelope.
(define (parse-response res section kind raw?)
  (let* ([status (car res)]
         [text (cdr res)]
         [parsed (safe-json text)]
         [v (and (car parsed) (cdr parsed))])
    (cond
      [(and raw? (>= status 200) (< status 300)) (list 'ok text 'none)]
      [(and v (hash? v) (equal? (json-ref v "success" #f) #true) (>= status 200) (< status 300))
       (list 'ok (dig v '("result")) (dig v '("result_info")))]
      [(and (>= status 200) (< status 300) (not raw?))
       (list 'error 'other "unexpected answer from the Cloudflare API")]
      [else (let ([c (classify-error status text (and (hash? v) v) section kind)])
              (list 'error (car c) (cdr c)))])))

;;; --- parsing ---------------------------------------------------------------------------

;; Every item has: 'key (unique in its section) 'name 'detail (dim text on the right) 'face 'icon
;; 'address (URL or "") 'raw (the JSON object, for d) and what the section needs.

(define (item key name detail face icon raw . extra)
  (let loop ([h (hash 'key key 'name name 'detail detail 'face face 'icon icon 'address "" 'raw raw)]
             [xs extra])
    (if (or (null? xs) (null? (cdr xs))) h (loop (hash-insert h (car xs) (cadr xs)) (cddr xs)))))

(define (parse-accounts v)
  (map (lambda (o)
         (item (dig-str o '("id")) (dig-str o '("name")) (dig-str o '("type")) 'neutral "○" o 'id (dig-str o '("id"))))
       (list-of v)))

;; The account to use: the configured id when the token sees it, else the previous one, else
;; the first. #f when there is none.
(define (pick-account accounts wanted previous)
  (let ([find (lambda (id) (and id (let ([m (filter (lambda (a) (equal? (hash-ref a 'id) id)) accounts)]) (and (pair? m) (car m)))))])
    (or (find wanted) (find previous) (and (pair? accounts) (car accounts)))))

;; The verify endpoint: (hash 'id 'status 'expires 'kind).
(define (parse-verify v kind)
  (hash 'id (dig-str v '("id")) 'status (dig-str v '("status")) 'expires (dig-str v '("expires_on")) 'kind kind))

(define SOON (* 7 86400))

;; A token's face, icon and status words.
(define (token-state o now)
  (let* ([status (dig-str o '("status"))]
         [expires (dig-str o '("expires_on"))]
         [t (parse-iso expires)]
         [used (dig-str o '("last_used_on"))]
         [used-text (if (equal? used "") "never used" (string-append "used " (relative-time used now)))])
    (cond
      [(equal? status "disabled") (list 'skipped "○" (join-parts (list "disabled" used-text) " · "))]
      [(or (equal? status "expired") (and t (<= t now))) (list 'failure "✗" (join-parts (list "expired" used-text) " · "))]
      [(and t (< (- t now) SOON)) (list 'warning "!" (join-parts (list (string-append "expires " (time-until expires now)) used-text) " · "))]
      [t (list 'success "⚿" (join-parts (list (string-append "expires " (time-until expires now)) used-text) " · "))]
      [else (list 'success "⚿" (join-parts (list "no expiry" used-text) " · "))])))

;; "com.cloudflare.api.account.zone.abc" -> "zone abc", nested values after " › ".
(define (resource-label k v names)
  (let* ([named (lambda (id) (let ([n (hash-try-get names id)]) (if n n (short-id id))))]
         [base (cond
                 [(equal? k "com.cloudflare.api.account.*") "all accounts"]
                 [(equal? k "com.cloudflare.api.account.zone.*") "all zones"]
                 [(starts-with-str? k "com.cloudflare.api.account.zone.") (string-append "zone " (named (after-prefix k "com.cloudflare.api.account.zone.")))]
                 [(starts-with-str? k "com.cloudflare.api.account.") (string-append "account " (named (after-prefix k "com.cloudflare.api.account.")))]
                 [(starts-with-str? k "com.cloudflare.api.user.") "your user"]
                 [else (let ([parts (split-many k ".")]) (if (pair? parts) (list-ref parts (- (length parts) 1)) k))])])
    (if (hash? v)
        (string-append base " › " (resources-text v names))
        base)))

(define (resources-text r names)
  (if (hash? r)
      (string-join (map (lambda (k) (resource-label k (hash-ref r k) names)) (sort-strings (hash-keys->list r))) ", ")
      ""))

(define (sort-strings xs)
  (let insert-all ([xs xs] [acc '()])
    (if (null? xs)
        acc
        (insert-all (cdr xs)
                    (let ins ([ys acc])
                      (cond [(null? ys) (list (car xs))]
                            [(string<? (car xs) (car ys)) (cons (car xs) ys)]
                            [else (cons (car ys) (ins (cdr ys)))]))))))

;; A token's policies: (hash 'effect 'resources (text) 'permissions (names)).
(define (parse-policies o names)
  (map (lambda (p)
         (hash 'effect (dig-str p '("effect"))
               'resources (resources-text (dig p '("resources")) names)
               'permissions (map (lambda (g) (dig-str g '("name"))) (list-of (dig p '("permission_groups"))))))
       (list-of (dig o '("policies")))))

(define (parse-tokens v now)
  (map (lambda (o)
         (let ([st (token-state o now)])
           (item (dig-str o '("id")) (dig-str o '("name")) (list-ref st 2) (list-ref st 0) (list-ref st 1) o
                 'id (dig-str o '("id")) 'status (dig-str o '("status")))))
       (list-of v)))

(define (parse-perm-groups v)
  (map (lambda (o)
         (hash 'id (dig-str o '("id")) 'name (dig-str o '("name")) 'scopes (map ->str (list-of (dig o '("scopes"))))))
       (list-of v)))

(define (tag-value tags prefix)
  (let ([m (filter (lambda (t) (starts-with-str? t prefix)) tags)])
    (and (pair? m) (let ([v (after-prefix (car m) prefix)]) (and (not (equal? v "")) v)))))

;; The longest other script name that `name` starts with followed by "-": the top-level Worker
;; of a wrangler environment ("my-api-staging" -> "my-api"), or #f.
(define (env-root name names)
  (foldl (lambda (n best)
           (if (and (not (equal? n name)) (starts-with-str? name (string-append n "-"))
                    (or (not best) (> (string-length n) (string-length best))))
               n
               best))
         #f names))

;; Scripts. A wrangler environment deploys as its own Worker named NAME-ENV: 'service is NAME and
;; 'env is ENV (from wrangler's cf:service= / cf:environment= tags, else from the name when the
;; top-level Worker exists too). 'env is #f for a top-level Worker.
(define (parse-workers v now)
  (let* ([objs (list-of v)]
         [names (map (lambda (o) (dig-str o '("id"))) objs)])
    (map (lambda (o)
           (let* ([name (dig-str o '("id"))]
                  [tags (map ->str (list-of (dig o '("tags"))))]
                  [svc-tag (tag-value tags "cf:service=")]
                  [env-tag (tag-value tags "cf:environment=")]
                  [root (and (not svc-tag) (env-root name names))]
                  [modified (dig-str o '("modified_on"))])
             (item name name (if (equal? modified "") "" (string-append "deployed " (relative-time modified now)))
                   'neutral "λ" o
                   'tag (dig-str o '("tag"))
                   'service (or svc-tag root name)
                   'env (cond [svc-tag (and env-tag (not (equal? env-tag svc-tag)) env-tag)]
                              [root (after-prefix name (string-append root "-"))]
                              [else #f]))))
         objs)))

;; A JSON value on one line.
(define (compact-json v) (string-join (map trim (split-many (json-stringify v) "\n")) " "))

(define (var-item name type value raw)
  (hash-insert (item name name value 'neutral "≡" raw 'type type 'value value)
               'address value))

(define (secret-item name type raw)
  (item name name (if (member type '("secret_text" "")) "" type) 'neutral "⚿" raw 'type type))

(define (binding-item name kind target raw)
  (item name name (join-parts (list kind target) " → ") 'neutral "⇄" raw))

(define WORKER-BINDING-KINDS
  '(("kv_namespace" . "KV") ("r2_bucket" . "R2") ("d1" . "D1") ("durable_object_namespace" . "Durable Object")
    ("service" . "Service") ("queue" . "Queue") ("analytics_engine" . "Analytics Engine") ("ai" . "AI")
    ("browser" . "Browser") ("vectorize" . "Vectorize") ("hyperdrive" . "Hyperdrive") ("assets" . "Assets")
    ("send_email" . "Email") ("mtls_certificate" . "mTLS") ("version_metadata" . "Version metadata")))

(define (kind-label kinds type) (let ([k (assoc type kinds)]) (if k (cdr k) type)))

(define (first-str o keys)
  (let loop ([ks keys])
    (cond [(null? ks) ""]
          [(not (equal? (dig-str o (list (car ks))) "")) (dig-str o (list (car ks)))]
          [else (loop (cdr ks))])))

;; `GET .../workers/scripts/NAME/settings`: (hash 'compat-date 'compat-flags 'usage-model
;; 'placement 'observability 'logpush 'vars 'secrets 'bindings 'raw-bindings 'raw-observability 'raw).
(define (parse-worker-settings v)
  (let* ([bs (list-of (dig v '("bindings")))]
         [of-type (lambda (types) (filter (lambda (b) (member (dig-str b '("type")) types)) bs))]
         [obs (dig v '("observability"))])
    (hash 'compat-date (dig-str v '("compatibility_date"))
          'compat-flags (map ->str (list-of (dig v '("compatibility_flags"))))
          'usage-model (dig-str v '("usage_model"))
          'placement (dig-str v '("placement" "mode"))
          'observability (equal? (dig obs '("enabled")) #true)
          'raw-observability (if (hash? obs) obs (hash))
          'logpush (equal? (dig v '("logpush")) #true)
          'vars (map (lambda (b)
                       (let ([type (dig-str b '("type"))])
                         (var-item (dig-str b '("name")) type
                                   (if (equal? type "json") (compact-json (dig b '("json"))) (dig-str b '("text"))) b)))
                     (of-type '("plain_text" "json")))
          'secrets (map (lambda (b) (secret-item (dig-str b '("name")) (dig-str b '("type")) b))
                        (of-type '("secret_text" "secret_key")))
          'bindings (map (lambda (b)
                           (binding-item (dig-str b '("name")) (kind-label WORKER-BINDING-KINDS (dig-str b '("type")))
                                         (first-str b '("namespace_id" "bucket_name" "database_id" "id" "class_name" "service"
                                                        "queue_name" "dataset" "index_name"))
                                         b))
                         (filter (lambda (b) (not (member (dig-str b '("type")) '("plain_text" "json" "secret_text" "secret_key")))) bs))
          'raw-bindings bs
          'raw v)))

;; `GET .../builds/workers/TAG/triggers`: the Workers Builds triggers of a Worker (the
;; production branch, and the other branches such as dev). 'worker is added by the tree.
(define (parse-triggers v)
  (map (lambda (o)
         (let* ([includes (map ->str (list-of (dig o '("branch_includes"))))]
                [deploy (dig-str o '("deploy_command"))]
                [repo (dig-str o '("repo_connection" "repo_name"))]
                [owner (dig-str o '("repo_connection" "provider_account_name"))])
           (item (dig-str o '("trigger_uuid")) (let ([n (dig-str o '("trigger_name"))]) (if (equal? n "") "build" n))
                 (join-parts (list (if (null? includes) "" (string-append "branch " (string-join includes ", "))) deploy) " · ")
                 'neutral "◆" o
                 'uuid (dig-str o '("trigger_uuid"))
                 'branches includes
                 'excludes (map ->str (list-of (dig o '("branch_excludes"))))
                 'build-command (dig-str o '("build_command"))
                 'deploy-command deploy
                 'root (dig-str o '("root_directory"))
                 'repo (join-parts (list owner repo) "/"))))
       (filter (lambda (o) (equal? (dig-str o '("deleted_on")) "")) (list-of v))))

;; `GET .../builds/triggers/UUID/environment_variables`: build-time variables and secrets.
(define (parse-build-vars v)
  (let* ([keys (filter (lambda (k) (hash? (hash-ref v k))) (sorted-keys v))]
         [secret? (lambda (k) (equal? (dig (hash-ref v k) '("is_secret")) #true))])
    (hash 'vars (map (lambda (k) (var-item k "plain_text" (dig-str (hash-ref v k) '("value")) (hash-ref v k)))
                     (filter (lambda (k) (not (secret? k))) keys))
          'secrets (map (lambda (k) (secret-item k "secret_text" (hash-ref v k))) (filter secret? keys))
          'bindings '()
          'raw v)))

;; An env map {NAME: {type, text | json | ...}} (Preview deployments, Previews base config) ->
;; (hash 'vars 'secrets 'bindings).
(define (parse-env-map env)
  (let* ([keys (filter (lambda (k) (hash? (hash-ref env k))) (sorted-keys env))]
         [type-of (lambda (k) (dig-str (hash-ref env k) '("type")))])
    (hash 'vars (map (lambda (k)
                       (let ([b (hash-ref env k)])
                         (var-item k (type-of k) (if (equal? (type-of k) "json") (compact-json (dig b '("json"))) (dig-str b '("text"))) b)))
                     (filter (lambda (k) (member (type-of k) '("plain_text" "json"))) keys))
          'secrets (map (lambda (k) (secret-item k (type-of k) (hash-ref env k)))
                        (filter (lambda (k) (member (type-of k) '("secret_text" "secret_key"))) keys))
          'bindings (map (lambda (k)
                           (let ([b (hash-ref env k)])
                             (binding-item k (kind-label WORKER-BINDING-KINDS (type-of k))
                                           (first-str b '("namespace_id" "bucket_name" "database_id" "id" "class_name" "service"
                                                          "queue_name" "dataset" "index_name"))
                                           b)))
                         (filter (lambda (k) (not (member (type-of k) '("plain_text" "json" "secret_text" "secret_key")))) keys)))))

;; `GET /workers/workers/NAME`: the Previews base config.
(define (parse-previews-base v)
  (let ([b (dig v '("previews_base_config"))])
    (hash-insert (parse-env-map (dig b '("env"))) 'raw (if (hash? b) b (hash)))))

;; `GET /workers/workers/NAME/previews`: one item per Preview (usually one per branch).
(define (parse-worker-previews v now)
  (map (lambda (o)
         (let ([deployed (dig-str o '("deployed_on"))]
               [urls (map ->str (list-of (dig o '("urls"))))])
           (hash-insert
            (hash-insert
             (item (dig-str o '("id")) (let ([n (dig-str o '("name"))]) (if (equal? n "") (dig-str o '("slug")) n))
                   (if (equal? deployed "") "" (string-append "deployed " (relative-time deployed now))) 'queued "◆" o
                   'id (dig-str o '("id")))
             'slug (let ([sl (dig-str o '("slug"))]) (if (equal? sl "") (dig-str o '("id")) sl)))
            'url (if (pair? urls) (car urls) ""))))
       (list-of v)))

;; `GET .../previews/SLUG/deployments/latest`: the Preview's runtime variables and secrets.
(define (parse-preview-deployment v)
  (hash-insert (hash-insert (parse-env-map (dig v '("env"))) 'raw v) 'compat-date (dig-str v '("compatibility_date"))))

;; Build settings (Workers Builds) of Previews: the base config of new Previews, or one Preview.
(define (parse-build-config cfg)
  (let ([bv (parse-build-vars (let ([e (dig cfg '("environment_variables"))]) (if (hash? e) e (hash))))])
    (hash 'build-command (dig-str cfg '("build_command"))
          'deploy-command (dig-str cfg '("deploy_command"))
          'root (dig-str cfg '("root_directory"))
          'vars (hash-ref bv 'vars)
          'secrets (hash-ref bv 'secrets)
          'bindings '())))

;; `GET /builds/workers/TAG`
(define (parse-build-settings v)
  (hash-insert (hash-insert (hash-insert (parse-build-config (dig v '("previews_base_config")))
                                         'previews-enabled (equal? (dig v '("previews_enabled")) #true))
                            'branch (dig-str v '("git_repository" "branch")))
               'raw v))

;; `GET /builds/workers/TAG/previews`
(define (parse-build-previews v)
  (map (lambda (o) (hash 'id (dig-str o '("preview_id")) 'branch (dig-str o '("branch")) 'raw o)) (list-of v)))

;; `GET /builds/workers/TAG/previews/ID`
(define (parse-build-preview v)
  (hash-insert (hash-insert (parse-build-config (dig v '("settings"))) 'auto-build (equal? (dig v '("auto_build")) #true)) 'raw v))

(define PAGES-BINDING-KINDS
  '(("kv_namespaces" "KV" "namespace_id") ("d1_databases" "D1" "id") ("r2_buckets" "R2" "name")
    ("durable_object_namespaces" "Durable Object" "namespace_id") ("services" "Service" "service")
    ("queue_producers" "Queue" "name") ("analytics_engine_datasets" "Analytics Engine" "dataset")
    ("ai_bindings" "AI" "") ("vectorize_bindings" "Vectorize" "index_name") ("hyperdrive_bindings" "Hyperdrive" "id")))

(define (sorted-keys h) (if (hash? h) (sort-strings (hash-keys->list h)) '()))

;; One deployment config of a Pages project (production or preview).
(define (parse-pages-env cfg)
  (let* ([ev (dig cfg '("env_vars"))]
         [vars (filter (lambda (k) (hash? (hash-ref ev k))) (sorted-keys ev))]
         [type-of (lambda (k) (let ([t (dig-str (hash-ref ev k) '("type"))]) (if (equal? t "") "plain_text" t)))])
    (hash 'compat-date (dig-str cfg '("compatibility_date"))
          'compat-flags (map ->str (list-of (dig cfg '("compatibility_flags"))))
          'vars (map (lambda (k) (var-item k "plain_text" (dig-str (hash-ref ev k) '("value")) (hash-ref ev k)))
                     (filter (lambda (k) (not (equal? (type-of k) "secret_text"))) vars))
          'secrets (map (lambda (k) (secret-item k "secret_text" (hash-ref ev k)))
                        (filter (lambda (k) (equal? (type-of k) "secret_text")) vars))
          'bindings (apply append
                           (map (lambda (spec)
                                  (let ([h (dig cfg (list (car spec)))])
                                    (map (lambda (k) (binding-item k (cadr spec) (if (equal? (caddr spec) "") "" (dig-str (hash-ref h k) (list (caddr spec)))) (hash-ref h k)))
                                         (sorted-keys h))))
                                PAGES-BINDING-KINDS)))))

;; `GET .../pages/projects/NAME`
(define (parse-pages-project v)
  (let ([bc (dig v '("build_config"))])
    (hash 'branch (dig-str v '("production_branch"))
          'build-command (dig-str bc '("build_command"))
          'dest (dig-str bc '("destination_dir"))
          'root (dig-str bc '("root_dir"))
          'raw-build (if (hash? bc) bc (hash))
          'source? (hash? (dig v '("source")))
          'production (parse-pages-env (dig v '("deployment_configs" "production")))
          'preview (parse-pages-env (dig v '("deployment_configs" "preview")))
          'raw v)))

(define (parse-kv v)
  (map (lambda (o) (item (dig-str o '("id")) (dig-str o '("title")) "" 'neutral "▤" o 'id (dig-str o '("id"))))
       (list-of v)))

(define (parse-kv-keys v now)
  (map (lambda (o)
         (let* ([name (dig-str o '("name"))]
                [exp (dig o '("expiration"))]
                [detail (if (number? exp)
                            (let ([left (- exp now)])
                              (if (> left 0) (string-append "expires in " (number->string (max 1 (quotient left 3600))) "h") "expired"))
                            "")])
           (item name name detail 'neutral "·" o)))
       (list-of v)))

(define (parse-r2 v now)
  (map (lambda (o)
         (let ([name (dig-str o '("name"))])
           (item name name (join-parts (list (dig-str o '("location")) (relative-time (dig-str o '("creation_date")) now)) " · ")
                 'neutral "▣" o)))
       (list-of (let ([b (dig v '("buckets"))]) (if (list? b) b v)))))

(define (parse-d1 v)
  (map (lambda (o)
         (let ([tables (dig o '("num_tables"))])
           (item (dig-str o '("uuid")) (dig-str o '("name"))
                 (join-parts (list (if (number? tables) (plural tables "table" "tables") "") (human-size (dig o '("file_size")))) " · ")
                 'neutral "◫" o 'id (dig-str o '("uuid")))))
       (list-of v)))

(define (face-of-stage status)
  (cond [(equal? status "success") 'success]
        [(member status '("failure" "canceled")) 'failure]
        [(member status '("active" "idle")) 'running]
        [else 'neutral]))

(define (icon-of face)
  (cond [(equal? face 'success) "✓"] [(equal? face 'failure) "✗"] [(equal? face 'running) "●"]
        [(equal? face 'warning) "!"] [else "○"]))

(define (parse-pages v now)
  (map (lambda (o)
         (let* ([name (dig-str o '("name"))]
                [dep (dig o '("latest_deployment"))]
                [status (dig-str dep '("latest_stage" "status"))]
                [face (face-of-stage status)]
                [sub (dig-str o '("subdomain"))])
           (hash-insert
            (item name name (join-parts (list status (relative-time (dig-str dep '("created_on")) now)) " · ") face (icon-of face) o)
            'address (if (equal? sub "") "" (string-append "https://" sub)))))
       (list-of v)))

(define (parse-zones v)
  (map (lambda (o)
         (let* ([status (dig-str o '("status"))]
                [face (cond [(equal? status "active") 'success] [(member status '("pending" "initializing")) 'warning] [else 'skipped])])
           (hash-insert
            (item (dig-str o '("id")) (dig-str o '("name")) (join-parts (list (if (equal? status "active") "" status) (dig-str o '("plan" "name"))) " · ")
                  face (icon-of face) o 'id (dig-str o '("id")))
            'address (string-append "https://" (dig-str o '("name"))))))
       (list-of v)))

(define (pad-right s n) (if (>= (string-length s) n) s (string-append s (make-string (- n (string-length s)) #\space))))

(define (parse-dns v)
  (map (lambda (o)
         (let ([proxied? (equal? (dig o '("proxied")) #true)])
           (hash-insert
            (item (dig-str o '("id")) (string-append (pad-right (dig-str o '("type")) 5) " " (dig-str o '("name")))
                  (join-parts (list (dig-str o '("content")) (if proxied? "proxied" "")) " · ")
                  (if proxied? 'warning 'neutral) (if proxied? "☁" "·") o 'record-name (dig-str o '("name")))
            'address (dig-str o '("content")))))
       (list-of v)))

(define (parse-tunnels v)
  (map (lambda (o)
         (let* ([status (dig-str o '("status"))]
                [conns (length (list-of (dig o '("connections"))))]
                [face (cond [(equal? status "healthy") 'success] [(equal? status "degraded") 'warning]
                            [(equal? status "down") 'failure] [else 'skipped])])
           (item (dig-str o '("id")) (dig-str o '("name"))
                 (join-parts (list status (if (> conns 0) (plural conns "connection" "connections") "")) " · ")
                 face (icon-of face) o 'id (dig-str o '("id")))))
       (list-of v)))

;; Parsed result of a section -> list of items. `names` maps account ids to names (for the
;; resources of token policies).
(define (parse-section name v now)
  (cond [(equal? name "accounts") (parse-accounts v)]
        [(equal? name "tokens") (parse-tokens v now)]
        [(equal? name "perm-groups") (parse-perm-groups v)]
        [(equal? name "workers") (parse-workers v now)]
        [(starts-with-str? name "wsettings:") (parse-worker-settings v)]
        [(starts-with-str? name "pages-project:") (parse-pages-project v)]
        [(starts-with-str? name "triggers:") (parse-triggers v)]
        [(starts-with-str? name "buildvars:") (parse-build-vars (if (hash? v) v (hash)))]
        [(starts-with-str? name "wbase:") (parse-previews-base v)]
        [(starts-with-str? name "wpreviews:") (parse-worker-previews v now)]
        [(starts-with-str? name "pdeploy:") (parse-preview-deployment v)]
        [(starts-with-str? name "bsettings:") (parse-build-settings v)]
        [(starts-with-str? name "bpreviews:") (parse-build-previews v)]
        [(starts-with-str? name "bpreview:") (parse-build-preview v)]
        [(equal? name "kv") (parse-kv v)]
        [(starts-with-str? name "kv-keys:") (parse-kv-keys v now)]
        [(equal? name "r2") (parse-r2 v now)]
        [(equal? name "d1") (parse-d1 v)]
        [(equal? name "pages") (parse-pages v now)]
        [(equal? name "zones") (parse-zones v)]
        [(starts-with-str? name "dns:") (parse-dns v)]
        [(equal? name "tunnels") (parse-tunnels v)]
        [else '()]))

;;; --- dashboard links -------------------------------------------------------------------

(define DASH "https://dash.cloudflare.com")

;; The dashboard page of an item. `parent` is the item a child row belongs to (a zone for its
;; DNS records), else #f.
(define (dash-url section it a kind)
  (let ([a (or a "")])
    (cond
      [(equal? section "tokens") (section-url "tokens" a kind)]
      [(equal? section "accounts") (string-append DASH "/" (hash-ref it 'id) "/home")]
      [(equal? section "workers") (string-append DASH "/" a "/workers/services/view/" (url-encode (hash-ref it 'name)) "/production")]
      [(equal? section "triggers")
       (string-append DASH "/" a "/workers/services/view/" (url-encode (or (hash-try-get it 'worker) (hash-ref it 'name))) "/production/settings")]
      [(equal? section "kv") (string-append DASH "/" a "/workers/kv/namespaces/" (hash-ref it 'id))]
      [(equal? section "r2") (string-append DASH "/" a "/r2/default/buckets/" (url-encode (hash-ref it 'name)))]
      [(equal? section "d1") (string-append DASH "/" a "/workers/d1/databases/" (hash-ref it 'id))]
      [(equal? section "pages") (string-append DASH "/" a "/pages/view/" (url-encode (hash-ref it 'name)))]
      [(equal? section "zones") (string-append DASH "/" a "/" (hash-ref it 'name))]
      [(equal? section "tunnels") (string-append "https://one.dash.cloudflare.com/" a "/networks/tunnels")]
      [else (section-url section a kind)])))

(define (section-url section a kind)
  (let ([a (or a "")])
    (cond
      [(equal? section "tokens") (if (equal? kind 'account) (string-append DASH "/" a "/api-tokens") (string-append DASH "/profile/api-tokens"))]
      [(member section '("workers" "pages")) (string-append DASH "/" a "/workers-and-pages")]
      [(equal? section "kv") (string-append DASH "/" a "/workers/kv/namespaces")]
      [(equal? section "r2") (string-append DASH "/" a "/r2/overview")]
      [(equal? section "d1") (string-append DASH "/" a "/workers/d1")]
      [(equal? section "tunnels") (string-append "https://one.dash.cloudflare.com/" a "/networks/tunnels")]
      [(equal? section "accounts") DASH]
      [else (string-append DASH "/" a)])))

(define (item-address it) (hash-ref it 'address))

;;; --- token bodies ----------------------------------------------------------------------

;; "Workers Scripts Write, dns read" -> (cons matched-groups unknown-names). A name matches
;; groups with exactly that name (any case), else the one group whose name contains it.
(define (match-permissions groups text)
  (let loop ([names (filter (lambda (s) (not (equal? s ""))) (map trim (split-many text ",")))]
             [found '()]
             [unknown '()])
    (if (null? names)
        (cons (reverse found) (reverse unknown))
        (let* ([n (car names)]
               [exact (filter (lambda (g) (equal? (string-downcase (hash-ref g 'name)) (string-downcase n))) groups)]
               [partial (filter (lambda (g) (contains-ci? (hash-ref g 'name) n)) groups)]
               [hits (cond [(pair? exact) exact] [(= (length partial) 1) partial] [else '()])])
          (if (null? hits)
              (loop (cdr names) found (cons n unknown))
              (loop (cdr names) (append (reverse hits) found) unknown))))))

;; 'account 'zone 'user or 'other, from a permission group's scopes.
(define (group-scope g)
  (let ([scopes (hash-ref g 'scopes)])
    (cond [(member "com.cloudflare.api.account.zone" scopes) 'zone]
          [(member "com.cloudflare.api.account" scopes) 'account]
          [(pair? (filter (lambda (s) (starts-with-str? s "com.cloudflare.api.user")) scopes)) 'user]
          [else 'other])))

(define (group-ids gs) (map (lambda (g) (hash "id" (hash-ref g 'id))) gs))

;; The body that creates a token with `groups` on the account (account permissions) and on all
;; of the account's zones (zone permissions): (cons #t json) or (cons #f reason).
(define (token-create-body name groups account-id)
  (let ([acct (filter (lambda (g) (equal? (group-scope g) 'account)) groups)]
        [zone (filter (lambda (g) (equal? (group-scope g) 'zone)) groups)]
        [other (filter (lambda (g) (not (member (group-scope g) '(account zone)))) groups)]
        [akey (string-append "com.cloudflare.api.account." (or account-id ""))])
    (cond
      [(equal? (trim name) "") (cons #f "the token needs a name")]
      [(null? groups) (cons #f "list at least one permission")]
      [(pair? other)
       (cons #f (string-append (string-join (map (lambda (g) (hash-ref g 'name)) other) ", ")
                               ": only account and zone permissions can be set here, use the dashboard (w)"))]
      [(not account-id) (cons #f "no account selected")]
      [else
       (cons #t (json-stringify
                 (hash "name" (trim name)
                       "policies" (append
                                   (if (pair? acct) (list (hash "effect" "allow" "resources" (hash akey "*") "permission_groups" (group-ids acct))) '())
                                   (if (pair? zone)
                                       (list (hash "effect" "allow" "resources" (hash akey (hash "com.cloudflare.api.account.zone.*" "*"))
                                                   "permission_groups" (group-ids zone)))
                                       '())))
                 '("name" "policies")))])))

;; The body that changes a token's status, keeping everything else (the update replaces the
;; whole token).
(define (token-status-body raw status)
  (let* ([keep (lambda (h k) (let ([v (json-ref raw k #f)]) (if v (hash-insert h k v) h)))]
         [h (hash "name" (dig-str raw '("name"))
                  "status" status
                  "policies" (map (lambda (p)
                                    (hash "effect" (dig-str p '("effect"))
                                          "resources" (dig p '("resources"))
                                          "permission_groups" (map (lambda (g) (hash "id" (dig-str g '("id"))))
                                                                   (list-of (dig p '("permission_groups"))))))
                                  (list-of (dig raw '("policies")))))]
         [h (keep h "expires_on")]
         [h (keep h "not_before")]
         [h (keep h "condition")])
    (json-stringify h '("name" "status" "policies"))))

(define (roll-request kind a token-id)
  (list "PUT" (string-append (token-base kind a) "/" (url-encode token-id) "/value") "{}"))

(define (token-delete-request kind a token-id)
  (list "DELETE" (string-append (token-base kind a) "/" (url-encode token-id)) #f))

;;; --- Worker and Pages config ---------------------------------------------------------

;; "2024-09-23"
(define (valid-date? s)
  (and (= (string-length s) 10)
       (all-digits? (substring s 0 4)) (equal? (string-ref s 4) #\-)
       (all-digits? (substring s 5 7)) (equal? (string-ref s 7) #\-)
       (all-digits? (substring s 8 10))))

(define (all-digits? s) (null? (filter (lambda (c) (not (member c (string->list "0123456789")))) (string->list s))))

;; "nodejs_compat, foo bar" -> ("nodejs_compat" "foo" "bar")
(define (parse-flags text)
  (filter (lambda (s) (not (equal? s "")))
          (map trim (split-many (list->string (map (lambda (c) (if (equal? c #\space) #\, c)) (string->list text))) ","))))

;; Patch a Worker's settings. Cloudflare saves them as a new version of the Worker.
(define (worker-settings-patch a script settings)
  (list "PATCH" (acct-path a (string-append "/workers/scripts/" (url-encode script) "/settings"))
        (json-stringify settings) "form:settings"))

;; The bindings for a settings patch that sets or removes the variable `name`: every other
;; binding (secrets included) is inherited from the current version, so only `name` changes.
;; `new` is the variable's binding, or #f to remove it.
(define (worker-var-bindings raw-bindings name new)
  (append (map (lambda (b) (hash "type" "inherit" "name" (dig-str b '("name"))))
               (filter (lambda (b) (not (equal? (dig-str b '("name")) name))) (list-of raw-bindings)))
          (if new (list new) '())))

;; A variable binding: (cons #t binding) or (cons #f reason). A json variable stays json.
(define (worker-var-binding name text json?)
  (if json?
      (let ([v (safe-json text)])
        (if (car v)
            (cons #t (hash "type" "json" "name" name "json" (cdr v)))
            (cons #f "the value of a JSON variable must be valid JSON")))
      (cons #t (hash "type" "plain_text" "name" name "text" text))))

;; A Worker setting -> (cons #t settings-hash) or (cons #f reason). `s` is the parsed settings.
(define (worker-setting-body field text s)
  (cond
    [(equal? field 'compat-date)
     (if (valid-date? (trim text)) (cons #t (hash "compatibility_date" (trim text))) (cons #f "a date looks like 2024-09-23"))]
    [(equal? field 'compat-flags) (cons #t (hash "compatibility_flags" (parse-flags text)))]
    [(equal? field 'observability)
     (cons #t (hash "observability" (hash-insert (hash-ref s 'raw-observability) "enabled" (not (hash-ref s 'observability)))))]
    [(equal? field 'logpush) (cons #t (hash "logpush" (not (hash-ref s 'logpush))))]
    [else (cons #f "change this one in the dashboard (w)")]))

(define (pages-patch a project body)
  (list "PATCH" (acct-path a (string-append "/pages/projects/" (url-encode project))) (json-stringify body) "json"))

;; Set (or with value #f, remove) a variable of one environment ("production" or "preview").
(define (pages-var-body env name type value)
  (hash "deployment_configs" (hash env (hash "env_vars" (hash name (if value (hash "type" type "value" value) 'null))))))

;; A Pages setting -> (cons #t body) or (cons #f reason). The build config is sent whole, with
;; one value changed. `p` is the parsed project.
(define (pages-setting-body field env text p)
  (let* ([t (trim text)]
        [build (lambda (key) (cons #t (hash "build_config" (hash-insert (hash-ref p 'raw-build) key t))))])
    (cond
      [(equal? field 'branch) (if (equal? t "") (cons #f "the production branch can't be empty") (cons #t (hash "production_branch" t)))]
      [(equal? field 'build-command) (build "build_command")]
      [(equal? field 'dest) (build "destination_dir")]
      [(equal? field 'root) (build "root_dir")]
      [(equal? field 'compat-date)
       (if (valid-date? t)
           (cons #t (hash "deployment_configs" (hash env (hash "compatibility_date" t))))
           (cons #f "a date looks like 2024-09-23"))]
      [(equal? field 'compat-flags) (cons #t (hash "deployment_configs" (hash env (hash "compatibility_flags" (parse-flags text)))))]
      [else (cons #f "change this one in the dashboard (w)")])))

;;; --- Workers Builds ------------------------------------------------------------------

;; Change one setting of a build trigger. The editable settings are sent whole, with one value
;; changed, so nothing else moves. `t` is the parsed trigger.
(define (trigger-setting-body field text t)
  (let* ([raw (hash-ref t 'raw)]
         [keep (map (lambda (k) (cons k (json-ref raw k #f)))
                    '("trigger_name" "branch_includes" "branch_excludes" "build_command" "deploy_command"
                      "root_directory" "path_includes" "path_excludes"))]
         [base (foldl (lambda (kv h) (if (cdr kv) (hash-insert h (car kv) (cdr kv)) h)) (hash) keep)]
         [t-text (trim text)]
         [set (lambda (k v) (cons #t (hash-insert base k v)))])
    (cond
      [(equal? field 'branches)
       (if (null? (parse-flags text)) (cons #f "list at least one branch") (set "branch_includes" (parse-flags text)))]
      [(equal? field 'excludes) (set "branch_excludes" (parse-flags text))]
      [(equal? field 'build-command) (set "build_command" t-text)]
      [(equal? field 'deploy-command)
       (if (equal? t-text "") (cons #f "the deploy command can't be empty") (set "deploy_command" t-text))]
      [(equal? field 'root) (set "root_directory" (if (equal? t-text "") "/" t-text))]
      [else (cons #f "change this one in the dashboard (w)")])))

(define (trigger-patch a uuid body)
  (list "PATCH" (acct-path a (string-append "/builds/triggers/" (url-encode uuid))) (json-stringify body) "json"))

(define (build-var-put a uuid name value secret?)
  (list "PATCH" (acct-path a (string-append "/builds/triggers/" (url-encode uuid) "/environment_variables"))
        (json-stringify (hash name (hash "value" value "is_secret" secret?)))
        "json"))

(define (build-var-delete a uuid name)
  (list "DELETE" (acct-path a (string-append "/builds/triggers/" (url-encode uuid) "/environment_variables/" (url-encode name))) #f))

;;; --- changes per environment (targets) ------------------------------------------------

(define (merge-patch a path body) (list "PATCH" (acct-path a path) (json-stringify body) "merge"))
(define (json-patch a path body) (list "PATCH" (acct-path a path) (json-stringify body) "json"))

(define (secret-type? type) (and (member type '("secret_text" "secret_key")) #t))

;; An entry of an env map, or #f for a JSON variable whose text isn't JSON.
(define (env-entry type text)
  (if (equal? type "json")
      (let ([v (safe-json text)]) (and (car v) (hash "type" "json" "json" (cdr v))))
      (hash "type" (if (secret-type? type) "secret_text" type) "text" text)))

;; Set (value: a string) or remove (value: #f) the variable or secret `name` of `type`
;; ("plain_text" "json" "secret_text") in the environment of target `t`:
;; (cons #t request) or (cons #f reason).
(define (var-change-request t a name type value)
  (let* ([k (hash-ref t 'kind)]
         [wn (hash-ref (hash-ref t 'worker) 'name)]
         [secret? (secret-type? type)]
         [entry (and value (env-entry type value))]
         [build-entry (and value (hash "value" value "is_secret" secret?))])
    (cond
      [(and value (not entry)) (cons #f "the value of a JSON variable must be valid JSON")]
      [(equal? k 'prod)
       (cond
         [secret? (cons #t (if value (secret-put-request a wn name value) (secret-delete-request a wn name)))]
         [else
          (let ([b (if value (worker-var-binding name value (equal? type "json")) (cons #t #f))])
            (if (car b)
                (cons #t (worker-settings-patch a wn (hash "bindings" (worker-var-bindings (hash-ref (hash-ref t 'cfg) 'raw-bindings) name (cdr b)))))
                b))])]
      [(equal? k 'base)
       (cons #t (merge-patch a (string-append "/workers/workers/" (url-encode wn))
                             (hash "previews_base_config" (hash "env" (hash name (or entry 'null))))))]
      [(equal? k 'preview)
       (cons #t (merge-patch a (string-append "/workers/workers/" (url-encode wn) "/previews/" (url-encode (hash-ref t 'slug)) "/deployments/latest")
                             (hash "env" (hash name (or entry 'null)))))]
      [(equal? k 'trigger)
       (let ([uuid (hash-ref (hash-ref t 'trigger) 'uuid)])
         (cons #t (if value (build-var-put a uuid name value secret?) (build-var-delete a uuid name))))]
      [(equal? k 'bbase)
       (cons #t (json-patch a (string-append "/builds/workers/" (url-encode (hash-ref t 'tag)))
                            (hash "previews_base_config" (hash "environment_variables" (hash name (or build-entry 'null))))))]
      [(equal? k 'bpreview)
       (cons #t (json-patch a (string-append "/builds/workers/" (url-encode (hash-ref t 'tag)) "/previews/" (url-encode (hash-ref t 'id)))
                            (hash "settings" (hash "environment_variables" (hash name (or build-entry 'null))))))]
      [else (cons #f "this can't be changed here")])))

(define TOGGLE-FIELDS '(observability logpush previews-enabled auto-build))

(define (build-field-key field)
  (cond [(equal? field 'build-command) "build_command"]
        [(equal? field 'deploy-command) "deploy_command"]
        [(equal? field 'root) "root_directory"]
        [else #f]))

;; Change the setting `field` of target `t` to `text` (switches ignore it):
;; (cons #t request) or (cons #f reason).
(define (setting-change-request t a field text)
  (let* ([k (hash-ref t 'kind)]
         [cfg (hash-try-get t 'cfg)]
         [key (build-field-key field)]
         [v (let ([x (trim text)]) (if (and (equal? field 'root) (equal? x "")) "/" x))])
    (cond
      [(equal? k 'prod)
       (let ([b (worker-setting-body field text cfg)])
         (if (car b) (cons #t (worker-settings-patch a (hash-ref (hash-ref t 'worker) 'name) (cdr b))) b))]
      [(equal? k 'trigger)
       (let ([b (trigger-setting-body field text (hash-ref t 'trigger))])
         (if (car b) (cons #t (trigger-patch a (hash-ref (hash-ref t 'trigger) 'uuid) (cdr b))) b))]
      [(and (equal? field 'deploy-command) (equal? v "")) (cons #f "the deploy command can't be empty")]
      [(equal? k 'bbase)
       (let ([path (string-append "/builds/workers/" (url-encode (hash-ref t 'tag)))])
         (cond [(equal? field 'previews-enabled) (cons #t (json-patch a path (hash "previews_enabled" (not (hash-ref cfg 'previews-enabled)))))]
               [key (cons #t (json-patch a path (hash "previews_base_config" (hash key v))))]
               [else (cons #f "change this one in the dashboard (w)")]))]
      [(equal? k 'bpreview)
       (let ([path (string-append "/builds/workers/" (url-encode (hash-ref t 'tag)) "/previews/" (url-encode (hash-ref t 'id)))])
         (cond [(equal? field 'auto-build) (cons #t (json-patch a path (hash "auto_build" (not (hash-ref cfg 'auto-build)))))]
               [key (cons #t (json-patch a path (hash "settings" (hash key v))))]
               [else (cons #f "change this one in the dashboard (w)")]))]
      [else (cons #f "change this one in the dashboard (w)")])))

;; What to tell after a change, by where it went.
(define (change-note t)
  (let ([k (hash-ref t 'kind)])
    (cond [(equal? k 'base) ". New Previews start with it"]
          [(member k '(trigger bbase bpreview)) ". It applies from the next build"]
          [else ""])))

;;; --- secrets and KV --------------------------------------------------------------------

(define NAME-CHARS (string->list "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"))

;; A Worker secret name: letters, digits and _, not starting with a digit.
(define (valid-secret-name? s)
  (and (> (string-length s) 0)
       (not (member (string-ref s 0) (string->list "0123456789")))
       (null? (filter (lambda (c) (not (member c NAME-CHARS))) (string->list s)))))

(define (secret-put-request a script name value)
  (list "PUT" (acct-path a (string-append "/workers/scripts/" (url-encode script) "/secrets"))
        (json-stringify (hash "name" name "text" value "type" "secret_text") '("name" "type" "text"))))

(define (secret-delete-request a script name)
  (list "DELETE" (acct-path a (string-append "/workers/scripts/" (url-encode script) "/secrets/" (url-encode name))) #f))

(define (kv-value-request a ns key)
  (list "GET" (acct-path a (string-append "/storage/kv/namespaces/" (url-encode ns) "/values/" (url-encode key))) #f))

(define (kv-delete-request a ns key)
  (list "DELETE" (acct-path a (string-append "/storage/kv/namespaces/" (url-encode ns) "/values/" (url-encode key))) #f))

;;; --- the tree --------------------------------------------------------------------------

(define (make-row kind key depth label detail face icon open data)
  (hash 'kind kind 'key key 'depth depth 'label label 'detail detail 'face face 'icon icon 'open open 'data data))

(define (row-by-key rows key)
  (let loop ([rs rows] [i 0])
    (cond [(null? rs) #f]
          [(equal? (hash-ref (car rs) 'key) key) i]
          [else (loop (cdr rs) (+ i 1))])))

(define (note-row key depth text face)
  (make-row 'empty key depth text "" face "" 'leaf #f))

(define (item-matches? it needle)
  (or (contains-ci? (hash-ref it 'name) needle) (contains-ci? (hash-ref it 'detail) needle)))

;; Lookups in the model.
(define (m-items m name) (or (hash-try-get (hash-ref m 'data) name) '()))
(define (m-error m name) (hash-try-get (hash-ref m 'errors) name))
(define (m-loaded? m name) (and (hash-try-get (hash-ref m 'loaded) name) #t))

;; Lookups of a single parsed value (Worker settings, a Pages project).
(define (m-get m name) (hash-try-get (hash-ref m 'data) name))

;; The data name of an item's children.
(define (children-name section it)
  (cond [(equal? section "workers") (string-append "wsettings:" (hash-ref it 'name))]
        [(equal? section "pages") (string-append "pages-project:" (hash-ref it 'name))]
        [(equal? section "kv") (string-append "kv-keys:" (hash-ref it 'id))]
        [(equal? section "zones") (string-append "dns:" (hash-ref it 'id))]
        [else #f]))

(define (env-title env) (if (equal? env "production") "Production" "Preview"))

;; Row data: `base` (what the row belongs to) with its section.
(define (with-section base section) (hash-insert base 'section section))

;; A heading inside an item ("Variables 2"). Its section says what a adds under it.
(define (group-row key depth label count section base)
  (make-row 'group key depth label count 'neutral "" 'leaf (with-section base section)))

;; "compatibility date   2024-05-01". e edits it.
(define (setting-row key depth label value section base field)
  (make-row 'setting (string-append key ":" (symbol->string field)) depth label (if (equal? value "") "—" value)
            'neutral "" 'leaf (hash-insert (hash-insert (with-section base section) 'field field) 'value value)))

(define (leaf-rows prefix depth xs section base empty-text)
  (if (null? xs)
      (list (note-row (string-append "note:" prefix) depth empty-text 'neutral))
      (map (lambda (x)
             (make-row 'child (string-append prefix ":" (hash-ref x 'key)) depth (hash-ref x 'name) (hash-ref x 'detail)
                       (hash-ref x 'face) (hash-ref x 'icon) 'leaf
                       (hash-insert (with-section base section) 'item x)))
           xs)))

;; Variables, secrets and bindings. `secs`: the sections of the three kinds of rows.
(define (config-rows key depth base cfg secs vars-title secrets-title)
  (let ([vars (hash-ref cfg 'vars)] [secrets (hash-ref cfg 'secrets)] [bindings (hash-ref cfg 'bindings)])
    (append
     (list (group-row (string-append "grp:vars:" key) depth vars-title (number->string (length vars)) (list-ref secs 0) base))
     (leaf-rows (string-append "var:" key) (+ depth 1) vars (list-ref secs 0) base "No variables (a adds one)")
     (list (group-row (string-append "grp:secrets:" key) depth secrets-title (number->string (length secrets)) (list-ref secs 1) base))
     (leaf-rows (string-append "secret:" key) (+ depth 1) secrets (list-ref secs 1) base "No secrets (a adds one)")
     (if (null? bindings)
         '()
         (cons (group-row (string-append "grp:bindings:" key) depth "Bindings" (number->string (length bindings)) (list-ref secs 2) base)
               (leaf-rows (string-append "binding:" key) (+ depth 1) bindings (list-ref secs 2) base ""))))))

(define (loading-notes m name depth)
  (cond
    [(m-error m name) (list (note-row (string-append "note:" name) depth (m-error m name) 'warning))]
    [(not (m-loaded? m name)) (list (note-row (string-append "note:" name) depth "loading…" 'neutral))]
    [else #f]))

(define (on-off b) (if b "on" "off"))

;;; --- Worker environments ---------------------------------------------------------------
;;
;; Under an expanded Worker:
;;   Production       runtime settings, variables, secrets, bindings, and its Git build trigger(s)
;;   Previews base    what new Previews start from: variables, secrets, and the Preview build settings
;;   Preview · dev    one per Preview (branch): its own variables and secrets, and its build settings
;; Each row under them carries a target (see target-label), which says where a change goes.

(define (worker-label w)
  (if (hash-ref w 'env) (string-append (hash-ref w 'service) " · " (hash-ref w 'env)) (hash-ref w 'name)))

(define (target-label t) (hash-ref t 'label))

(define (env-summary cfg)
  (join-parts (list (plural (length (hash-ref cfg 'vars)) "variable" "variables")
                    (plural (length (hash-ref cfg 'secrets)) "secret" "secrets"))
              " · "))

(define (tbase t) (hash 'target t 'parent (hash-ref t 'worker)))

(define TSECS '("tvars" "tsecrets" "tbindings"))

(define (target-config-rows key depth t cfg vars-title secrets-title)
  (config-rows key depth (tbase t) cfg TSECS vars-title secrets-title))

(define (strip-https u) (if (starts-with-str? u "https://") (after-prefix u "https://") u))

(define (worker-children m w depth expanded)
  (let* ([n (hash-ref w 'name)]
         [tag (hash-ref w 'tag)]
         [s (m-get m (string-append "wsettings:" n))]
         [base (m-get m (string-append "wbase:" n))]
         [previews (m-items m (string-append "wpreviews:" n))]
         [bs (and (not (equal? tag "")) (m-get m (string-append "bsettings:" tag)))]
         [bps (if (equal? tag "") '() (m-items m (string-append "bpreviews:" tag)))]
         [open? (lambda (k) (and (member k expanded) #t))]
         [owner (hash 'section "workers" 'parent w)]
         [prod-key (string-append "prod:" n)]
         [base-key (string-append "base:" n)]
         [show-base? (or (pair? previews)
                         (and base (or (pair? (hash-ref base 'vars)) (pair? (hash-ref base 'secrets))))
                         (and bs (hash-ref bs 'previews-enabled)))])
    (append
     (cons (make-row 'env prod-key depth "Production" (if s (env-summary s) "") 'success "◆" (open? prod-key) owner)
           (if (open? prod-key) (prod-rows m w s (+ depth 1) expanded) '()))
     (if show-base?
         (cons (make-row 'env base-key depth "Previews base" (join-parts (list "new Previews start from this" (if base (env-summary base) "")) " · ")
                         'queued "◆" (open? base-key) owner)
               (if (open? base-key) (base-rows m w base bs (+ depth 1)) '()))
         '())
     (apply append
            (map (lambda (p)
                   (let* ([key (string-append "pv:" n ":" (hash-ref p 'slug) ":" (hash-ref p 'id) ":" tag)]
                          [bp (let ([x (filter (lambda (b) (equal? (hash-ref b 'id) (hash-ref p 'id))) bps)]) (and (pair? x) (car x)))])
                     (cons (make-row 'env key depth (string-append "Preview · " (hash-ref p 'name))
                                     (join-parts (list (if bp (string-append "branch " (hash-ref bp 'branch)) "")
                                                       (strip-https (hash-ref p 'url)) (hash-ref p 'detail))
                                                 " · ")
                                     'queued "◆" (open? key) (hash-insert owner 'item p))
                           (if (open? key) (preview-rows m w p bp (+ depth 1)) '()))))
                 previews)))))

(define (prod-rows m w s depth expanded)
  (let* ([n (hash-ref w 'name)]
         [t (hash 'kind 'prod 'worker w 'cfg s 'label (string-append (worker-label w) " · Production")
                  'reload (list (string-append "wsettings:" n) "workers"))]
         [b (tbase t)]
         [k (string-append "prod:" n)])
    (or (loading-notes m (string-append "wsettings:" n) depth)
        (append
         (list (group-row (string-append "grp:settings:" k) depth "Runtime settings" "" "tset" b)
               (setting-row (string-append "set:" k) (+ depth 1) "compatibility date" (hash-ref s 'compat-date) "tset" b 'compat-date)
               (setting-row (string-append "set:" k) (+ depth 1) "compatibility flags" (string-join (hash-ref s 'compat-flags) ", ") "tset" b 'compat-flags)
               (setting-row (string-append "set:" k) (+ depth 1) "observability" (on-off (hash-ref s 'observability)) "tset" b 'observability)
               (setting-row (string-append "set:" k) (+ depth 1) "logpush" (on-off (hash-ref s 'logpush)) "tset" b 'logpush)
               (setting-row (string-append "set:" k) (+ depth 1) "placement" (if (equal? (hash-ref s 'placement) "") "default" (hash-ref s 'placement)) "tset" b 'placement)
               (setting-row (string-append "set:" k) (+ depth 1) "usage model" (hash-ref s 'usage-model) "tset" b 'usage-model))
         (target-config-rows k depth t s "Variables" "Secrets")
         (trigger-rows m w depth expanded)))))

;; The Git build triggers of production (Workers Builds).
(define (trigger-rows m w depth expanded)
  (let* ([tag (hash-ref w 'tag)]
         [name (string-append "triggers:" tag)]
         [triggers (m-items m name)]
         [note (lambda (text) (list (note-row (string-append "note:" name) (+ depth 1) text 'neutral)))])
    (cons (group-row (string-append "grp:builds:" (hash-ref w 'name)) depth "Build" (if (pair? triggers) (hash-ref (car triggers) 'repo) "") "tset"
                     (hash 'parent w))
          (cond
            [(equal? tag "") (note "The API didn't return this Worker's tag")]
            [(loading-notes m name (+ depth 1)) (loading-notes m name (+ depth 1))]
            [(null? triggers) (note "Not connected to Git (w opens the build settings)")]
            [else
             (apply append
                    (map (lambda (tr)
                           (let* ([key (string-append "trig:" (hash-ref tr 'uuid))]
                                  [open? (and (member key expanded) #t)]
                                  [t (hash 'kind 'trigger 'worker w 'trigger tr
                                           'label (string-append (worker-label w) " · Production build")
                                           'reload (list (string-append "buildvars:" (hash-ref tr 'uuid)) name))])
                             (cons (make-row 'env key (+ depth 1)
                                             (if (pair? (hash-ref tr 'branches)) (string-append "branch " (string-join (hash-ref tr 'branches) ", ")) "trigger")
                                             (hash-ref tr 'deploy-command) 'success "⚙" open? (hash-insert (tbase t) 'section "workers"))
                                   (if open? (trigger-children m t (+ depth 2)) '()))))
                         triggers))]))))

(define (trigger-children m t depth)
  (let* ([tr (hash-ref t 'trigger)]
         [k (hash-ref tr 'uuid)]
         [b (tbase t)]
         [vname (string-append "buildvars:" k)])
    (append
     (list (setting-row (string-append "set:trig:" k) depth "branches" (string-join (hash-ref tr 'branches) ", ") "tset" b 'branches)
           (setting-row (string-append "set:trig:" k) depth "excluded branches" (string-join (hash-ref tr 'excludes) ", ") "tset" b 'excludes)
           (setting-row (string-append "set:trig:" k) depth "build command" (hash-ref tr 'build-command) "tset" b 'build-command)
           (setting-row (string-append "set:trig:" k) depth "deploy command" (hash-ref tr 'deploy-command) "tset" b 'deploy-command)
           (setting-row (string-append "set:trig:" k) depth "root directory" (hash-ref tr 'root) "tset" b 'root))
     (or (loading-notes m vname depth)
         (target-config-rows (string-append "trig:" k) depth t (m-get m vname) "Build variables" "Build secrets")))))

;; Build settings rows of a Preview build config (the base, or one Preview).
(define (build-setting-rows key depth b cfg toggle-label toggle-field toggle-value)
  (list (setting-row key depth "build command" (hash-ref cfg 'build-command) "tset" b 'build-command)
        (setting-row key depth "deploy command" (hash-ref cfg 'deploy-command) "tset" b 'deploy-command)
        (setting-row key depth "root directory" (hash-ref cfg 'root) "tset" b 'root)
        (setting-row key depth toggle-label (on-off toggle-value) "tset" b toggle-field)))

(define (base-rows m w base bs depth)
  (let* ([n (hash-ref w 'name)]
         [tag (hash-ref w 'tag)]
         [t (hash 'kind 'base 'worker w 'label (string-append (worker-label w) " · Previews base") 'reload (list (string-append "wbase:" n)))]
         [bt (hash 'kind 'bbase 'worker w 'tag tag 'cfg bs 'label (string-append (worker-label w) " · Previews base build")
                   'reload (list (string-append "bsettings:" tag)))]
         [bname (string-append "bsettings:" tag)])
    (append
     (or (loading-notes m (string-append "wbase:" n) depth)
         (target-config-rows (string-append "base:" n) depth t base "Variables" "Secrets"))
     (if (equal? tag "")
         '()
         (cons (group-row (string-append "grp:bbase:" n) depth "Build" "Preview builds of every branch" "tset" (tbase bt))
               (or (loading-notes m bname (+ depth 1))
                   (append (build-setting-rows (string-append "set:bbase:" n) (+ depth 1) (tbase bt) bs "Preview builds" 'previews-enabled
                                               (hash-ref bs 'previews-enabled))
                           (target-config-rows (string-append "bbase:" n) (+ depth 1) bt bs "Build variables" "Build secrets"))))))))

(define (preview-rows m w p bp depth)
  (let* ([n (hash-ref w 'name)]
         [tag (hash-ref w 'tag)]
         [slug (hash-ref p 'slug)]
         [dname (string-append "pdeploy:" n ":" slug)]
         [t (hash 'kind 'preview 'worker w 'slug slug 'label (string-append (worker-label w) " · Preview " (hash-ref p 'name))
                  'reload (list dname))]
         [bname (and bp (string-append "bpreview:" tag ":" (hash-ref bp 'id)))]
         [bcfg (and bname (m-get m bname))]
         [bt (and bp (hash 'kind 'bpreview 'worker w 'tag tag 'id (hash-ref bp 'id) 'cfg bcfg
                           'label (string-append (worker-label w) " · Preview " (hash-ref p 'name) " build") 'reload (list bname)))])
    (append
     (or (loading-notes m dname depth)
         (target-config-rows (string-append "pvrt:" (hash-ref p 'id)) depth t (m-get m dname) "Variables" "Secrets"))
     (if (not bp)
         '()
         (cons (group-row (string-append "grp:bpv:" (hash-ref p 'id)) depth "Build" (string-append "branch " (hash-ref bp 'branch)) "tset" (tbase bt))
               (or (loading-notes m bname (+ depth 1))
                   (append (build-setting-rows (string-append "set:bpv:" (hash-ref p 'id)) (+ depth 1) (tbase bt) bcfg "build on push" 'auto-build
                                               (hash-ref bcfg 'auto-build))
                           (target-config-rows (string-append "bpv:" (hash-ref p 'id)) (+ depth 1) bt bcfg "Build variables" "Build secrets"))))))))

;; Row data of a Pages project row (env: "production", "preview" or #f).
(define (pbase it env) (hash 'parent it 'env env))

;; Under an expanded Pages project: build settings, then Production and Preview, each with its
;; own compatibility settings, variables, secrets and bindings.
(define (pages-children m it depth expanded)
  (let* ([name (children-name "pages" it)]
         [p (m-get m name)])
    (or (loading-notes m name depth)
        (let ([key (hash-ref it 'name)] [sec "psettings"])
          (append
           (list (group-row (string-append "grp:build:" key) depth "Build settings" (if (hash-ref p 'source?) "" "direct upload") sec (pbase it #f))
                 (setting-row (string-append "set:" key) (+ depth 1) "production branch" (hash-ref p 'branch) sec (pbase it #f) 'branch)
                 (setting-row (string-append "set:" key) (+ depth 1) "build command" (hash-ref p 'build-command) sec (pbase it #f) 'build-command)
                 (setting-row (string-append "set:" key) (+ depth 1) "output directory" (hash-ref p 'dest) sec (pbase it #f) 'dest)
                 (setting-row (string-append "set:" key) (+ depth 1) "root directory" (hash-ref p 'root) sec (pbase it #f) 'root))
           (apply append
                  (map (lambda (env)
                         (let* ([cfg (hash-ref p (string->symbol env))]
                                [ekey (string-append "env:pages:" key ":" env)]
                                [open? (and (member ekey expanded) #t)]
                                [k (string-append key ":" env)])
                           (cons (make-row 'env ekey depth (env-title env)
                                           (join-parts (list (plural (length (hash-ref cfg 'vars)) "variable" "variables")
                                                             (plural (length (hash-ref cfg 'secrets)) "secret" "secrets"))
                                                       " · ")
                                           (if (equal? env "production") 'success 'queued) "◆" open?
                                           (hash 'section "pages" 'parent it 'env env))
                                 (if open?
                                     (append
                                      (list (setting-row (string-append "set:" k) (+ depth 1) "compatibility date" (hash-ref cfg 'compat-date) sec (pbase it env) 'compat-date)
                                            (setting-row (string-append "set:" k) (+ depth 1) "compatibility flags" (string-join (hash-ref cfg 'compat-flags) ", ") sec (pbase it env) 'compat-flags))
                                      (config-rows k (+ depth 1) (pbase it env) cfg '("pvars" "psecrets" "pbindings") "Variables" "Secrets"))
                                     '()))))
                       '("production" "preview"))))))))

(define (child-section section) (if (equal? section "kv") "kv-keys" "dns"))

;; The rows under an expanded item: a token's policies, a Worker's config, a Pages project's
;; config, a namespace's keys, a zone's records.
(define (item-children m section it needle depth expanded)
  (let ([pkey (string-append section ":" (hash-ref it 'key))])
    (cond
      [(equal? section "tokens")
       (let ([policies (parse-policies (hash-ref it 'raw) (hash-ref m 'names))])
         (if (null? policies)
             (list (note-row (string-append "note:" pkey) depth "No policies" 'neutral))
             (apply append
                    (map (lambda (p i)
                           (cons (make-row 'group (string-append "pol:" pkey ":" (number->string i)) depth
                                           (string-append (hash-ref p 'effect) " · " (hash-ref p 'resources))
                                           "" (if (equal? (hash-ref p 'effect) "deny") 'failure 'neutral) "" 'leaf
                                           (hash 'section "tokens" 'parent it))
                                 (map (lambda (perm)
                                        (make-row 'child (string-append "perm:" pkey ":" (number->string i) ":" perm) (+ depth 1)
                                                  perm "" 'neutral "◇" 'leaf (hash 'section "tokens" 'parent it 'permission perm)))
                                      (hash-ref p 'permissions))))
                         policies (range 0 (length policies))))))]
      [(equal? section "workers") (worker-children m it depth expanded)]
      [(equal? section "pages") (pages-children m it depth expanded)]
      [else
       (let* ([name (children-name section it)]
              [kids (filter (lambda (k) (item-matches? k needle)) (m-items m name))])
         (or (loading-notes m name depth)
             (if (null? (m-items m name))
                 (list (note-row (string-append "note:" name) depth (if (equal? section "kv") "No keys" "No DNS records") 'neutral))
                 (leaf-rows (string-append "child:" name) depth kids (child-section section) (pbase it #f) ""))))])))

(define (expandable? section) (member section '("tokens" "workers" "pages" "kv" "zones")))

(define (item-row m section it expanded depth label detail)
  (let* ([key (string-append "item:" section ":" (hash-ref it 'key))]
         [open (if (expandable? section) (and (member key expanded) #t) 'leaf)]
         [current? (or (and (equal? section "accounts") (hash-ref m 'account) (equal? (hash-ref it 'id) (hash-ref m 'account)))
                       (and (equal? section "tokens") (hash-ref m 'token-id) (equal? (hash-ref it 'key) (hash-ref m 'token-id))))]
         [detail (if (and current? (equal? section "tokens")) (join-parts (list "this panel's token" detail) " · ") detail)])
    (make-row 'item key depth label detail
              (if (and current? (equal? section "accounts")) 'success (hash-ref it 'face))
              (if (and current? (equal? section "accounts")) "✓" (hash-ref it 'icon))
              open (hash 'section section 'item it))))

;; An item row and, when it is open, its children.
(define (item-tree m section it expanded needle depth label detail)
  (let ([row (item-row m section it expanded depth label detail)])
    (cons row (if (equal? (hash-ref row 'open) #t) (item-children m section it needle (+ depth 1) expanded) '()))))

;; Workers grouped by service: (list (cons service items) ...), top-level Worker first.
(define (group-services items)
  (let* ([services (foldl (lambda (it acc) (if (member (hash-ref it 'service) acc) acc (append acc (list (hash-ref it 'service))))) '() items)])
    (map (lambda (svc)
           (let ([its (filter (lambda (it) (equal? (hash-ref it 'service) svc)) items)])
             (cons svc (append (filter (lambda (it) (not (hash-ref it 'env))) its)
                               (filter (lambda (it) (hash-ref it 'env)) its)))))
         services)))

;; A Worker with wrangler environments shows as its service, with one row per environment.
(define (worker-rows m items expanded needle)
  (apply append
         (map (lambda (g)
                (let ([svc (car g)] [its (cdr g)])
                  (if (and (= (length its) 1) (not (hash-ref (car its) 'env)))
                      (item-tree m "workers" (car its) expanded needle 1 (hash-ref (car its) 'name) (hash-ref (car its) 'detail))
                      (let* ([key (string-append "svc:workers:" svc)]
                             [open? (or (and (member key expanded) #t) (not (equal? needle "")))])
                        (cons (make-row 'service key 1 svc (plural (length its) "environment" "environments") 'neutral "λ" open?
                                        (hash 'section "workers"))
                              (if open?
                                  (apply append
                                         (map (lambda (it)
                                                (item-tree m "workers" it expanded needle 2 (or (hash-ref it 'env) "top-level")
                                                           (join-parts (list (hash-ref it 'name) (hash-ref it 'detail)) " · ")))
                                              its))
                                  '()))))))
              (group-services items))))

(define (truncated? m name)
  (let ([info (hash-try-get (hash-ref m 'info) name)])
    (and info (hash? info)
         (let ([total (json-ref info "total_count" #f)] [count (json-ref info "count" #f)])
           (and (number? total) (number? count) (> total count))))))

(define (section-rows name m expanded needle)
  (let* ([items (m-items m name)]
         [error (m-error m name)]
         [loaded? (m-loaded? m name)]
         [open? (and (member (string-append "sec:" name) expanded) #t)]
         [shown (filter (lambda (it) (item-matches? it needle)) items)]
         [count (cond [error ""] [(not loaded?) ""]
                      [else (string-append (number->string (length items)) (if (truncated? m name) "+" ""))])]
         [note (lambda (text face) (list (note-row (string-append "note:" name) 1 text face)))])
    (cons
     (make-row 'section (string-append "sec:" name) 0 (section-title name) count 'neutral "" open? (hash 'section name))
     (cond
       [(not open?) '()]
       [error (note error 'warning)]
       [(not loaded?) (note "loading…" 'neutral)]
       [(null? items)
        (note (cond [(equal? name "tokens") "No API tokens (a creates one)"]
                    [(equal? name "accounts") "The token can't see any account"]
                    [else "None in this account"])
              'neutral)]
       [(equal? name "workers") (worker-rows m shown expanded needle)]
       [else
        (apply append
               (map (lambda (it) (item-tree m name it expanded needle 1 (hash-ref it 'name) (hash-ref it 'detail))) shown))]))))

;; The visible rows of the whole panel.
;; m: (hash 'data 'errors 'loaded 'info 'account 'token-id 'names 'now).
(define (build-rows m expanded needle)
  (append
   (if (hash-ref m 'account) '() (list (note-row "note:no-account" 1 "No account: the token can't see one (Accounts below)" 'warning)))
   (apply append (map (lambda (name) (section-rows name m expanded needle)) SECTIONS))))

;; "3 tokens · 4 workers · 2 zones" for the header, from what has loaded.
(define (summary data)
  (let ([get (lambda (n) (hash-try-get data n))])
    (join-parts
     (list (let ([t (get "tokens")]) (if t (plural (length t) "token" "tokens") ""))
           (let ([w (get "workers")]) (if w (plural (length w) "worker" "workers") ""))
           (let ([z (get "zones")]) (if z (plural (length z) "zone" "zones") "")))
     " · ")))

;; "token active · expires in 20d" for the header.
(define (token-summary token now)
  (if (not token)
      ""
      (let ([exp (hash-ref token 'expires)])
        (join-parts (list (string-append (if (equal? (hash-ref token 'kind) 'account) "account token " "token ") (hash-ref token 'status))
                          (let ([u (time-until exp now)]) (if (equal? u "") "" (string-append "expires " u))))
                    " · "))))
