;; state.scm: options and session state, shared by every file as boxes, plus small list helpers.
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

(provide *width-focus*
         *width-nofocus*
         *width-preview*
         *preview?*
         *show-hidden?*
         *close-chord*
         *chord-ms*
         COMPONENT-NAME
         *open?*
         *views*
         *branch*
         *depth*
         *anchor*
         *mode*
         *pending*
         *register*
         *undo*
         *insert-text*
         *insert-caret*
         *visual-start*
         *confirm-actions*
         *chord-at*
         *chord-cursor*
         *marks*
         *history*
         *cursor-memory*
         *preview-cache*
         *highlight-cache*
         *image-cache*
         *search-pattern*
         *search-input*
         *search-forward?*
         *search-origin*
         home
         say
         complain
         list-set
         list-insert
         list-remove-range
         slice
         index-where
         clamp
         andmap
         view
         view?
         view-dir
         view-children
         view-lines
         view-cursor
         view-scroll
         set-view-dir!
         set-view-children!
         set-view-lines!
         set-view-cursor!
         set-view-scroll!)

;;; --- options -----------------------------------------------------------------------

(define *width-focus* (box 30))
(define *width-nofocus* (box 15))
(define *width-preview* (box 80))
(define *preview?* (box #t))
;; LazyVim's mini-files extra starts with dotfiles shown; g. toggles them.
(define *show-hidden?* (box #t))
;; Two normal-mode keys pressed within *chord-ms* close the explorer (mappings.close = "jk").
(define *close-chord* (box "q"))
(define *chord-ms* (box 300))

(define COMPONENT-NAME "mini-files")

;;; --- state -------------------------------------------------------------------------

;; One directory listing. `lines` are (hash 'text name 'src path-or-#f 'dir? bool); `children`
;; are the source paths listed when it was loaded, used to detect deletions.
(struct view (dir children lines cursor scroll) #:mutable)

(define *open?* (box #f))
(define *views* (box (hash))) ; dir -> view, for the current session
(define *branch* (box '())) ; directories from left to right; the last one may be a previewed file
(define *depth* (box 0)) ; index of the focused column in *branch*
(define *anchor* (box #f)) ; (branch depth dir cursor-name) at open, for reset
(define *mode* (box 'normal)) ; normal | insert | visual | search | confirm | discard | help
(define *pending* (box #f)) ; first key of a two-key mapping
(define *register* (box '())) ; lines from the last dd / yy
(define *undo* (box '())) ; (dir lines cursor) snapshots
(define *insert-text* (box ""))
(define *insert-caret* (box 0))
(define *visual-start* (box 0))
(define *confirm-actions* (box '()))
(define *chord-at* (box #f)) ; when the first chord key was pressed
(define *chord-cursor* (box 0)) ; cursor before it moved
(define *marks* (box (hash)))
(define *history* (box (hash))) ; dir -> (branch . depth), mini.files' use_latest
(define *cursor-memory* (box (hash))) ; dir -> entry name the cursor was on
(define *preview-cache* (box (hash))) ; path -> text lines
(define *highlight-cache* (box (hash))) ; (path . width) -> markdown component
(define *image-cache* (box (hash))) ; (path width height) -> 'loading | 'failed | rows of pixel pairs
;; Search in the focused column: `/` forward, `?` backward, n / N to repeat.
(define *search-pattern* (box #f)) ; last confirmed pattern, highlighted while the explorer is open
(define *search-input* (box ""))
(define *search-forward?* (box #t))
(define *search-origin* (box 0))

(define (home) (with-handler (lambda (_) #f) (env-var "HOME")))
(define (say msg) (set-status! (string-append "mini-files: " msg)))
(define (complain msg) (set-error! (string-append "mini-files: " msg)))

;;; --- small list helpers --------------------------------------------------------------

(define (list-set lst i v)
  (let loop ([l lst] [n 0] [acc '()])
    (cond
      [(null? l) (reverse acc)]
      [(= n i) (loop (cdr l) (+ n 1) (cons v acc))]
      [else (loop (cdr l) (+ n 1) (cons (car l) acc))])))

(define (list-insert lst i items)
  (append (take lst (min i (length lst))) items (list-tail lst (min i (length lst)))))

(define (list-remove-range lst from to)
  (append (take lst from) (list-tail lst (min (length lst) (+ to 1)))))

(define (slice lst from to)
  (take (list-tail lst from) (+ (- to from) 1)))

(define (index-where pred lst)
  (let loop ([l lst] [i 0])
    (cond
      [(null? l) #f]
      [(pred (car l)) i]
      [else (loop (cdr l) (+ i 1))])))

(define (clamp v lo hi) (max lo (min v hi)))

(define (andmap pred lst)
  (or (null? lst) (and (pred (car lst)) (andmap pred (cdr lst)))))
