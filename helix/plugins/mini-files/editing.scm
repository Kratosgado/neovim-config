;; editing.scm: editing listings: insert mode, dd / yy / p, visual lines, undo.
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
(require "plugins/mini-files/sync.scm")
(require "plugins/mini-files/session.scm")
(require "plugins/mini-files/navigation.scm")

(provide snapshot!
         undo!
         start-insert!
         change-line!
         open-line!
         commit-insert!
         yank-range!
         delete-range!
         paste!
         visual-bounds
         insert-string!
         apply-edit!)

;;; --- editing -----------------------------------------------------------------------------

(define (snapshot! v)
  (set-box! *undo* (cons (list (view-dir v) (view-lines v) (view-cursor v)) (unbox *undo*))))

(define (undo!)
  (if (null? (unbox *undo*))
      (say "already at oldest change")
      (let* ([s (car (unbox *undo*))]
             [v (get-view (list-ref s 0))])
        (set-box! *undo* (cdr (unbox *undo*)))
        (set-view-lines! v (list-ref s 1))
        (set-cursor! v (list-ref s 2)))))

(define (start-insert! caret-fn)
  (let ([line (current-line (focused-view))])
    (when line
      (set-box! *insert-text* (hash-ref line 'text))
      (set-box! *insert-caret* (caret-fn (unbox *insert-text*)))
      (set-box! *mode* 'insert))))

(define (change-line!)
  (when (current-line (focused-view))
    (set-box! *insert-text* "")
    (set-box! *insert-caret* 0)
    (set-box! *mode* 'insert)))

(define (open-line! below?)
  (let* ([v (focused-view)]
         [at (if (or (null? (view-lines v)) (not below?)) (view-cursor v) (+ (view-cursor v) 1))])
    (snapshot! v)
    (set-view-lines! v (list-insert (view-lines v) at (list (hash 'text "" 'src #f 'dir? #f))))
    (set-cursor! v at)
    (set-box! *insert-text* "")
    (set-box! *insert-caret* 0)
    (set-box! *mode* 'insert)))

;; Write the insert text into the line. A new line left blank is dropped.
(define (commit-insert!)
  (let* ([v (focused-view)]
         [line (current-line v)])
    (set-box! *mode* 'normal)
    (when line
      (cond
        [(and (not (hash-ref line 'src)) (equal? (trim (unbox *insert-text*)) ""))
         (set-view-lines! v (list-remove-range (view-lines v) (view-cursor v) (view-cursor v)))
         (set-cursor! v (view-cursor v))]
        [(not (equal? (unbox *insert-text*) (hash-ref line 'text)))
         ;; open-line! already took a snapshot for new lines
         (when (hash-ref line 'src) (snapshot! v))
         (set-view-lines! v (list-set (view-lines v) (view-cursor v) (hash-insert line 'text (unbox *insert-text*))))
         (sync-branch!)]
        [else void]))))

(define (yank-range! from to)
  (let ([v (focused-view)])
    (unless (null? (view-lines v))
      (set-box! *register* (slice (view-lines v) from to))
      (say (string-append "yanked " (number->string (length (unbox *register*))) " entr" (if (= 1 (length (unbox *register*))) "y" "ies"))))))

(define (delete-range! from to)
  (let ([v (focused-view)])
    (unless (null? (view-lines v))
      (snapshot! v)
      (set-box! *register* (slice (view-lines v) from to))
      (set-view-lines! v (list-remove-range (view-lines v) from to))
      (set-cursor! v from))))

(define (paste! below?)
  (if (null? (unbox *register*))
      (say "nothing to paste (dd or yy first)")
      (let* ([v (focused-view)]
             [at (if (or (null? (view-lines v)) (not below?)) (view-cursor v) (+ (view-cursor v) 1))])
        (snapshot! v)
        (set-view-lines! v (list-insert (view-lines v) at (unbox *register*)))
        (set-cursor! v at))))

(define (visual-bounds)
  (let ([c (view-cursor (focused-view))])
    (cons (min c (unbox *visual-start*)) (max c (unbox *visual-start*)))))

(define (insert-string! s)
  (set-box! *insert-text*
        (string-append (substring (unbox *insert-text*) 0 (unbox *insert-caret*))
                       s
                       (substring (unbox *insert-text*) (unbox *insert-caret*) (string-length (unbox *insert-text*)))))
  (set-box! *insert-caret* (+ (unbox *insert-caret*) (string-length s))))

(define (apply-edit! result)
  (set-box! *insert-text* (car result))
  (set-box! *insert-caret* (cdr result)))
