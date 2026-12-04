;; mini-files: a port of mini.files (nvim-mini/mini.files) to Helix's Steel plugin system.
;;
;; Column view of one branch of directories: each column is a directory, its parent on the
;; left, the entry under the cursor previewed on the right. Edit the listings like text
;; (rename, add, delete, cut/copy and paste lines between columns), then press `=` to see and
;; confirm the file system actions. Press `g?` inside the explorer for the keys.
;;
;; Load it from init.scm:
;;
;;   (require "mini-files/mini-files.scm")         ; installed with forge
;;   (require "plugins/mini-files/mini-files.scm") ; copied into ~/.config/helix/plugins
;;
;; Commands:
;;   :mini-files-open [path]   open at path (default: the current file, focused on it)
;;   :mini-files-open-root     open at the workspace root (like LazyVim.root())
;;   :mini-files-close
;;
;; Options (the defaults match LazyVim's mini.files setup); change them with
;; (mini-files-configure! #:width-focus 30 #:width-nofocus 15 #:width-preview 80 #:preview? #t
;;                        #:show-hidden? #t #:close-chord "q" #:image-backend 'auto)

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
(require "model.scm")
(require "state.scm")
(require "ui.scm")
(require "views.scm")
(require "sync.scm")
(require "session.scm")
(require "navigation.scm")
(require "editing.scm")
(require "search.scm")
(require "image.scm")
(require "preview.scm")
(require "render.scm")
(require "keys.scm")

(provide mini-files-open
         mini-files-open-root
         mini-files-close
         mini-files-configure!)

;;@doc
;; Change mini-files options. All keywords are optional.
(define (mini-files-configure! #:width-focus [width-focus (unbox *width-focus*)]
                               #:width-nofocus [width-nofocus (unbox *width-nofocus*)]
                               #:width-preview [width-preview (unbox *width-preview*)]
                               #:preview? [preview? (unbox *preview?*)]
                               #:show-hidden? [show-hidden? (unbox *show-hidden?*)]
                               #:close-chord [close-chord (unbox *close-chord*)]
                               #:image-backend [image-backend (unbox *image-backend*)])
  (set-box! *width-focus* width-focus)
  (set-box! *width-nofocus* width-nofocus)
  (set-box! *width-preview* width-preview)
  (set-box! *preview?* preview?)
  (set-box! *show-hidden?* show-hidden?)
  (set-box! *close-chord* close-chord)
  ;; 'auto (sixel when the terminal has it), 'sixel or 'blocks
  (set-box! *image-backend* image-backend)
  (set-box! *graphics* 'unknown))

;; Open on `path`. A file opens its directory with the cursor on it. With `use-latest`, the
;; last branch that showed this directory comes back (mini.files' `use_latest`).
(define (open-at! path use-latest)
  (let* ([full (path-normalize path)]
         [file? (and (path-exists? full) (not (is-dir? full)))]
         [dir (if file? (path-parent full) full)]
         [entry (and file? (path-basename full))])
    (cond
      [(not (dir-path? dir)) (complain (string-append "not a directory: " path))]
      [else
       (when (unbox *open?*) (close!))
       (set-box! *views* (hash))
       (set-box! *mode* 'normal)
       (set-box! *pending* #f)
       (set-box! *search-pattern* #f)
       (let ([latest (and use-latest (hash-try-get (unbox *history*) dir))])
         (if (and latest (andmap path-exists? (filter (lambda (p) (not (equal? p ""))) (car latest))))
             (begin
               (set-box! *branch* (car latest))
               (set-box! *depth* (cdr latest)))
             (begin
               (set-box! *branch* (list dir))
               (set-box! *depth* 0))))
       (when entry
         (let ([i (index-where (lambda (p) (equal? p dir)) (unbox *branch*))])
           (if i
               (set-box! *depth* i)
               (begin
                 (set-box! *branch* (list dir))
                 (set-box! *depth* 0))))
         (focus-on-entry! dir entry))
       (sync-branch!)
       (set-box! *anchor* (list (unbox *branch*) (unbox *depth*) dir entry))
       (set-box! *open?* #t)
       (push-component! (new-component! COMPONENT-NAME
                                        (box #f)
                                        render
                                        (hash "handle_event"
                                              handle-event
                                              "cursor"
                                              (lambda (_ _r) #f)
                                              "required_size"
                                              (lambda (_ size) size))))])))

(define (current-buffer-path)
  (let ([p (editor-document->path (editor->doc-id (editor-focus)))])
    (and (string? p) (path-exists? p) p)))

;;@doc
;; Open mini-files. Default: the current file, focused on it (mini.files' `<leader>e`).
(define (mini-files-open . args)
  (open-at! (cond
              [(pair? args) (car args)]
              [(current-buffer-path) => (lambda (p) p)]
              [else (helix.static.get-helix-cwd)])
            #t))

;;@doc
;; Open mini-files at the workspace root (mini.files' `<leader>E`).
(define (mini-files-open-root)
  (open-at! (with-handler (lambda (_) (helix.static.get-helix-cwd)) (helix-find-workspace)) #t))

;;@doc
;; Close mini-files.
(define (mini-files-close)
  (when (unbox *open?*) (request-close!)))
