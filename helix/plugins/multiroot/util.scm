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
