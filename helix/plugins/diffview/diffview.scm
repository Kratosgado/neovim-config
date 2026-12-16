;; diffview: a port of diffview.nvim (sindrets/diffview.nvim, see lua/plugins/git.lua) to Helix's
;; Steel plugin system.
;;
;; A file panel docked on the left lists the changed files (conflicts, staged, changes,
;; untracked) with their git status. Enter opens the diff of the file against the index (or of
;; the index against HEAD for staged files), shown by mini-diff's overlay. A conflicted file opens
;; as ours | result | theirs splits; its conflicts are tinted and resolved per region with
;; ours / theirs / both / none; stage the file once it is clean. Each file's history lists its commits: Enter shows what a commit changed, w
;; what changed in the working file since it.
;;
;; The panel draws its own prompts and reads its own keys (ui.scm, keys.scm and render.scm
;; follow mini-files), so every key can be changed in keys.scm.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/diffview/diffview.scm")
;;
;; Commands: :diffview-open, :diffview-close, :diffview-toggle-files, :diffview-focus-files,
;; :diffview-history, :diffview-refresh, :diffview-conflict-ours, -theirs, -both, -none, -base,
;; -next, -prev, :diffview-stage-file, :diffview-unstage-file, :diffview-restore-file
;;
;; Options (all optional), with the defaults:
;;
;;   (diffview-configure! #:width 40
;;                        #:ours-bg '(31 61 43) #:theirs-bg '(31 50 80)   ; conflict tints
;;                        #:base-bg '(61 52 31) #:marker-bg '(74 36 48))

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "model.scm")
(require "state.scm")
(require "git.scm")
(require "actions.scm")
(require "render.scm")
(require "keys.scm")
(require "conflicts.scm")

(provide diffview-open
         diffview-close
         diffview-toggle-files
         diffview-focus-files
         diffview-history
         diffview-refresh
         diffview-conflict-ours
         diffview-conflict-theirs
         diffview-conflict-both
         diffview-conflict-none
         diffview-conflict-base
         diffview-conflict-next
         diffview-conflict-prev
         diffview-stage-file
         diffview-unstage-file
         diffview-restore-file
         diffview-configure!)

