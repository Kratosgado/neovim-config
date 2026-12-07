;; render.scm: drawing the panel: the tree, prompts, the help box. The panel is docked on the
;; right (set-editor-clip-right!).
;; Part of cloudflare, see cloudflare.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require-builtin steel/time)
(require "model.scm")
(require "state.scm")
(require "ui.scm")
(require "actions.scm")

(provide render
         help-lines
         keep-clip!
         set-clip!
         desired-width)

(define help-lines
  (list "j k      move              gg G   top / bottom"
        "ret l    open / expand     h      collapse / parent"
        "tab      toggle node       { }    previous / next section"
        "r        refresh           /      filter    esc clear"
        "d        the item's JSON   w      dashboard"
        "y Y      copy name / URL, record content or id"
        ""
        "API tokens"
        "a        create (name, then permissions; value to clipboard)"
        "R        roll (new value to clipboard, asks)"
        "e        enable / disable (asks)   x  delete (asks)"
        ""
        "Workers: Production, Previews base and each Preview (branch); Pages: Production / Preview"
        "a        add a variable or secret (under Variables / Secrets)"
        "e ret    change a setting, variable or secret (secrets masked)"
        "x        remove a variable or secret (asks)"
        "         a Worker's wrangler environments are listed under it"
        "         each has its variables, secrets and Build (commands, build variables)"
        "         Pages changes apply from the next deployment"
        ""
        "KV"
        "v ret    copy a key's value (never shown)"
        "x        delete a key (asks)"
        ""
        "p        accounts          ret u  make the account active"
        ""
        "esc      back to the editor   q  close"))

;; Non-empty parts joined by two spaces.
(define (join-words parts) (string-join (filter (lambda (s) (not (equal? s ""))) parts) "  "))

(define (base-style)
  (let ([bg (style->bg (scope "ui.background"))]
        [text (scope "ui.text")])
    (if bg (style-bg text bg) text)))

