;; ui.scm: drawing helpers: text fitting, theme styles, bordered boxes. The same helpers as
;; mini-files' ui.scm (fit-right, fit-left, pad, scope, popup-style, frame-block, draw-box!).
;; Part of cloudflare, see cloudflare.scm.

(require "helix/components.scm")
(require "helix/misc.scm")

(provide fit-right
         fit-left
         pad
         scope
         fg-style
         popup-style
         frame-block
         draw-box!)

(define (fit-right s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [(= w 1) "…"]
    [else (string-append (substring s 0 (- w 1)) "…")]))

(define (fit-left s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [(= w 1) "…"]
    [else (string-append "…" (substring s (- (string-length s) (- w 1)) (string-length s)))]))

(define (pad s w)
  (let ([s (fit-right s w)])
    (string-append s (make-string (max 0 (- w (string-length s))) #\space))))

(define (scope s) (theme-scope-ref s))

;; `base` with the foreground of theme scope `name`, or `fallback` when the theme has none.
(define (fg-style base name fallback)
  (let ([fg (style->fg (scope name))])
    (style-fg base (or fg fallback))))

(define (popup-style) (scope "ui.popup"))

(define (frame-block border-st)
  (make-block (popup-style) border-st "all" "plain"))

(define (draw-box! buffer x y w h title title-st border-st)
  (let ([r (area x y w h)])
    (buffer/clear buffer r)
    (block/render buffer r (frame-block border-st))
    (when (and title (> w 4))
      (frame-set-string! buffer (+ x 1) y (fit-left (string-append " " title " ") (- w 2)) title-st))))
