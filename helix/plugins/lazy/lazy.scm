;; lazy: load Steel plugins on first use instead of at startup.
;;
;;   (require "plugins/lazy/lazy.scm")
;;   (lazy-require "plugins/mini-diff/mini-diff.scm" mini-diff-toggle mini-diff-next)
;;   ;; optional: top-level forms (strings, one form each) to run once, right after the plugin loads
;;   (lazy-on-load "plugins/mini-diff/mini-diff.scm" "(mini-diff-compare! ...)")
;;
;; Each listed command becomes a stub with the same name. The first call requires the plugin
;; (via eval-string), runs any lazy-on-load code, then forwards the call and its arguments to the
;; real command. Keymaps like (d ":mini-diff-toggle") work unchanged.
;; Only the commands you list are lazy. A plugin that acts without being called (statusline,
;; auto-reload, passive hooks such as diffview's conflict tint) must stay a normal (require ...).
;; lazy-passive is for functions called on every redraw; lazy-load-on-text loads on file content.
;; Stubs get the plugin's ;;@doc text, read from the .scm files next to `path` without running
;; them, so the key menu shows the real docs before and after the plugin loads.
;; Code in lazy-on-load runs in the global scope: add (require "helix/misc.scm") first if it needs
;; set-status! and similar.

(require "helix/misc.scm")
(require "helix/editor.scm")
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin helix/core/text as text.)

(provide lazy-require
         lazy-passive
         lazy-load-on-text
         lazy-on-load
         lazy-loaded?
         lazy-load!
         lazy-status)

(define *loaded* (hash))
(define *after* (hash))