;; The color of a status face.
(define (face-style base face)
  (cond
    [(equal? face 'success) (fg-style base "diff.plus" Color/Green)]
    [(equal? face 'failure) (style-with-bold (fg-style base "error" Color/Red))]
    [(equal? face 'running) (style-with-bold (fg-style base "warning" Color/Yellow))]
    [(equal? face 'queued) (fg-style base "hint" Color/Cyan)]
    [(equal? face 'warning) (fg-style base "warning" Color/Yellow)]
    [(member face '(cancelled skipped)) (fg-style base "ui.text.inactive" Color/Gray)]
    [else (fg-style base "ui.text.inactive" Color/Gray)]))

;; A bottom-row prompt: label, the text (masked for secrets) and a block cursor at the caret.
(define (draw-prompt! buffer x y w label secret? base cursor-st)
  (let* ([raw (unbox *input-text*)]
         [text (if secret? (make-string (string-length raw) #\•) raw)]
         [caret (unbox *input-caret*)]
         [label (fit-right label (max 8 (- w 14)))]
         [avail (- w 2 (string-length label))]
         [shift (max 0 (- (+ caret 1) avail))]
         [shown (substring text shift (string-length text))]
         [at (- caret shift)])
    (frame-set-string! buffer (+ x 1) y (pad label (- w 2)) (style-with-bold (fg-style base "ui.text.focus" Color/Cyan)))
    (frame-set-string! buffer (+ x 1 (string-length label)) y (fit-right shown (max 0 avail)) base)
    (frame-set-string! buffer (+ x 1 (string-length label) at) y
                       (if (< caret (string-length text)) (substring text caret (+ caret 1)) " ")
                       cursor-st)))

(define (hint-text focused? mode row)
  (cond
    [(not focused?) "<space>oc focus"]
    [(not row) "r refresh  ? help"]
    [else
     (let ([sec (row-section row)]
           [kind (hash-ref row 'kind)])
       (cond
         [(and (equal? kind 'section) (equal? sec "tokens")) "ret expand  a new token  w dashboard  ? help"]
         [(equal? kind 'section) "ret expand  w dashboard  r refresh  / filter  ? help"]
         [(equal? kind 'empty) "r refresh  ? help"]
         [(equal? sec "tokens") "ret policies  a new  R roll  e on/off  x delete  ? help"]
         [(equal? kind 'service) "ret environments  w dashboard  ? help"]
         [(and (equal? kind 'env) (equal? sec "workers")) "ret expand  d JSON  w dashboard  ? help"]
         [(and (equal? kind 'setting) (equal? sec "tset")) "e change  y copy value  ? help"]
         [(and (equal? kind 'group) (equal? sec "tvars")) "a add variable  ? help"]
         [(and (equal? kind 'group) (equal? sec "tsecrets")) "a add secret  ? help"]
         [(equal? sec "tvars") "e edit  x remove  a add  y name  Y value  ? help"]
         [(equal? sec "tsecrets") "e new value  x remove  a add  y name  ? help"]
         [(equal? sec "tbindings") "read-only  d JSON  w dashboard  ? help"]
         [(equal? sec "workers") "ret config  d settings JSON  w dashboard  ? help"]
         [(equal? sec "pages") "ret config  d JSON  w dashboard  Y copy URL  ? help"]
         [(equal? sec "kv-keys") "v copy value  x delete  y copy key  ? help"]
         [(equal? sec "dns") "y copy name  Y copy content  d JSON  ? help"]
         [(equal? sec "accounts") "ret use  d JSON  w dashboard  ? help"]
         [(member sec '("kv" "zones")) "ret expand  d JSON  w dashboard  y Y copy  ? help"]
         [else "d JSON  w dashboard  y Y copy  ? help"]))]))

;; Break text into lines of at most `w` characters at spaces.
(define (wrap-text s w)
  (let loop ([words (split-many s " ")] [line ""] [acc '()])
    (cond
      [(null? words) (reverse (if (equal? line "") acc (cons line acc)))]
      [(equal? line "") (loop (cdr words) (car words) acc)]
      [(<= (+ (string-length line) 1 (string-length (car words))) w) (loop (cdr words) (string-append line " " (car words)) acc)]
      [else (loop words "" (cons line acc))])))

(define (draw-lines! buffer x y lines st)
  (let loop ([ls lines] [i 0])
    (when (pair? ls)
      (frame-set-string! buffer x (+ y i) (car ls) st)
      (loop (cdr ls) (+ i 1)))))

(define (draw-row! buffer x y w row rb)
  (let* ([dim (fg-style rb "ui.text.inactive" Color/Gray)]
         [kind (hash-ref row 'kind)]
         [indent (* 2 (hash-ref row 'depth))]
         [open (hash-ref row 'open)]
         [marker (cond [(equal? open 'leaf) "  "] [open "▾ "] [else "▸ "])]
         [label (hash-ref row 'label)]
         [detail (hash-ref row 'detail)]
         [col (+ 1 indent)])
    (cond
      [(equal? kind 'section)
       (frame-set-string! buffer (+ x col) y marker (style-with-bold (fg-style rb "ui.text.focus" Color/Cyan)))
       (frame-set-string! buffer (+ x col 2) y (fit-right label (- w col 2)) (style-with-bold (fg-style rb "ui.text.focus" Color/Cyan)))
       (frame-set-string! buffer (+ x col 3 (string-length label)) y (fit-right detail (max 0 (- w col 3 (string-length label)))) dim)]
      [(member kind '(group search))
       (let ([st (fg-style rb "ui.text.focus" Color/Cyan)])
         (frame-set-string! buffer (+ x col 2) y (fit-right label (- w col 2)) st)
         (frame-set-string! buffer (+ x col 3 (string-length label)) y (fit-right detail (max 0 (- w col 3 (string-length label)))) dim))]
      [(equal? kind 'empty)
       (frame-set-string! buffer (+ x col 2) y (fit-right label (- w col 2))
                          (if (member (hash-ref row 'face) '(failure warning)) (face-style rb (hash-ref row 'face)) dim))]
      [else
       (let* ([icon (hash-ref row 'icon)]
              [icon-w (if (equal? icon "") 0 2)]
              [text-x (+ col 2 icon-w)]
              [room (- w text-x)]
              ;; the detail sits at the right edge when it fits, else after the label
              [detail-w (min (string-length detail) (max 0 (quotient room 2)))]
              [label-w (max 1 (- room detail-w (if (> detail-w 0) 1 0)))])
         (frame-set-string! buffer (+ x col) y marker rb)
         (unless (equal? icon "")
           (frame-set-string! buffer (+ x col 2) y icon (face-style rb (hash-ref row 'face))))
         (frame-set-string! buffer (+ x text-x) y (fit-right label label-w)
                            (if (equal? (hash-ref row 'face) 'skipped) dim rb))
         (when (> detail-w 0)
           (frame-set-string! buffer (+ x w (- detail-w)) y (fit-right detail detail-w) dim)))])))

;;; --- the panel -------------------------------------------------------------------------

(define (desired-width total)
  (let ([w (inexact->exact (floor (* total (unbox *width-fraction*))))])
    (max 36 (min w (- total 30)))))

(define (render _state rect buffer)
  (when (unbox *open?*)
    (let* ([total (area-width rect)]
           [w (let ([c (unbox *clip*)]) (if (> c 0) (min c (- total 10)) (desired-width total)))]
           [h (- (area-height rect) 1)]
           [x (+ (area-x rect) (- total w))]
           [y (area-y rect)]
           [base (base-style)]
           [dim (fg-style base "ui.text.inactive" Color/Gray)]
           [border (fg-style base "ui.window" Color/Gray)]
           [title (style-with-bold (fg-style base "ui.text.focus" Color/Cyan))]
           [focused? (unbox *focused?*)]
           [mode (unbox *mode*)]
           [fatal (unbox *fatal*)]
           [sel (let ([s (style->bg (scope (if focused? "ui.menu.selected" "ui.cursorline.primary")))])
                  (if s (style-bg base s) (style-with-reversed base)))]
           [rows (if fatal '() (visible-rows))]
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
      (block/render buffer (area x y w h) (make-block base border "left" "plain"))
      ;; header
      (frame-set-string! buffer (+ x 2) y
                         (fit-right (string-append " Cloudflare" (let ([a (unbox *account*)]) (if a (string-append "  " (hash-ref a 'name)) ""))) (- w 3))
                         title)
      (frame-set-string! buffer (+ x 2) (+ y 1)
                         (fit-right (cond
                                      [fatal " unavailable"]
                                      [(> (unbox *loading*) 0) " loading…"]
                                      [else (string-append " " (join-words (list (token-summary (unbox *token*) (current-second))
                                                                                 (summary (unbox *data*))
                                                                                 (if (equal? (unbox *filter*) "") "" (string-append "/" (unbox *filter*))))))])
                                    (- w 3))
                         dim)
      ;; rows
      (cond
        [fatal
         (let* ([lines (wrap-text (cdr fatal) (- w 5))]
                [hint (cond [(equal? (car fatal) 'no-token) "export CLOUDFLARE_API_TOKEN=... or save it in the token file"]
                            [(equal? (car fatal) 'auth) "Make a token: dash.cloudflare.com/profile/api-tokens"]
                            [(equal? (car fatal) 'no-curl) "Install curl"]
                            [else "r: try again"])])
           (draw-lines! buffer (+ x 3) list-top lines (face-style base 'failure))
           (frame-set-string! buffer (+ x 3) (+ list-top (length lines) 1) hint title)
           (frame-set-string! buffer (+ x 3) (+ list-top (length lines) 2) "r retry   q close" dim))]
        [else
         (let loop ([i 0])
           (when (and (< i list-h) (< (+ scroll i) n))
             (let* ([idx (+ scroll i)]
                    [row (list-ref rows idx)]
                    [ry (+ list-top i)]
                    [selected? (= idx cur)]
                    [rb (if selected? sel base)])
               (when selected? (buffer/clear-with buffer (area (+ x 1) ry (- w 1) 1) rb))
               (draw-row! buffer (+ x 1) ry (- w 2) row rb))
             (loop (+ i 1))))])
      ;; bottom row: the filter prompt, the last message or the hint
      (let ([by (+ y h -1)])
        (cond
          [(equal? mode 'filter) (draw-prompt! buffer x by w "/" #f base (style-with-reversed base))]
          [(and (equal? mode 'input) (unbox *input-spec*))
           (draw-prompt! buffer x by w (hash-ref (unbox *input-spec*) 'label) (hash-ref (unbox *input-spec*) 'secret?) base (style-with-reversed base))]
          [(unbox *message*)
           (let ([m (unbox *message*)])
             (frame-set-string! buffer (+ x 2) by (fit-right (cdr m) (- w 3))
                                (if (equal? (car m) 'error) (face-style base 'failure) (face-style base 'success))))]
          [else (frame-set-string! buffer (+ x 2) by (fit-right (hint-text focused? mode (and (pair? rows) (list-ref rows cur))) (- w 3)) dim)]))
      ;; popups
      (when (equal? mode 'help)
        (let* ([bw (min (- w 2) (+ 4 (apply max (map string-length help-lines))))]
               [bh (+ 2 (length help-lines))]
               [bx (+ x 1)]
               [by (+ y 2)])
          (draw-box! buffer bx by bw bh "keys" title (scope "ui.popup"))
          (draw-lines! buffer (+ bx 2) (+ by 1) (map (lambda (l) (fit-right l (- bw 4))) help-lines) (scope "ui.text"))))
      (when (equal? mode 'confirm)
        (let* ([msg (hash-ref (unbox *confirm*) 'message)]
               [bw (- w 2)]
               [lines (wrap-text msg (- bw 4))]
               [bh (+ 4 (length lines))]
               [bx (+ x 1)]
               [by (+ y 3)])
          (draw-box! buffer bx by bw bh "confirm" title (scope "ui.popup"))
          (draw-lines! buffer (+ bx 2) (+ by 1) lines (scope "ui.text"))
          (frame-set-string! buffer (+ bx 2) (+ by bh -2) "y / ret: yes    n / esc: no" dim))))))

;;; --- clip ------------------------------------------------------------------------------

(define (set-clip! width)
  (set-box! *clip* width)
  (set-editor-clip-right! width))

;; The width follows the screen (a fraction of it), and when the editor started under the panel
;; (another dock changed the clip) the room is taken back, like neotest's panel.
(define (keep-clip! rect w)
  (let ([ed (editor-focused-buffer-area)]
        [want (desired-width (area-width rect))]
        [left (+ (area-x rect) (- (area-width rect) w))])
    (cond
      [(and (> (unbox *clip*) 0) (not (= want (unbox *clip*))))
       (enqueue-thread-local-callback (lambda () (when (unbox *open?*) (set-clip! want))))]
      [(and ed (> (unbox *clip*) 0) (> (+ (area-x ed) (area-width ed)) left))
       (enqueue-thread-local-callback (lambda () (when (unbox *open?*) (set-clip! (unbox *clip*)))))])))
