;; search.scm: `/` and `?` search in the focused column, n / N.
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
(require "plugins/mini-files/editing.scm")

(provide match-index
         find-match
         start-search!
         search-preview!
         search-key!
         search-next!
         active-pattern)

;;; --- search ------------------------------------------------------------------------------

;; Smart case, like LazyVim's ignorecase + smartcase: case-insensitive unless the pattern has
;; an uppercase letter. Returns the match position in `text`, or #f.
(define (match-index text pattern)
  (if (equal? pattern "")
      #f
      (let* ([fold? (equal? pattern (string-downcase pattern))]
             [t (if fold? (string-downcase text) text)]
             [n (string-length pattern)]
             [last (- (string-length t) n)])
        (let loop ([i 0])
          (cond
            [(> i last) #f]
            [(equal? (substring t i (+ i n)) pattern) i]
            [else (loop (+ i 1))])))))

;; Next line after `from` (wrapping, like 'wrapscan') whose name matches `pattern`.
(define (find-match v from forward? pattern)
  (let* ([lines (view-lines v)]
         [n (length lines)])
    (let loop ([k 1])
      (if (> k n)
          #f
          (let ([i (modulo (if forward? (+ from k) (- from k)) n)])
            (if (match-index (hash-ref (list-ref lines i) 'text) pattern) i (loop (+ k 1))))))))

(define (start-search! forward?)
  (set-box! *search-forward?* forward?)
  (set-box! *search-input* "")
  (set-box! *search-origin* (view-cursor (focused-view)))
  (set-box! *mode* 'search))

;; Move to the first match from where the search started, as you type ('incsearch').
(define (search-preview!)
  (let* ([v (focused-view)]
         [i (find-match v (unbox *search-origin*) (unbox *search-forward?*) (unbox *search-input*))])
    (set-cursor! v (or i (unbox *search-origin*)))))

(define (search-key! k)
  (cond
    [(equal? k "esc")
     (set-cursor! (focused-view) (unbox *search-origin*))
     (set-box! *mode* 'normal)]
    [(equal? k "ret")
     (set-box! *mode* 'normal)
     (if (equal? (unbox *search-input*) "")
         (search-next! (unbox *search-forward?*)) ; empty pattern repeats the last one, as in vim
         (begin
           (set-box! *search-pattern* (unbox *search-input*))
           (unless (find-match (focused-view) (unbox *search-origin*) (unbox *search-forward?*) (unbox *search-input*))
             (complain (string-append "pattern not found: " (unbox *search-input*))))))]
    [(equal? k "bs")
     (if (equal? (unbox *search-input*) "")
         (begin
           (set-cursor! (focused-view) (unbox *search-origin*))
           (set-box! *mode* 'normal))
         (begin
           (set-box! *search-input* (substring (unbox *search-input*) 0 (- (string-length (unbox *search-input*)) 1)))
           (search-preview!)))]
    [(member k '("C-u" "C-w"))
     (set-box! *search-input* "")
     (search-preview!)]
    [(= (string-length k) 1)
     (set-box! *search-input* (string-append (unbox *search-input*) k))
     (search-preview!)]
    [else void]))

(define (search-next! forward?)
  (cond
    [(not (unbox *search-pattern*)) (complain "no previous search (/ or ?)")]
    [else
     (let* ([v (focused-view)]
            [i (find-match v (view-cursor v) forward? (unbox *search-pattern*))])
       (if i (set-cursor! v i) (complain (string-append "pattern not found: " (unbox *search-pattern*)))))]))

(define (active-pattern)
  (cond
    [(eq? (unbox *mode*) 'search) (and (not (equal? (unbox *search-input*) "")) (unbox *search-input*))]
    [else (unbox *search-pattern*)]))
