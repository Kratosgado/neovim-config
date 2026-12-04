;; render.scm: drawing the columns, prompts and help.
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
(require "plugins/mini-files/search.scm")
(require "plugins/mini-files/image.scm")
(require "plugins/mini-files/preview.scm")

(provide icon-for
         draw-dir-column!
         render
         draw-lines-box!
         help-lines)

(define (icon-for line)
  (let ([name (trim-end-matches (trim (hash-ref line 'text)) "/")])
    (if (line-dir? line)
        (cons (glyph-dir-icon name) (glyph-dir-color name))
        (cons (glyph-icon name) (glyph-color name)))))

(define (draw-dir-column! buffer x y w v focused? title)
  (let* ([lines (view-lines v)]
         [n (length lines)]
         [height (clamp n 1 (max-lines))]
         [cursor (view-cursor v)]
         [scroll (let ([s (view-scroll v)])
                   (cond
                     [(< cursor s) cursor]
                     [(>= cursor (+ s height)) (+ (- cursor height) 1)]
                     [else (min s (max 0 (- n height)))]))]
         [modified? (view-modified? v)]
         [border-st (if modified? (style-fg (popup-style) (style->fg (scope "warning"))) (popup-style))]
         [title-st (if focused? (style-with-bold (popup-style)) (scope "ui.text.inactive"))]
         [text-st (scope "ui.text")]
         [dir-st (scope "ui.text.directory")]
         [cursor-st (scope "ui.menu.selected")]
         [selection-st (scope "ui.selection")]
         [vb (and focused? (eq? (unbox *mode*) 'visual) (visual-bounds))])
    (set-view-scroll! v scroll)
    (draw-box! buffer x y (+ w 2) (+ height 2) title title-st border-st)
    (let loop ([i scroll])
      (when (and (< i n) (< i (+ scroll height)))
        (let* ([line (list-ref lines i)]
               [row (+ y 1 (- i scroll))]
               [on-cursor? (= i cursor)]
               [line-bg (cond
                          [(and vb (>= i (car vb)) (<= i (cdr vb))) selection-st]
                          [on-cursor? cursor-st]
                          [else #f])]
               [editing? (and focused? on-cursor? (eq? (unbox *mode*) 'insert))]
               [text (if editing? (unbox *insert-text*) (hash-ref line 'text))]
               [icon (icon-for (if editing? (hash-insert line 'text text) line))]
               [name-st (with-bg (if (line-dir? line) dir-st text-st) line-bg)])
          (when line-bg
            (frame-set-string! buffer (+ x 1) row (make-string w #\space) (with-bg text-st line-bg)))
          (frame-set-string! buffer (+ x 1) row (car icon) (with-bg (glyph-style (cdr icon)) line-bg))
          (frame-set-string! buffer (+ x 3) row (pad text (- w 2)) name-st)
          (let* ([pattern (and focused? (not editing?) (active-pattern))]
                 [at (and pattern (match-index text pattern))])
            (when (and at (< at (- w 2)))
              (frame-set-string! buffer
                                 (+ x 3 at)
                                 row
                                 (fit-right (substring text at (+ at (string-length pattern))) (- w 2 at))
                                 (search-style))))
          (when editing?
            (let* ([col (min (unbox *insert-caret*) (- w 3))]
                   [under (if (< (unbox *insert-caret*) (string-length text))
                              (substring text (unbox *insert-caret*) (+ (unbox *insert-caret*) 1))
                              " ")])
              (frame-set-string! buffer (+ x 3 col) row under (style-with-reversed name-st))))
          (loop (+ i 1)))))))

(define (render _state rect buffer)
  (when (unbox *open?*)
    (sixel-before-render!)
    (set-box! *screen-height* (area-height rect))
    (let* ([cols (area-width rect)]
           [range (visible-depth-range (length (unbox *branch*))
                                       (unbox *depth*)
                                       cols
                                       (unbox *width-focus*)
                                       (unbox *width-nofocus*)
                                       (unbox *width-preview*)
                                       (unbox *preview?*))]
           [y (area-y rect)])
      (let loop ([d (car range)] [x (area-x rect)])
        (when (<= d (cdr range))
          (let* ([p (list-ref (unbox *branch*) d)]
                 [focused? (= d (unbox *depth*))]
                 [w0 (cond
                       [focused? (unbox *width-focus*)]
                       [(and (unbox *preview?*) (= d (+ (unbox *depth*) 1))) (unbox *width-preview*)]
                       [else (unbox *width-nofocus*)])]
                 [w (max 1 (min w0 (- cols (- x (area-x rect)) 2)))]
                 [title (if (= d (car range)) (path-shorten p (home)) (path-basename p))])
            (when (> w 2)
              (if (dir-path? p)
                  (draw-dir-column! buffer x y w (get-view p) focused? title)
                  (draw-file-column! buffer x y w p title)))
            (loop (+ d 1) (+ x w 2)))))
      (case (unbox *mode*)
        [(help) (draw-lines-box! buffer rect help-lines " mini-files help " #f)]
        [(confirm)
         (draw-lines-box! buffer
                          rect
                          (append (actions->lines (unbox *confirm-actions*) (home)) (list "[y]es / [n]o"))
                          " confirm "
                          #t)]
        [(discard)
         (draw-lines-box! buffer
                          rect
                          (list "There are pending file system actions." "" "Close without synchronizing? [y]es / [n]o")
                          " mini-files "
                          #t)]
        [else void])
      (when (eq? (unbox *mode*) 'search)
        (let ([row (- (+ (area-y rect) (area-height rect)) 1)]
              [prompt (string-append (if (unbox *search-forward?*) "/" "?") (unbox *search-input*))])
          (frame-set-string! buffer (area-x rect) row (pad prompt (area-width rect)) (scope "ui.text"))
          (frame-set-string! buffer (+ (area-x rect) (string-length prompt)) row " " (style-with-reversed (scope "ui.text")))))
      (when (unbox *pending*)
        (frame-set-string! buffer
                           (area-x rect)
                           (- (+ (area-y rect) (area-height rect)) 1)
                           (string-append " " (unbox *pending*) " ")
                           (scope "ui.text.focus")))
      (sixel-after-render! (list (area-width rect) (area-height rect))
                           (and (memq (unbox *mode*) '(help confirm discard)) #t)))))

;; A box of plain lines: at the top left (help, like mini.files) or centred (prompts).
(define (draw-lines-box! buffer rect lines title centred?)
  (let* ([w (min (- (area-width rect) 2) (+ 2 (apply max (map string-length (cons title lines)))))]
         [h (min (- (area-height rect) 2) (+ 2 (length lines)))]
         [x (if centred? (+ (area-x rect) (quotient (- (area-width rect) w) 2)) (area-x rect))]
         [y (if centred? (+ (area-y rect) (quotient (- (area-height rect) h) 2)) (area-y rect))]
         [text-st (scope "ui.text")])
    (draw-box! buffer x y w h (trim title) (style-with-bold (popup-style)) (popup-style))
    (let loop ([ls lines] [i 0])
      (when (and (pair? ls) (< i (- h 2)))
        (frame-set-string! buffer (+ x 1) (+ y 1 i) (fit-right (car ls) (- w 2)) text-st)
        (loop (cdr ls) (+ i 1))))))

(define help-lines
  (list "Close            │ q  Esc  jk"
        "Go in            │ l"
        "Go in plus       │ L  Enter (opens a file and closes)"
        "Go out           │ h"
        "Go out plus      │ H"
        "Mark goto        │ '<char>  ('' jumps back)"
        "Mark set         │ m<char>"
        "Reset            │ Backspace"
        "Reveal cwd       │ @"
        "Show help        │ g?"
        "Synchronize      │ ="
        "Trim left        │ <"
        "Trim right       │ >"
        "Toggle dotfiles  │ g."
        "Set cwd          │ gc"
        "Open in split    │ Ctrl-w s / v  (S / V: and close)"
        ""
        "Edit name        │ i  a  I  A  cc  S"
        "New entry        │ o  O  (end with / for a directory)"
        "Delete, yank     │ dd  yy, or V then d / y"
        "Paste            │ p  P  (after dd: move, after yy: copy)"
        "Undo             │ u"
        "Search           │ /  ?  (n / N: next / previous)"
        ""
        "Press any key to close this help"))
