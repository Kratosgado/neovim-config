;; views.scm: directory listings (views) and the branch of columns kept in sync with the cursors.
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

(provide entry->line
         load-view!
         get-view
         view->model
         view-modified?
         any-modified?
         current-line
         line-path
         line-dir?
         focused-dir
         focused-view
         dir-path?
         sync-branch!
         set-cursor!
         move-cursor!
         focus-on-entry!
         set-branch!)

;;; --- views ---------------------------------------------------------------------------

(define (entry->line e)
  (hash 'text (hash-ref e 'name) 'src (hash-ref e 'path) 'dir? (hash-ref e 'dir?)))

(define (load-view! dir)
  (let* ([entries (list-entries dir (unbox *show-hidden?*))]
         [lines (map entry->line entries)]
         [remembered (hash-try-get (unbox *cursor-memory*) dir)]
         [cursor (or (and remembered (index-where (lambda (l) (equal? (hash-ref l 'text) remembered)) lines)) 0)]
         [v (view dir (map (lambda (e) (hash-ref e 'path)) entries) lines cursor 0)])
    (set-box! *views* (hash-insert (unbox *views*) dir v))
    v))

(define (get-view dir)
  (or (hash-try-get (unbox *views*) dir) (load-view! dir)))

(define (view->model v)
  (hash 'dir (view-dir v) 'children (view-children v) 'lines (view-lines v)))

(define (view-modified? v) (lines-modified? (view->model v)))

(define (any-modified?)
  (let loop ([vs (hash-values->list (unbox *views*))])
    (cond
      [(null? vs) #f]
      [(view-modified? (car vs)) #t]
      [else (loop (cdr vs))])))

(define (current-line v)
  (let ([lines (view-lines v)])
    (and (< (view-cursor v) (length lines)) (list-ref lines (view-cursor v)))))

;; Path the line points at: its source, or where a new line would be created.
(define (line-path dir line)
  (or (hash-ref line 'src) (let ([t (trim (hash-ref line 'text))]) (and (not (equal? t "")) (path-join dir t)))))

(define (line-dir? line)
  (if (hash-ref line 'src) (hash-ref line 'dir?) (ends-with? (trim (hash-ref line 'text)) "/")))

(define (focused-dir) (list-ref (unbox *branch*) (unbox *depth*)))
(define (focused-view) (get-view (focused-dir)))

(define (dir-path? p) (and p (path-exists? p) (is-dir? p)))

;;; --- branch ----------------------------------------------------------------------------

;; Keep every column's cursor pointing at the column to its right; past the first mismatch,
;; cut the branch and (from the focused column) add the entry under the cursor as preview.
;; Port of H.explorer_sync_cursor_and_branch.
(define (sync-branch!)
  (let loop ([d 0])
    (when (< d (length (unbox *branch*)))
      (let ([p (list-ref (unbox *branch*) d)])
        (when (dir-path? p)
          (let* ([v (get-view p)]
                 [line (current-line v)]
                 [cursor-path (and line (line-path p line))]
                 [right (and (< (+ d 1) (length (unbox *branch*))) (list-ref (unbox *branch*) (+ d 1)))])
            (unless (and right (equal? cursor-path right))
              (set-box! *branch* (take (unbox *branch*) (+ d 1)))
              (set-box! *depth* (min (unbox *depth*) (- (length (unbox *branch*)) 1)))
              (when (and (unbox *preview?*) (= d (unbox *depth*)) cursor-path)
                (set-box! *branch* (append (unbox *branch*) (list cursor-path)))))
            (loop (+ d 1))))))))

(define (set-cursor! v i)
  (set-view-cursor! v (clamp i 0 (max 0 (- (length (view-lines v)) 1))))
  (sync-branch!))

(define (move-cursor! delta)
  (let ([v (focused-view)])
    (set-cursor! v (+ (view-cursor v) delta))))

(define (focus-on-entry! dir name)
  (let ([v (get-view dir)])
    (when name
      (let ([i (index-where (lambda (l) (equal? (hash-ref l 'text) name)) (view-lines v))])
        (when i (set-view-cursor! v i))))))

(define (set-branch! branch depth)
  (set-box! *branch* branch)
  (set-box! *depth* depth)
  (sync-branch!))
