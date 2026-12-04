;; ui.scm: drawing helpers: text fitting, theme styles, bordered boxes.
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

(provide *screen-height*
         max-lines
         fit-right
         fit-left
         pad
         scope
         bg-of
         with-bg
         popup-style
         frame-block
         draw-box!
         extension)

;;; --- drawing ---------------------------------------------------------------------------------

(define *screen-height* (box 24))
(define (max-lines) (max 1 (- (unbox *screen-height*) 4)))

(define (fit-right s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [else (string-append (substring s 0 (- w 1)) "…")]))

(define (fit-left s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [else (string-append "…" (substring s (- (string-length s) (- w 1)) (string-length s)))]))

(define (pad s w)
  (let ([s (fit-right s w)])
    (string-append s (make-string (max 0 (- w (string-length s))) #\space))))

(define (scope s) (theme-scope-ref s))

(define (bg-of st) (style->bg st))

;; Text style over the popup background, with an optional background from `line-st`.
(define (with-bg st line-st)
  (if line-st
      (let ([b (style->bg line-st)])
        (if b (style-bg st b) st))
      st))

(define (popup-style) (scope "ui.popup"))

(define (frame-block border-st)
  (make-block (popup-style) border-st "all" "plain"))

(define (draw-box! buffer x y w h title title-st border-st)
  (let ([r (area x y w h)])
    (buffer/clear buffer r)
    (block/render buffer r (frame-block border-st))
    (when (and title (> w 4))
      (frame-set-string! buffer (+ x 1) y (fit-left (string-append " " title " ") (- w 2)) title-st))))

(define (extension path)
  (let* ([name (path-basename path)]
         [parts (split-many name ".")])
    (if (or (< (length parts) 2) (equal? (car parts) "")) #f (string-downcase (list-ref parts (- (length parts) 1))))))

;; The code fence language for a file. Helix matches it against language names and their
;; injection regexes, which cover most extensions ("rs", "py", "ts", ...); the table adds the
;; ones they miss.
