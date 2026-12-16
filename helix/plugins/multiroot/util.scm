;; Pure helpers for multiroot.hx (no Helix APIs, so they can be tested with `steel`).

(provide expand-path
         normalize-dir
         dir-of
         owning-folder
         sanitize
         shell-quote
         env-pairs
         find-by-name
         string-in-list?
         strip-slash)

(define (strip-slash p)
  (if (and (> (string-length p) 1) (ends-with? p "/"))
      (strip-slash (substring p 0 (- (string-length p) 1)))
      p))

(define (home) (or (with-handler (lambda (_) #f) (env-var "HOME")) ""))

;; Expand "~" and resolve relative paths against `base`. Does not touch the filesystem.
(define (expand-path p base)
  (strip-slash
   (cond
     [(equal? p "~") (home)]
     [(starts-with? p "~/") (string-append (home) (substring p 1 (string-length p)))]
     [(starts-with? p "/") p]
     [(equal? p ".") base]
     [(starts-with? p "./") (string-append base "/" (substring p 2 (string-length p)))]
     [else (string-append base "/" p)])))

;; Resolve symlinks and ".." when the path exists.
(define (normalize-dir p)
  (with-handler (lambda (_) p) (strip-slash (canonicalize-path p))))

(define (dir-of file)
  (let ([i (let loop ([i (- (string-length file) 1)])
             (cond [(< i 0) #f]
                   [(char=? (string-ref file i) #\/) i]
                   [else (loop (- i 1))]))])
    (cond [(not i) "."] [(= i 0) "/"] [else (substring file 0 i)])))

;; Longest folder that contains `path`, or #f.
(define (owning-folder path folders)
  (let loop ([fs folders] [best #f])
    (cond
      [(null? fs) best]
      [(and (or (equal? path (car fs)) (starts-with? path (string-append (car fs) "/")))
            (or (not best) (> (string-length (car fs)) (string-length best))))
       (loop (cdr fs) (car fs))]
      [else (loop (cdr fs) best)])))

;; File-name-safe version of a path.
(define (sanitize s)
  (string-replace (string-replace s "/" "%") " " "_"))

(define (shell-quote s)
  (string-append "'" (string-replace s "'" "'\\''") "'"))

;; hash of string->string  =>  ("K=V" ...), sorted for stable output.
(define (env-pairs h)
  (if (hash? h)
      (map (lambda (k) (string-append k "=" (let ([v (hash-ref h k)]) (if (string? v) v (number->string v)))))
           (sort (hash-keys->list h) string<?))
      '()))

;; First element of `items` (hashes with a "name" key) whose name equals `name`, else #f.
(define (find-by-name items name)
  (let loop ([xs items])
    (cond
      [(null? xs) #f]
      [(and (hash? (car xs)) (equal? (hash-try-get (car xs) "name") name)) (car xs)]
      [else (loop (cdr xs))])))

(define (string-in-list? s xs) (if (member s xs) #true #false))

;;; --- strings ------------------------------------------------------------------

(provide split-at-char
         camel->kebab
         deep-merge
         vim-keys->helix
         vim-rhs->helix
         vim-modes->helix
         lsp-server-name)

(define (upper? c) (and (char=? c (char-upcase c)) (not (char=? c (char-downcase c)))))

(define (lower-name? s)
  (and (> (string-length s) 0)
       (let loop ([cs (string->list s)])
         (cond
           [(null? cs) #true]
           [(or (char=? (car cs) #\_) (and (char>=? (car cs) #\a) (char<=? (car cs) #\z))) (loop (cdr cs))]
           [else #false]))))

;; "task:build" #\:  =>  ("task" . "build"), or #f when `ch` is absent.
(define (split-at-char s ch)
  (let loop ([i 0])
    (cond
      [(>= i (string-length s)) #f]
      [(char=? (string-ref s i) ch) (cons (substring s 0 i) (substring s (+ i 1) (string-length s)))]
      [else (loop (+ i 1))])))

;; "WorkspaceAddFolder" => "workspace-add-folder"
(define (camel->kebab s)
  (list->string
   (let loop ([cs (string->list s)] [first? #true] [acc '()])
     (cond
       [(null? cs) (reverse acc)]
       [(upper? (car cs))
        (loop (cdr cs) #false (cons (char-downcase (car cs)) (if first? acc (cons #\- acc))))]
       [else (loop (cdr cs) #false (cons (car cs) acc))]))))

;; Recursive merge of two hashes; values from `b` win, nested hashes are merged.
(define (deep-merge a b)
  (if (and (hash? a) (hash? b))
      (foldl (lambda (k acc)
               (hash-insert acc k (if (hash-contains? acc k) (deep-merge (hash-ref acc k) (hash-ref b k)) (hash-ref b k))))
             a
             (hash-keys->list b))
      b))

;;; --- vim key notation -> Helix keys ----------------------------------------------

(define *vim-key-names*
  (hash "leader" "space" "localleader" "space" "space" "space" "cr" "ret" "enter" "ret" "return" "ret"
        "esc" "esc" "tab" "tab" "bs" "backspace" "backspace" "backspace" "del" "del" "insert" "ins"
        "up" "up" "down" "down" "left" "left" "right" "right" "home" "home" "end" "end"
        "pageup" "pageup" "pagedown" "pagedown" "lt" "<" "gt" ">" "bar" "|" "bslash" "\\" "minus" "minus"))

(define (plain-key c)
  (cond
    [(char=? c #\space) "space"]
    [(char=? c #\-) "minus"]
    [else (string c)]))

;; Inside of a <...> token ("C-s", "leader", "S-Tab") => Helix key, or #f.
(define (special-key inner)
  (let loop ([s inner] [mods ""])
    (if (and (> (string-length s) 2)
             (char=? (string-ref s 1) #\-)
             (member (char-downcase (string-ref s 0)) '(#\c #\a #\m #\s)))
        (let ([m (char-downcase (string-ref s 0))])
          (loop (substring s 2 (string-length s))
                (string-append mods (cond [(char=? m #\c) "C-"] [(char=? m #\s) "S-"] [else "A-"]))))
        (let* ([low (string-downcase s)]
               [key (cond
                      [(= (string-length s) 1) (plain-key (if (equal? mods "") (string-ref s 0) (string-ref low 0)))]
                      [(hash-try-get *vim-key-names* low) => (lambda (k) k)]
                      [(and (starts-with? low "f") (string->number (substring low 1 (string-length low))))
                       (string-append "F" (substring low 1 (string-length low)))]
                      [else #f])])
          (and key (string-append mods key))))))

;; "<leader>ad" => ("space" "a" "d"); "<C-s>" => ("C-s"). #f when a key is not understood.
(define (vim-keys->helix lhs)
  (let loop ([cs (string->list lhs)] [acc '()])
    (cond
      [(null? cs) (if (null? acc) #f (reverse acc))]
      [(and (char=? (car cs) #\<) (member #\> (cdr cs)))
       (let* ([inner (let grab ([xs (cdr cs)] [r (quote ())]) (if (char=? (car xs) #\>) (list->string (reverse r)) (grab (cdr xs) (cons (car xs) r))))]
              [rest (list-tail cs (+ 2 (string-length inner)))]
              [key (special-key inner)])
         (if key (loop rest (cons key acc)) #f))]
      [else (loop (cdr cs) (cons (plain-key (car cs)) acc))])))

;; Neovim command names whose Helix name is not just the kebab-case form.
(define *nvim-commands* (hash "WorkspaceTermRun" "workspace-term"))

(define (strip-prefix-ci s prefix)
  (if (and (>= (string-length s) (string-length prefix))
           (equal? (string-downcase (substring s 0 (string-length prefix))) prefix))
      (substring s (string-length prefix) (string-length s))
      #f))

(define (strip-suffix-ci s suffix)
  (let ([n (string-length s)] [m (string-length suffix)])
    (if (and (>= n m) (equal? (string-downcase (substring s (- n m) n)) suffix)) (substring s 0 (- n m)) s)))

;; Keymap right-hand side => Helix keymap value, or #f when it cannot be expressed.
;;   ":WorkspaceTask build<CR>"  => ":workspace-task build"
;;   "<cmd>AcmeDeploy<cr>"        => ":workspace-cmd AcmeDeploy" (AcmeDeploy is in `project-commands`)
;;   ":write"                     => ":write"     (Helix typable commands pass through)
;;   "file_picker"                => "file_picker" (Helix static commands pass through)
(define (vim-rhs->helix rhs project-commands)
  (let* ([s (trim rhs)]
         [body (or (strip-prefix-ci s "<cmd>") (and (starts-with? s ":") (substring s 1 (string-length s))))])
    (cond
      [(not body) (if (lower-name? s) s #f)]
      [else
       (let* ([body (trim (strip-suffix-ci (trim body) "<cr>"))]
              [parts (split-whitespace body)])
         (if (null? parts)
             #f
             (let* ([cmd (car parts)]
                    [args (cdr parts)]
                    [hx (cond
                          [(member cmd project-commands) (string-append "workspace-cmd " cmd)]
                          [(hash-try-get *nvim-commands* cmd) => (lambda (c) c)]
                          [(and (starts-with? cmd "Workspace") (upper? (string-ref cmd 0))) (camel->kebab cmd)]
                          [else cmd])])
               (string-append ":" hx (if (null? args) "" (string-append " " (string-join args " ")))))))])))

;; "n" / ("n" "x") => Helix modes ("normal" "select"). Unknown modes are dropped.
(define (vim-modes->helix mode)
  (let loop ([ms (cond [(string? mode) (list mode)] [(list? mode) mode] [else '("n")])] [acc '()])
    (if (null? ms)
        (reverse acc)
        (let ([m (cond
                   [(member (car ms) '("n" "normal")) "normal"]
                   [(member (car ms) '("v" "x" "s" "select")) "select"]
                   [(member (car ms) '("i" "insert")) "insert"]
                   [else #f])])
          (loop (cdr ms) (if (and m (not (member m acc))) (cons m acc) acc))))))

;;; --- LSP server names --------------------------------------------------------------

;; nvim-lspconfig name => Helix language server name. Unknown names are used as-is,
;; so Helix names from languages.toml work too.
(define *lsp-names*
  (hash "lua_ls" "lua-language-server" "ts_ls" "typescript-language-server" "tsserver" "typescript-language-server"
        "vtsls" "vtsls" "rust_analyzer" "rust-analyzer" "jsonls" "vscode-json-language-server"
        "cssls" "vscode-css-language-server" "html" "vscode-html-language-server"
        "eslint" "vscode-eslint-language-server" "yamlls" "yaml-language-server" "bashls" "bash-language-server"
        "dockerls" "docker-langserver" "tailwindcss" "tailwindcss-ls" "dartls" "dart" "taplo" "taplo"
        "svelte" "svelteserver" "volar" "vuels" "vue_ls" "vuels" "intelephense" "intelephense"
        "ruff" "ruff" "pylsp" "pylsp" "pyright" "pyright" "basedpyright" "basedpyright" "gopls" "gopls"
        "clangd" "clangd" "zls" "zls" "marksman" "marksman" "terraformls" "terraform-ls" "jdtls" "jdtls"))

(define (lsp-server-name name) (or (hash-try-get *lsp-names* name) name))