;;@doc
;; Change diffview options. All keywords are optional. Colors are (r g b) lists.
(define (diffview-configure! #:width [width (unbox *width*)]
                             #:ours-bg [ours '(31 61 43)]
                             #:theirs-bg [theirs '(31 50 80)]
                             #:base-bg [base '(61 52 31)]
                             #:marker-bg [marker '(74 36 48)])
  (set-box! *width* width)
  (conflicts-configure! #:ours-bg ours #:theirs-bg theirs #:base-bg base #:marker-bg marker))

;;; --- open / close ----------------------------------------------------------------------

(define (panel-open!)
  (unless (unbox *open?*)
    (set-box! *open?* #t)
    (ensure-polling!)
    (set-box! *mode* 'files)
    (set-clip! (unbox *width*))
    (push-component! (new-component! COMPONENT-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event" handle-event
                                           "cursor" (lambda (_ _r) #f)
                                           "required_size" (lambda (_ size) size)))))
  (set-box! *focused?* #t))

(define (panel-close!)
  (when (unbox *open?*)
    (set-box! *open?* #f)
    (set-box! *focused?* #f)
    (set-box! *mode* 'files)
    (pop-last-component-by-name! COMPONENT-NAME)
    (set-clip! 0)))

(set-box! *on-close* panel-close!)

;; While the panel is open, read the status every 2 s so conflicts made outside Helix (git merge,
;; rebase or stash pop in a terminal) show up, and saving a file refreshes it at once. A poll is
;; skipped while a louder refresh is still running, so it never supersedes one that has a callback.
(define POLL-MS 2000)
(define *polling?* #f)

(define (poll!)
  (if (unbox *open?*)
      (begin
        (unless (unbox *loading?*) (refresh-quiet!))
        (enqueue-thread-local-callback-with-delay POLL-MS poll!))
      (set! *polling?* #f)))

(define (ensure-polling!)
  (unless *polling?*
    (set! *polling?* #t)
    (enqueue-thread-local-callback-with-delay POLL-MS poll!)))

(register-hook 'document-saved (lambda (_doc) (when (and (unbox *open?*) (not (unbox *loading?*))) (refresh-quiet!))))

;; Put the cursor on the first conflicted file, when there is one.
(define (reveal-conflict!)
  (when (pair? (filter (lambda (e) (equal? (hash-ref e 'group) 'conflict)) (unbox *entries*)))
    (set-box! *cursor* 1)))

;;@doc
;; Open the diffview file panel and focus it
(define (diffview-open)
  (panel-open!)
  (set-box! *cursor* 0)
  (refresh! reveal-conflict!)
  void)

;;@doc
;; Close the diffview file panel
(define (diffview-close)
  (merge-close!)
  (panel-close!)
  void)

;;@doc
;; Toggle the diffview file panel: open it, focus it, or close it when focused
(define (diffview-toggle-files)
  (cond
    [(not (unbox *open?*)) (diffview-open)]
    [(not (unbox *focused?*)) (set-box! *focused?* #t)]
    [else (panel-close!)])
  void)

;;@doc
;; Focus the diffview file panel, opening it when needed
(define (diffview-focus-files)
  (if (unbox *open?*) (set-box! *focused?* #t) (diffview-open))
  void)

;;@doc
;; Read the git status again
(define (diffview-refresh)
  (when (unbox *open?*) (refresh! #f))
  void)

;;; --- history ---------------------------------------------------------------------------

(define (relative-to root path)
  (if (and root (> (string-length path) (+ 1 (string-length root))) (equal? (substring path 0 (string-length root)) root))
      (substring path (+ 1 (string-length root)) (string-length path))
      path))

;;@doc
;; Show the commits that touched the current file
(define (diffview-history)
  (let ([path (focused-path)])
    (if (not path)
        (set-error! "diffview: this buffer has no file")
        (begin
          (panel-open!)
          (set-box! *root* #f)
          (refresh! (lambda () (open-history! (relative-to (unbox *root*) path))))))
    void))

;;; --- conflicts -------------------------------------------------------------------------

;;@doc
;; Resolve the conflict under the cursor with our side (HEAD)
(define (diffview-conflict-ours) (conflict-resolve! 'ours))

;;@doc
;; Resolve the conflict under the cursor with their side
(define (diffview-conflict-theirs) (conflict-resolve! 'theirs))

;;@doc
;; Resolve the conflict under the cursor with both sides, ours first
(define (diffview-conflict-both) (conflict-resolve! 'both))

;;@doc
;; Resolve the conflict under the cursor by deleting both sides
(define (diffview-conflict-none) (conflict-resolve! 'none))

;;@doc
;; Resolve the conflict under the cursor with the common ancestor (diff3 style)
(define (diffview-conflict-base) (conflict-resolve! 'base))

;;@doc
;; Jump to the next conflict
(define (diffview-conflict-next) (conflict-jump! 1))

;;@doc
;; Jump to the previous conflict
(define (diffview-conflict-prev) (conflict-jump! -1))

;;; --- the current file ------------------------------------------------------------------

;; Run git on the current file, say `done` or git's first error line, then refresh the panel.
(define (file-git! path args done)
  (git-async (file-parent path) args #t
             (lambda (res)
               (if (car res)
                   (message! 'info done)
                   (message! 'error (string-append "diffview: " (trim (cdr res)))))
               (when (unbox *open?*) (refresh! #f)))))

;;@doc
;; Stage the current file (marks a resolved conflict as resolved)
(define (diffview-stage-file)
  (let ([path (focused-path)])
    (cond
      [(not path) (set-error! "diffview: this buffer has no file")]
      [(> (count-conflicts (read-file path)) 0) (set-error! "diffview: the file still has conflict markers")]
      [else
       (when (equal? path (merge-file)) (merge-close!))
       (file-git! path (list "add" "--" path) "staged the file")])
    void))

;;@doc
;; Unstage the current file
(define (diffview-unstage-file)
  (let ([path (focused-path)])
    (if path
        (file-git! path (list "reset" "-q" "--" path) "unstaged the file")
        (set-error! "diffview: this buffer has no file"))
    void))

;;@doc
;; Discard the unstaged changes of the current file, after asking in the panel
(define (diffview-restore-file)
  (let ([path (focused-path)])
    (if (not path)
        (set-error! "diffview: this buffer has no file")
        (begin
          (panel-open!)
          (ask! (string-append "Discard the changes of " (file-base path) "?")
                (lambda ()
                  (git-async (file-parent path) (list "checkout" "--" path) #t
                             (lambda (res)
                               (if (car res)
                                   (begin (message! 'info "restored the file") (helix.reload))
                                   (message! 'error (string-append "diffview: " (trim (cdr res)))))
                               (refresh! #f)))))))
    void))
