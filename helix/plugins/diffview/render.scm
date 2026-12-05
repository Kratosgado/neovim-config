;; render.scm: drawing the panel: rows, prompts, the help box.
;; Part of diffview, see diffview.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "model.scm")
(require "state.scm")
(require "ui.scm")
(require "actions.scm")

(provide render
         help-lines
         keep-clip!
         set-clip!)

(define help-lines
  (list "j k      move              gg G   top / bottom"
        "ret l    open the diff     e      open the file"
        "s        stage             u      unstage"
        "S U      stage / unstage all"
        "x        restore (asks)    R      refresh"
        "O T      take ours / theirs of the whole file"
        "h        collapse group    za     toggle group"
        "c        commit staged (asks for a message)"
        "H        history of the file"
        "history: ret what a commit changed, w the file since it"
        "/        filter            esc    clear filter"
        "y Y      copy relative / absolute path"
        "]x [x    next / previous conflict (in the file)"
        "esc      back to the editor   q  close"))

(define (base-style)
  (let ([bg (style->bg (scope "ui.background"))]
        [text (scope "ui.text")])
    (if bg (style-bg text bg) text)))

(define (letter-style base letter group)
  (cond
    [(equal? group 'conflict) (style-with-bold (fg-style base "error" Color/Red))]
    [(equal? letter "A") (fg-style base "diff.plus" Color/Green)]
    [(equal? letter "?") (fg-style base "diff.plus" Color/Green)]
    [(equal? letter "D") (fg-style base "diff.minus" Color/Red)]
    [(equal? letter "R") (fg-style base "diff.delta" Color/Yellow)]
    [else (fg-style base "diff.delta" Color/Blue)]))

(define (group-style base group)
  (cond
    [(equal? group 'conflict) (style-with-bold (fg-style base "error" Color/Red))]
    [(equal? group 'staged) (style-with-bold (fg-style base "diff.plus" Color/Green))]
    [else (style-with-bold (fg-style base "ui.text.focus" Color/Cyan))]))

(define (dir-of path)
  (let ([parts (split-many path "/")])
    (if (< (length parts) 2) "" (string-join (reverse (cdr (reverse parts))) "/"))))

(define (base-of path)
  (let ([parts (split-many path "/")]) (list-ref parts (- (length parts) 1))))

(define (count-group es g) (length (filter (lambda (e) (equal? (hash-ref e 'group) g)) es)))

;; A bottom-row prompt: label, the text and a block cursor at the caret.
(define (draw-prompt! buffer x y w label base cursor-st)
  (let* ([text (unbox *input-text*)]
         [caret (unbox *input-caret*)]
         [avail (- w 2 (string-length label))]
         [shift (max 0 (- (+ caret 1) avail))]
         [shown (substring text shift (string-length text))]
         [at (- caret shift)])
    (frame-set-string! buffer (+ x 1) y (pad label (- w 2)) (style-with-bold (fg-style base "ui.text.focus" Color/Cyan)))
    (frame-set-string! buffer (+ x 1 (string-length label)) y (fit-right shown (max 0 avail)) base)
    (frame-set-string! buffer (+ x 1 (string-length label) at) y
                       (if (< caret (string-length text)) (substring text caret (+ caret 1)) " ")
                       cursor-st)))

(define (hint-text focused? mode)
  (cond
    [(not focused?) "<space>gf focus"]
    [(equal? mode 'history) "ret diff  w since  y hash  q back  ? help"]
    [else "s stage  u unstage  x restore  c commit  ? help"]))

(define (render _state rect buffer)
  (when (unbox *open?*)
    (let* ([w (min (unbox *width*) (- (area-width rect) 10))]
           [h (- (area-height rect) 1)]
           [x (area-x rect)]
           [y (area-y rect)]
           [base (base-style)]
           [dim (fg-style base "ui.text.inactive" Color/Gray)]
           [border (fg-style base "ui.window" Color/Gray)]
           [title (style-with-bold (fg-style base "ui.text.focus" Color/Cyan))]
           [focused? (unbox *focused?*)]
           [mode (unbox *mode*)]
           [history? (equal? mode 'history)]
           [sel (let ([s (style->bg (scope (if focused? "ui.menu.selected" "ui.cursorline.primary")))])
                  (if s (style-bg base s) (style-with-reversed base)))]
           [rows (if history? (unbox *history*) (visible-rows))]
           [n (length rows)]
           [list-top (+ y 2)]
           [list-h (max 1 (- h 3))]
           [cur (max 0 (min (unbox *cursor*) (- n 1)))]
           [scroll (let ([s (unbox *scroll*)])
                     (cond [(< cur s) cur] [(>= cur (+ s list-h)) (+ (- cur list-h) 1)] [else s]))])
      (set-box! *cursor* cur)
      (set-box! *scroll* scroll)
      (set-box! *height* list-h)
      (buffer/clear-with buffer (area x y w h) base)
      (keep-clip! rect w)
      (block/render buffer (area x y w h) (make-block base border "right" "plain"))
      ;; header
      (frame-set-string! buffer (+ x 1) y
                         (fit-right (cond [history? (string-append " History: " (or (unbox *history-path*) ""))]
                                          [else (string-append " Diffview" (if (unbox *branch*) (string-append "  " (unbox *branch*)) ""))])
                                    (- w 2))
                         title)
      (frame-set-string! buffer (+ x 1) (+ y 1)
                         (fit-right (cond
                                      [(unbox *loading?*) " loading…"]
                                      [history? (string-append " " (number->string n) " commits")]
                                      [else (let ([es (unbox *entries*)])
                                              (string-append " " (number->string (count-group es 'conflict)) " conflicts  "
                                                             (number->string (count-group es 'staged)) " staged  "
                                                             (number->string (+ (count-group es 'unstaged) (count-group es 'untracked))) " changed"
                                                             (if (equal? (unbox *filter*) "") "" (string-append "  /" (unbox *filter*)))))])
                                    (- w 2))
                         dim)
      ;; rows
      (cond
        [(and (= n 0) (not (unbox *loading?*)))
         (frame-set-string! buffer (+ x 2) list-top (if history? "No history" "Working tree clean") dim)]
        [else
         (let loop ([i 0])
           (when (and (< i list-h) (< (+ scroll i) n))
             (let* ([idx (+ scroll i)]
                    [row (list-ref rows idx)]
                    [ry (+ list-top i)]
                    [selected? (= idx cur)]
                    [rb (if selected? sel base)]
                    [inner (- w 2)])
               (when selected? (buffer/clear-with buffer (area x ry (- w 1) 1) rb))
               (if history?
                   (draw-commit! buffer (+ x 1) ry inner row rb)
                   (draw-row! buffer (+ x 1) ry inner row rb)))
             (loop (+ i 1))))])
      ;; bottom row: a prompt, the last message or the hint
      (let ([by (+ y h -1)])
        (cond
          [(equal? mode 'filter) (draw-prompt! buffer x by w "/" base (style-with-reversed base))]
          [(equal? mode 'commit) (draw-prompt! buffer x by w "commit: " base (style-with-reversed base))]
          [(unbox *message*)
           (let ([m (unbox *message*)])
             (frame-set-string! buffer (+ x 1) by (fit-right (cdr m) (- w 2))
                                (if (equal? (car m) 'error) (fg-style base "error" Color/Red) (fg-style base "diff.plus" Color/Green))))]
          [else (frame-set-string! buffer (+ x 1) by (fit-right (hint-text focused? mode) (- w 2)) dim)]))
      ;; popups
      (when (equal? mode 'help)
        (let* ([bw (min (- w 2) (+ 4 (apply max (map string-length help-lines))))]
               [bh (+ 2 (length help-lines))]
               [bx (+ x 1)]
               [by (+ y 2)])
          (draw-box! buffer bx by bw bh "keys" title (scope "ui.popup"))
          (let loop ([ls help-lines] [i 0])
            (when (pair? ls)
              (frame-set-string! buffer (+ bx 2) (+ by 1 i) (fit-right (car ls) (- bw 4)) (scope "ui.text"))
              (loop (cdr ls) (+ i 1))))))
      (when (equal? mode 'confirm)
        (let* ([msg (hash-ref (unbox *confirm*) 'message)]
               [bw (- w 2)]
               [lines (wrap-text msg (- bw 4))]
               [bh (+ 4 (length lines))]
               [bx (+ x 1)]
               [by (+ y 3)])
          (draw-box! buffer bx by bw bh "confirm" title (scope "ui.popup"))
          (let loop ([ls lines] [i 0])
            (when (pair? ls)
              (frame-set-string! buffer (+ bx 2) (+ by 1 i) (car ls) (scope "ui.text"))
              (loop (cdr ls) (+ i 1))))
          (frame-set-string! buffer (+ bx 2) (+ by bh -2) "y / ret: yes    n / esc: no" dim))))))

;; Break text into lines of at most `w` characters at spaces.
(define (wrap-text s w)
  (let loop ([words (split-many s " ")] [line ""] [acc '()])
    (cond
      [(null? words) (reverse (if (equal? line "") acc (cons line acc)))]
      [(equal? line "") (loop (cdr words) (car words) acc)]
      [(<= (+ (string-length line) 1 (string-length (car words))) w) (loop (cdr words) (string-append line " " (car words)) acc)]
      [else (loop words "" (cons line acc))])))

(define (draw-row! buffer x y w row rb)
  (let ([dim (fg-style rb "ui.text.inactive" Color/Gray)])
    (if (equal? (hash-ref row 'kind) 'header)
        (let* ([g (hash-ref row 'group)]
               [open? (not (member g (unbox *collapsed*)))]
               [text (string-append (if open? "▾ " "▸ ") (group-title g) " (" (number->string (hash-ref row 'count)) ")")])
          (frame-set-string! buffer x y (fit-right (string-append " " text) w) (group-style rb g)))
        (let* ([e (hash-ref row 'entry)]
               [path (hash-ref e 'path)]
               [name (base-of path)]
               [dir (dir-of path)]
               [rename (if (hash-ref e 'orig) (string-append " ← " (base-of (hash-ref e 'orig))) "")]
               [name-w (string-length (string-append name rename))])
          (frame-set-string! buffer x y " " rb)
          (frame-set-string! buffer (+ x 3) y (hash-ref e 'letter) (letter-style rb (hash-ref e 'letter) (hash-ref e 'group)))
          (frame-set-string! buffer (+ x 5) y (fit-right (string-append name rename) (- w 5)) rb)
          (when (and (not (equal? dir "")) (< (+ 6 name-w) (- w 2)))
            (frame-set-string! buffer (+ x 6 name-w) y (fit-left dir (- w 6 name-w)) dim))))))

(define (draw-commit! buffer x y w commit rb)
  (let* ([dim (fg-style rb "ui.text.inactive" Color/Gray)]
         [short (hash-ref commit 'short)])
    (frame-set-string! buffer (+ x 1) y short (fg-style rb "warning" Color/Yellow))
    (frame-set-string! buffer (+ x 2 (string-length short)) y
                       (fit-right (hash-ref commit 'subject) (- w 2 (string-length short))) rb)))

;;; --- clip ------------------------------------------------------------------------------

(define (set-clip! width)
  (set-box! *clip* width)
  (set-editor-clip-left! width))

;; Docked terminals and other panels set the clip too. When the editor started under the
;; panel, take the room back (the same trick as neotest's panel).
(define (keep-clip! rect w)
  (let ([ed (editor-focused-buffer-area)])
    (when (and ed (> (unbox *clip*) 0) (< (area-x ed) (+ (area-x rect) w)))
      (enqueue-thread-local-callback (lambda () (when (unbox *open?*) (set-clip! (unbox *clip*))))))))
