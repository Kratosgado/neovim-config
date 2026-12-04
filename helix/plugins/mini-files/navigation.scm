;; navigation.scm: moving between columns, bookmarks, dotfiles, cwd, opening files.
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

(provide go-in!
         go-out!
         trim-left!
         trim-right!
         reset!
         reveal-cwd!
         goto-dir!
         mark-set!
         mark-goto!
         toggle-hidden!
         set-cwd!
         open-file!
         open-in-split!)

;;; --- navigation ------------------------------------------------------------------------

(define (go-in!)
  (let* ([v (focused-view)]
         [line (current-line v)])
    (cond
      [(not line) #f]
      [(not (hash-ref line 'src)) (say "synchronize (=) before going into a new entry") #f]
      [(hash-ref line 'dir?)
       (let ([p (hash-ref line 'src)])
         (unless (and (< (+ (unbox *depth*) 1) (length (unbox *branch*))) (equal? (list-ref (unbox *branch*) (+ (unbox *depth*) 1)) p))
           (set-box! *branch* (append (take (unbox *branch*) (+ (unbox *depth*) 1)) (list p))))
         (set-box! *depth* (+ (unbox *depth*) 1))
         (sync-branch!)
         #t)]
      [else (open-file! (hash-ref line 'src) 'current) 'file])))

(define (go-out!)
  (if (= (unbox *depth*) 0)
      (let* ([dir (focused-dir)]
             [parent (path-parent dir)])
        (when parent
          (set-box! *branch* (cons parent (unbox *branch*)))
          (focus-on-entry! parent (path-basename dir))
          (sync-branch!)))
      (begin
        (set-box! *depth* (- (unbox *depth*) 1))
        (sync-branch!))))

(define (trim-left!)
  (set-box! *branch* (list-tail (unbox *branch*) (unbox *depth*)))
  (set-box! *depth* 0))

(define (trim-right!)
  (set-box! *branch* (take (unbox *branch*) (+ (unbox *depth*) 1)))
  (sync-branch!))

(define (reset!)
  (when (unbox *anchor*)
    (set-box! *branch* (list-ref (unbox *anchor*) 0))
    (set-box! *depth* (list-ref (unbox *anchor*) 1))
    (focus-on-entry! (list-ref (unbox *anchor*) 2) (list-ref (unbox *anchor*) 3))
    (sync-branch!)))

;; Add parents on the left until the cwd is in the branch (when the branch is inside it).
(define (reveal-cwd!)
  (let ([cwd (path-normalize (helix.static.get-helix-cwd))])
    (when (path-under? (car (unbox *branch*)) cwd)
      (let loop ()
        (unless (equal? (car (unbox *branch*)) cwd)
          (let* ([first (car (unbox *branch*))]
                 [parent (path-parent first)])
            (when parent
              (focus-on-entry! parent (path-basename first))
              (set-box! *branch* (cons parent (unbox *branch*)))
              (set-box! *depth* (+ (unbox *depth*) 1))
              (loop)))))
      (sync-branch!))))

(define (goto-dir! dir)
  (let ([i (index-where (lambda (p) (equal? p dir)) (unbox *branch*))])
    (if i
        (set-box! *depth* i)
        (begin
          (set-box! *branch* (list dir))
          (set-box! *depth* 0)))
    (sync-branch!)))

(define (mark-set! ch)
  (set-box! *marks* (hash-insert (unbox *marks*) ch (focused-dir)))
  (say (string-append "bookmark '" ch "' set to " (path-shorten (focused-dir) (home)))))

(define (mark-goto! ch)
  (let ([target (hash-try-get (unbox *marks*) ch)])
    (cond
      [(not target) (complain (string-append "no bookmark '" ch "'"))]
      [(not (dir-path? target)) (complain (string-append "bookmark '" ch "' is not a directory anymore"))]
      [else
       (set-box! *marks* (hash-insert (unbox *marks*) "'" (focused-dir)))
       (goto-dir! target)])))

(define (toggle-hidden!)
  (set-box! *show-hidden?* (not (unbox *show-hidden?*)))
  ;; Re-read every listing without pending edits; edited ones keep their text.
  (for-each (lambda (v)
              (unless (view-modified? v)
                (remember-cursor! v)
                (load-view! (view-dir v))))
            (hash-values->list (unbox *views*)))
  (sync-branch!)
  (say (if (unbox *show-hidden?*) "showing dotfiles" "hiding dotfiles")))

(define (set-cwd!)
  (let ([dir (focused-dir)])
    (with-handler (lambda (_) (complain (string-append "cannot cd to " dir)))
                  (helix.change-current-directory dir)
                  (say (string-append "cwd: " (path-shorten dir (home)))))))

;;; --- opening files -----------------------------------------------------------------------

;; `how` is 'current, 'vsplit or 'hsplit.
(define (open-file! path how)
  (with-handler (lambda (e) (complain (string-append "cannot open " path)))
                (case how
                  [(vsplit) (helix.vsplit path)]
                  [(hsplit) (helix.hsplit path)]
                  [else (helix.open path)])))

(define (open-in-split! how close?)
  (let ([line (current-line (focused-view))])
    (when (and line (hash-ref line 'src) (not (hash-ref line 'dir?)))
      (open-file! (hash-ref line 'src) how)
      (when close? (request-close!)))))
