;; model.scm: the parts of mini-files that don't need Helix, so they can be tested with the
;; `steel` CLI (see tests/run.sh): paths, directory listing, the column layout, and turning
;; edited directory listings into file system actions.
;;
;; The action logic is a port of mini.files (H.buffer_compute_fs_diff,
;; H.explorer_compute_fs_actions, H.adjust_after_move, H.fs_actions_to_lines).

(provide path-join
         path-parent
         path-basename
         path-normalize
         path-shorten
         path-under?
         path-replace-prefix
         list-entries
         visible-depth-range
         compute-fs-actions
         adjust-after-move
         actions->lines
         line-text-for-src
         lines-modified?)

;;; --- paths ---------------------------------------------------------------------

;; Collapse repeated slashes and drop a trailing one (except for "/").
(define (path-normalize p)
  (let* ([parts (filter (lambda (s) (not (equal? s ""))) (split-many p "/"))]
         [joined (string-join parts "/")])
    (if (starts-with? p "/") (string-append "/" joined) joined)))

(define (path-join dir name)
  (path-normalize (string-append dir "/" name)))

(define (path-parent p)
  (let ([n (path-normalize p)])
    (if (equal? n "/")
        #f
        (let ([parent (parent-name n)])
          (if (equal? parent "") "/" parent)))))

(define (path-basename p)
  (let ([n (path-normalize p)])
    (if (equal? n "/") "/" (file-name n))))

;; "~" for $HOME, like mini.files' H.fs_shorten_path.
(define (path-shorten p home)
  (cond
    [(not home) p]
    [(equal? p home) "~"]
    [(starts-with? p (string-append home "/")) (string-append "~" (substring p (string-length home) (string-length p)))]
    [else p]))

;; #t when `p` is `dir` or inside it.
(define (path-under? p dir)
  (or (equal? p dir) (starts-with? p (string-append dir "/"))))

;; `p` with the leading `from` swapped for `to` (`p` unchanged when not under `from`).
(define (path-replace-prefix p from to)
  (cond
    [(equal? p from) to]
    [(starts-with? p (string-append from "/")) (string-append to (substring p (string-length from) (string-length p)))]
    [else p]))

;;; --- directory listing ---------------------------------------------------------

