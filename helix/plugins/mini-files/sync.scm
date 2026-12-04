;; sync.scm: turning edits into file system actions (`=`), running them, reloading listings.
;; Part of mini-files, see mini-files.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin steel/time)
(require "glyph/glyph.scm")
(require (only-in "ui-utils.hx/line-edit.scm"
                  line-insert
                  line-delete-back
                  line-delete-forward
                  line-delete-word-back
                  line-move-char
                  line-boundary))
(require "plugins/mini-files/model.scm")
(require "plugins/mini-files/state.scm")
(require "plugins/mini-files/ui.scm")
(require "plugins/mini-files/views.scm")

(provide remember-cursor!
         reload-all!
         synchronize!
         run!
         ensure-parent!
         exists-warning
         do-action!
         apply-actions!
         confirm-actions!)

;;; --- synchronize -----------------------------------------------------------------------

(define (remember-cursor! v)
  (let ([line (current-line v)])
    (when line
      (set-box! *cursor-memory* (hash-insert (unbox *cursor-memory*) (view-dir v) (trim-end-matches (trim (hash-ref line 'text)) "/"))))))

;; Throw away every listing and read them again, keeping cursors on the same names.
(define (reload-all!)
  (for-each remember-cursor! (hash-values->list (unbox *views*)))
  (set-box! *views* (hash))
  (set-box! *preview-cache* (hash))
  (set-box! *highlight-cache* (hash))
  (set-box! *image-cache* (hash))
  (set-box! *undo* '())
  (let ([kept (let loop ([bs (unbox *branch*)] [acc '()])
                (cond
                  [(null? bs) (reverse acc)]
                  [(and (null? acc) (not (dir-path? (car bs)))) (reverse acc)]
                  [(path-exists? (car bs)) (loop (cdr bs) (cons (car bs) acc))]
                  [else (reverse acc)]))])
    (set-box! *branch* (if (null? kept) (list (path-normalize (helix.static.get-helix-cwd))) kept))
    (set-box! *depth* (min (unbox *depth*) (- (length (unbox *branch*)) 1)))
    ;; The focused column must be a directory.
    (let loop ()
      (when (and (> (unbox *depth*) 0) (not (dir-path? (list-ref (unbox *branch*) (unbox *depth*)))))
        (set-box! *depth* (- (unbox *depth*) 1))
        (loop)))
    (sync-branch!)))

(define (synchronize!)
  (let ([actions (compute-fs-actions (map view->model (hash-values->list (unbox *views*))) dir-path?)])
    (if (null? actions)
        (reload-all!)
        (begin
          (set-box! *confirm-actions* actions)
          (set-box! *mode* 'confirm)))))

;; Run `program` with `args`, output discarded. #t on exit code 0.
(define (run! program args)
  (with-handler (lambda (_) #f)
                (let* ([c (command "sh" (append (list "-c" "exec \"$@\" >/dev/null 2>&1 </dev/null" "sh" program) args))]
                       [r (wait (Ok->value (spawn-process c)))])
                  (and (Ok? r) (equal? (Ok->value r) 0)))))

(define (ensure-parent! p)
  (let ([parent (path-parent p)])
    (when (and parent (not (path-exists? parent)))
      (create-directory! parent))))

(define (exists-warning p what)
  (complain (string-append "can't " what ": " (path-shorten p (home)) " already exists"))
  #f)

;; One action; #t when it worked. Like mini.files, nothing is ever overwritten.
(define (do-action! a)
  (let* ([kind (hash-ref a 'action)]
         [from (hash-ref a 'from)]
         [to-raw (hash-ref a 'to)]
         [to (and to-raw (path-normalize to-raw))])
    (with-handler
     (lambda (e)
       (complain (string-append (symbol->string kind) " failed: " (path-shorten (or to from) (home))))
       #f)
     (case kind
       [(create)
        (cond
          [(path-exists? to) (exists-warning to "create")]
          [else
           (ensure-parent! to)
           (if (ends-with? to-raw "/")
               (create-directory! to)
               (call-with-output-file to (lambda (_) #t)))
           #t])]
       [(copy)
        (cond
          [(path-exists? to) (exists-warning to "copy")]
          [else
           (ensure-parent! to)
           (run! "cp" (list "-R" "--" from to))])]
       [(move rename)
        (cond
          [(path-exists? to) (exists-warning to "move or rename")]
          [else
           (ensure-parent! to)
           (run! "mv" (list "--" from to))])]
       [(delete)
        (let ([h (home)])
          (if (or (equal? from "/") (and h (equal? from h)) (< (length (split-many from "/")) 3))
              (begin
                (complain (string-append "refusing to delete " from))
                #f)
              (run! "rm" (list "-rf" "--" from))))]
       [else #f]))))

(define (apply-actions! actions)
  (let loop ([as actions] [done 0])
    (if (null? as)
        done
        (let* ([a (car as)]
               [ok (do-action! a)]
               [kind (hash-ref a 'action)]
               [rest (if (and ok (memq kind '(move rename)))
                         (let ([from (hash-ref a 'from)]
                               [to (path-normalize (hash-ref a 'to))])
                           ;; Columns and bookmarks follow moved directories.
                           (set-box! *branch* (map (lambda (p) (path-replace-prefix p from to)) (unbox *branch*)))
                           (adjust-after-move from to (cdr as)))
                         (cdr as))])
          (loop rest (if ok (+ done 1) done))))))

(define (confirm-actions!)
  (let* ([actions (unbox *confirm-actions*)]
         [done (apply-actions! actions)])
    (set-box! *confirm-actions* '())
    (set-box! *mode* 'normal)
    (reload-all!)
    (say (string-append (number->string done) " of " (number->string (length actions)) " actions applied"))))