;;@doc
;; Register top-level forms (strings, each evaluated separately) to run right after the plugin at `path` loads
(define (lazy-on-load path . forms)
  (set! *after*
        (hash-insert *after* path (append (let ([c (hash-try-get *after* path)]) (if (list? c) c '())) forms))))

;;@doc
;; Has the plugin at `path` been loaded?
(define (lazy-loaded? path)
  (hash-contains? *loaded* path))

;;@doc
;; Load the plugin at `path` now, if it is not loaded yet. Returns #t when it loaded.
(define (lazy-load! path)
  (if (hash-contains? *loaded* path)
      #f
      (begin
        (set! *loaded* (hash-insert *loaded* path #t))
        (eval-string (string-append "(require \"" path "\")"))
        (for-each eval-string (let ([c (hash-try-get *after* path)]) (if (list? c) c '())))
        #t)))

;;; --- docs --------------------------------------------------------------------------------
;; The key menu reads a command's doc once, when the keymap is built, so stubs need the plugin's
;; docs up front. They are read from the ;;@doc comments in the plugin's directory (the same text
;; Steel's parser would attach) without evaluating anything.

(define (parent-dir p)
  (let loop ([i (- (string-length p) 1)])
    (cond
      [(< i 0) "."]
      [(equal? (string-ref p i) #\/) (substring p 0 i)]
      [else (loop (- i 1))])))

(define (cogs-dir)
  (let ([steel-home (with-handler (lambda (_) #f) (env-var "STEEL_HOME"))])
    (if (and (string? steel-home) (not (equal? steel-home "")))
        (string-append steel-home "/cogs")
        (string-append (env-var "HOME") "/.local/share/steel/cogs"))))

;; Absolute path of a module path as require would find it: next to init.scm, then in the cogs.
(define (resolve-module path)
  (let ([local (string-append (parent-dir (helix.static.get-init-scm-path)) "/" path)]
        [cog (string-append (cogs-dir) "/" path)])
    (cond
      [(is-file? local) local]
      [(is-file? cog) cog]
      [else #f])))

(define (read-file-text file)
  (with-handler (lambda (_) "")
                (let* ([port (open-input-file file)]
                       [text (read-port-to-string port)])
                  (close-port port)
                  text)))

;; "(define (name args" or "(define name" -> "name"
(define (define-name line)
  (let ([rest (cond
                [(starts-with? line "(define (") (substring line 9 (string-length line))]
                [(starts-with? line "(define ") (substring line 8 (string-length line))]
                [else #f])])
    (and rest
         (let loop ([i 0])
           (if (or (= i (string-length rest)) (member (string-ref rest i) (list #\space #\) #\()))
               (substring rest 0 i)
               (loop (+ i 1)))))))

;; Docs of one file as a hash name -> doc.
(define (file-docs file)
  (let loop ([lines (split-many (read-file-text file) "\n")] [doc #f] [acc (hash)])
    (if (null? lines)
        acc
        (let* ([line (trim-end (car lines))]
               [comment? (starts-with? (trim-start line) ";")])
          (cond
            [(and comment? (starts-with? (trim-start-matches (trim-start line) ";") "@doc"))
             (loop (cdr lines) '() acc)]
            [(and comment? (list? doc))
             (let* ([text (trim-start-matches (trim-start line) ";")]
                    [text (if (starts-with? text " ") (substring text 1 (string-length text)) text)])
               (loop (cdr lines) (cons text doc) acc))]
            [(and (list? doc) (define-name line))
             => (lambda (name) (loop (cdr lines) #f (hash-insert acc name (string-join (reverse doc) "\n"))))]
            [(equal? line "") (loop (cdr lines) doc acc)]
            [else (loop (cdr lines) #f acc)])))))

(define *docs* (hash))

;; Docs of every .scm file in the plugin's directory, cached per directory.
(define (plugin-docs path)
  (let ([file (resolve-module path)])
    (if (not file)
        (hash)
        (let ([dir (parent-dir file)])
          (or (hash-try-get *docs* dir)
              (let ([docs (transduce (filter (lambda (f) (and (string? f) (ends-with? f ".scm")))
                                             (map (lambda (f) (if (string? f) f (to-string f))) (read-dir dir)))
                                     (mapping file-docs)
                                     (into-list))])
                (let ([merged (foldl (lambda (h acc) (hash-union acc h)) (hash) docs)])
                  (set! *docs* (hash-insert *docs* dir merged))
                  merged)))))))

(define (register-doc! path name stub)
  (with-handler (lambda (_) void)
                (let ([doc (hash-try-get (plugin-docs path) name)])
                  (when (string? doc)
                    (#%function-ptr-table-add #%function-ptr-table stub doc)))))

(define (forward name args)
  (eval (cons (string->symbol name) args)))

(define-syntax lazy-def
  (syntax-rules ()
    [(_ path name)
     (begin
       (define (name . args)
         (lazy-load! path)
         (forward (symbol->string 'name) args))
       (register-doc! path (symbol->string 'name) name))]))

(define-syntax lazy-require
  (syntax-rules ()
    [(_ path name ...)
     (begin
       (lazy-def path name) ...
       (provide name ...))]))

;; A stub for a function that is called all the time (a statusline segment) and must not load
;; the plugin by itself. Until the plugin has loaded it returns `default`.
(define-syntax lazy-passive
  (syntax-rules ()
    [(_ path name default)
     (begin
       (define (name . args)
         (if (hash-contains? *loaded* path)
             (forward (symbol->string 'name) args)
             default))
       (provide name))]))

;;@doc
;; Load the plugin at `path` once a document that is opened or saved contains `needle`. For
;; plugins that act on file contents (diffview tints merge conflicts) and must not wait for a command.
(define (lazy-load-on-text path needle)
  (define (check doc-id)
    (unless (hash-contains? *loaded* path)
      (enqueue-thread-local-callback-with-delay
       150
       (lambda ()
         (unless (hash-contains? *loaded* path)
           (when (with-handler (lambda (e) (set-error! (to-string e)) #f)
                               (string-contains? (text.rope->string (editor->text doc-id)) needle))
             (lazy-load! path)))))))
  (register-hook 'document-opened check)
  (register-hook 'document-saved check))

;;@doc
;; Show which lazy plugins have loaded
(define (lazy-status)
  (let ([paths (hash-keys->list *loaded*)])
    (set-status! (if (null? paths) "lazy: nothing loaded yet" (string-append "lazy loaded: " (string-join paths ", "))))))
