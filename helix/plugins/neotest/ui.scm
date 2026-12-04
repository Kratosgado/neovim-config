;; ui.scm: drawing helpers shared by the summary panel and the output window.
;; Part of neotest, see neotest.scm.

(require "helix/components.scm")
(require "helix/misc.scm")

(provide fit
         pad
         scope
         fg-style
         status-style
         status-icon
         spinner
         draw-box!
         expand-tabs
         key-name)

(define (fit s w)
  (cond
    [(<= w 0) ""]
    [(<= (string-length s) w) s]
    [(= w 1) "…"]
    [else (string-append (substring s 0 (- w 1)) "…")]))

(define (pad s w)
  (let ([s (fit s w)])
    (string-append s (make-string (max 0 (- w (string-length s))) #\space))))

(define (scope s) (theme-scope-ref s))

;; `base` with the foreground of theme scope `name`, or `fallback` (a Color) when the theme has none.
(define (fg-style base name fallback)
  (let ([fg (style->fg (scope name))])
    (style-fg base (or fg fallback))))

(define (status-style base status)
  (cond
    [(equal? status 'pass) (fg-style base "diff.plus" Color/Green)]
    [(equal? status 'fail) (fg-style base "error" Color/Red)]
    [(equal? status 'skip) (fg-style base "warning" Color/Yellow)]
    [(equal? status 'running) (fg-style base "info" Color/Blue)]
    [else (fg-style base "ui.text.inactive" Color/Gray)]))

(define SPINNER (list->vector (list "⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏")))

(define (spinner tick) (vector-ref SPINNER (modulo tick (vector-length SPINNER))))

(define (status-icon status tick)
  (cond
    [(equal? status 'pass) "✔"]
    [(equal? status 'fail) "✘"]
    [(equal? status 'skip) "↓"]
    [(equal? status 'running) (spinner tick)]
    [else "○"]))

;; A bordered box with a title, its inside cleared to `bg-st`.
(define (draw-box! buffer x y w h title bg-st border-st title-st)
  (let ([r (area x y w h)])
    (buffer/clear buffer r)
    (block/render buffer r (make-block bg-st border-st "all" "rounded"))
    (when (and title (> w 4))
      (frame-set-string! buffer (+ x 2) y (fit (string-append " " title " ") (- w 4)) title-st))))

(define (expand-tabs s)
  (let loop ([cs (string->list s)] [w 0] [acc '()])
    (cond
      [(null? cs) (list->string (reverse acc))]
      [(equal? (car cs) #\tab)
       (let ([next (* 4 (+ 1 (quotient w 4)))])
         (loop (cdr cs) next (append (string->list (make-string (- next w) #\space)) acc)))]
      [(< (char->integer (car cs)) 32) (loop (cdr cs) w acc)]
      [else (loop (cdr cs) (+ w 1) (cons (car cs) acc))])))

;; A key as a string: "j", "G", "C-d", "esc", "ret", ...
(define (key-name event)
  (let ([m (key-event-modifier event)]
        [ch (key-event-char event)])
    (cond
      [(key-event-escape? event) "esc"]
      [(key-event-enter? event) "ret"]
      [(key-event-backspace? event) "bs"]
      [(key-event-tab? event) "tab"]
      [(key-event-up? event) "up"]
      [(key-event-down? event) "down"]
      [(key-event-left? event) "left"]
      [(key-event-right? event) "right"]
      [(key-event-page-up? event) "pgup"]
      [(key-event-page-down? event) "pgdn"]
      [(key-event-home? event) "home"]
      [(key-event-end? event) "end"]
      [ch
       (cond
         [(equal? m key-modifier-ctrl) (string-append "C-" (string ch))]
         [(equal? m key-modifier-alt) (string-append "A-" (string ch))]
         [else (string ch)])]
      [else #f])))