;; Entries of `dir` as (hash 'name 'path 'dir?), directories first, then by name ignoring
;; case (H.compare_fs_entries). Dotfiles are dropped unless `show-hidden?`.
(define (list-entries dir show-hidden?)
  (let* ([paths (with-handler (lambda (_) '()) (read-dir dir))]
         [entries (map (lambda (p)
                         (hash 'name (file-name p) 'path (path-normalize p) 'dir? (is-dir? p)))
                       paths)]
         [shown (if show-hidden?
                    entries
                    (filter (lambda (e) (not (starts-with? (hash-ref e 'name) "."))) entries))])
    (sort shown entry<?)))

(define (entry<? a b)
  (let ([da (hash-ref a 'dir?)]
        [db (hash-ref b 'dir?)])
    (cond
      [(and da (not db)) #t]
      [(and db (not da)) #f]
      [else (string<? (string-downcase (hash-ref a 'name)) (string-downcase (hash-ref b 'name)))])))

;;; --- layout ----------------------------------------------------------------------

;; Which branch depths (0-based, inclusive) fit on screen: the focused one as centred as
;; possible, then as many as fit (H.compute_visible_depth_range). Widths exclude borders.
(define (visible-depth-range branch-len depth-focus columns width-focus width-nofocus width-preview preview?)
  (let* ([wf (+ width-focus 2)]
         [wn (+ width-nofocus 2)]
         [has-preview (and preview? (< depth-focus (- branch-len 1)))]
         [wp (if has-preview (+ width-preview 2) wn)]
         [max-number (cond
                       [(> (+ wf wp wn) columns) (if (<= (+ wf wp) columns) 2 1)]
                       [else (+ 2 (quotient (- columns wf wp) wn))])]
         [n-panes (min branch-len (max 1 max-number))]
         [to0 (min (- branch-len 1) (exact (floor (+ depth-focus (* 0.5 n-panes)))))]
         [from (max 0 (- to0 (- n-panes 1)))]
         [to (+ from (- n-panes 1))])
    (cons from to)))

;;; --- file system actions ---------------------------------------------------------

;; A view is (hash 'dir path 'children (list src ...) 'lines (list line ...)), where
;; 'children are the entries listed when the view was loaded and a line is
;; (hash 'text name 'src path-or-#f). `dir?` is a path -> bool predicate.

;; The text a fresh line shows for `src`: the base name, directories without a slash.
(define (line-text-for-src src) (path-basename src))

(define (line-target dir text)
  (string-append (path-join dir text) (if (ends-with? text "/") "/" "")))

;; Directories are listed without a trailing slash, so typing one after an existing
;; directory's name changes nothing.
(define (clean-text line dir?)
  (let ([text (trim (hash-ref line 'text))]
        [src (hash-ref line 'src)])
    (if (and src (dir? src)) (trim-end-matches text "/") text)))

(define (lines-modified? view)
  (let ([lines (hash-ref view 'lines)]
        [children (hash-ref view 'children)])
    (not (and (= (length lines) (length children))
              (let loop ([ls lines] [cs children])
                (cond
                  [(null? ls) #t]
                  [(and (equal? (hash-ref (car ls) 'src) (car cs))
                        (equal? (hash-ref (car ls) 'text) (line-text-for-src (car cs))))
                   (loop (cdr ls) (cdr cs))]
                  [else #f]))))))

;; Diffs for one view: (hash 'from src-or-#f 'to target-or-#f 'dir dir).
(define (view-diffs view dir?)
  (if (not (lines-modified? view))
      '()
      (let* ([dir (hash-ref view 'dir)]
             [present '()]
             [diffs
              (let loop ([ls (hash-ref view 'lines)] [acc '()])
                (if (null? ls)
                    (reverse acc)
                    (let* ([line (car ls)]
                           [src (hash-ref line 'src)]
                           [text (clean-text line dir?)])
                      (cond
                        [(equal? text "") (loop (cdr ls) acc)]
                        [(and src (equal? (line-target dir text) src))
                         (set! present (cons src present))
                         (loop (cdr ls) acc)]
                        [else (loop (cdr ls) (cons (hash 'from src 'to (line-target dir text) 'dir dir) acc))]))))]
             [missing (filter (lambda (c) (not (member c present))) (hash-ref view 'children))])
        (append diffs (map (lambda (c) (hash 'from c 'to #f 'dir dir)) missing)))))

(define (action kind diff)
  (hash 'action kind 'from (hash-ref diff 'from) 'to (hash-ref diff 'to) 'dir (hash-ref diff 'dir)))

;; Ordered actions for all views, or '() when nothing changed. A source that disappears from
;; its directory and shows up elsewhere is a move (a rename within the same directory); one
;; that shows up elsewhere but stays is a copy. Deletes are permanent, as in mini.files'
;; default `permanent_delete = true`.
(define (compute-fs-actions views dir?)
  (let* ([diffs (apply append (map (lambda (v) (view-diffs v dir?)) views))]
         [creates (map (lambda (d) (action 'create d)) (filter (lambda (d) (not (hash-ref d 'from))) diffs))]
         [deleted (map (lambda (d) (hash-ref d 'from)) (filter (lambda (d) (not (hash-ref d 'to))) diffs))]
         [raw-copy (filter (lambda (d) (and (hash-ref d 'from) (hash-ref d 'to))) diffs)]
         [delete-set deleted]
         [renames '()]
         [moves '()]
         [copies '()])
    (for-each
     (lambda (d)
       (let ([from (hash-ref d 'from)]
             [to (hash-ref d 'to)])
         (cond
           [(not (member from delete-set)) (set! copies (cons (action 'copy d) copies))]
           ;; "file" -> "file/": delete the file, create a directory.
           [(and (equal? to (string-append from "/")) (not (dir? from)))
            (set! creates (append creates (list (hash 'action 'create 'from #f 'to to 'dir (hash-ref d 'dir)))))]
           [else
            (set! delete-set (filter (lambda (p) (not (equal? p from))) delete-set))
            (if (equal? (path-parent from) (path-parent to))
                (set! renames (cons (action 'rename d) renames))
                (set! moves (cons (action 'move d) moves)))])))
     raw-copy)
    (let* ([deletes (map (lambda (p) (hash 'action 'delete 'from p 'to #f 'dir (path-parent p)))
                         (unique delete-set))]
           [others (append (reverse moves) (reverse renames) (reverse copies) creates)]
           [affected? (lambda (a)
                        (let ([from (or (hash-ref a 'from) "")]
                              [to (hash-ref a 'to)])
                          (let loop ([ds deletes])
                            (cond
                              [(null? ds) #f]
                              [else
                               (let* ([del (hash-ref (car ds) 'from)]
                                      [del-dir (string-append del "/")])
                                 (if (or (equal? del from)
                                         (starts-with? from del-dir)
                                         (and (starts-with? to del-dir) (not (equal? to del-dir))))
                                     #t
                                     (loop (cdr ds))))]))))])
      (append (filter affected? others) deletes (filter (lambda (a) (not (affected? a))) others)))))

(define (unique xs)
  (let loop ([xs xs] [acc '()])
    (cond
      [(null? xs) (reverse acc)]
      [(member (car xs) acc) (loop (cdr xs) acc)]
      [else (loop (cdr xs) (cons (car xs) acc))])))

;; After `from` moved to `to`, point later actions at the new location (H.adjust_after_move).
(define (adjust-after-move from to actions)
  (map (lambda (a)
         (let ([af (hash-ref a 'from)]
               [at (hash-ref a 'to)])
           (hash-insert (hash-insert a 'from (and af (path-replace-prefix af from to)))
                        'to
                        (and at (if (equal? at from) at (path-replace-prefix at from to))))))
       actions))

;; Confirmation text, grouped by directory (H.fs_actions_to_lines).
(define (actions->lines actions home)
  (let* ([group-dir (lambda (a)
                      (if (eq? (hash-ref a 'action) 'create) (hash-ref a 'dir) (path-parent (hash-ref a 'from))))]
         [dirs (unique (map group-dir actions))])
    (append
     (list "CONFIRM FILE SYSTEM ACTIONS" "")
     (apply append
            (map (lambda (dir)
                   (let ([rel (lambda (p)
                                (if (starts-with? p (string-append dir "/"))
                                    (trim-end-matches (substring p (+ (string-length dir) 1) (string-length p)) "/")
                                    (path-shorten (trim-end-matches p "/") home)))])
                     (append
                      (list (path-shorten dir home))
                      (map (lambda (a)
                             (let ([from (hash-ref a 'from)]
                                   [to (hash-ref a 'to)])
                               (string-append
                                "  "
                                (case (hash-ref a 'action)
                                  [(create)
                                   (string-append "CREATE │ " (rel to) (if (ends-with? to "/") " (directory)" " (file)"))]
                                  [(delete) (string-append "DELETE │ " (rel from) " (permanently)")]
                                  [(copy) (string-append "COPY   │ " (rel from) " => " (rel to))]
                                  [(move) (string-append "MOVE   │ " (rel from) " => " (rel to))]
                                  [else (string-append "RENAME │ " (rel from) " => " (rel to))]))))
                           (filter (lambda (a) (equal? (group-dir a) dir)) actions))
                      (list ""))))
                 dirs)))))
