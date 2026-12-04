;; summary.scm: the coverage summary window, a table of files like `cargo llvm-cov` prints. Each
;; file expands into its uncovered and partly covered line ranges, which you can jump to.
;; Part of coverage, see coverage.scm. Press ? inside it for the keys.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "ansi.scm")

(provide show-summary!
         show-log!
         percent-text)

(define COMPONENT-NAME "coverage-summary")

;; The window's state, or #f when closed. Keys:
;;   'title 'rows 'total 'partial? 'on-open 'on-rerun 'on-toggle
;;   'cursor 'scroll 'height 'sort 'reverse? 'filter 'filtering? 'expanded 'help? 'pending-g?
;;   'log (vector of lines, for the log view) 'sources (path -> vector of source lines)
(define *view* (box #f))

;;; --- text ------------------------------------------------------------------------------

(define (fit s w)
  (cond [(<= w 0) ""] [(<= (string-length s) w) s] [(= w 1) "…"] [else (string-append "…" (substring s (- (string-length s) (- w 1)) (string-length s)))]))

(define (fit-right s w)
  (cond [(<= w 0) ""] [(<= (string-length s) w) s] [(= w 1) "…"] [else (string-append (substring s 0 (- w 1)) "…")]))

(define (pad s w) (let ([s (fit s w)]) (string-append s (make-string (max 0 (- w (string-length s))) #\space))))
(define (pad-right s w) (let ([s (fit-right s w)]) (string-append s (make-string (max 0 (- w (string-length s))) #\space))))
(define (pad-left s w) (let ([s (fit-right s w)]) (string-append (make-string (max 0 (- w (string-length s))) #\space) s)))

;; covered / total as "68.6%"
(define (percent-text covered total)
  (if (= total 0)
      "-"
      (let ([tenths (exact (round (/ (* 1000.0 covered) total)))])
        (string-append (number->string (quotient tenths 10)) "." (number->string (remainder tenths 10)) "%"))))

(define (ratio row) (if (= (hash-ref row 'total) 0) 1.0 (/ (* 1.0 (hash-ref row 'covered)) (hash-ref row 'total))))

(define (expand-tabs s)
  (list->string (filter (lambda (c) (>= (char->integer c) 32))
                        (string->list (list->string (apply append (map (lambda (c) (if (equal? c #\tab) (list #\space #\space #\space #\space) (list c))) (string->list s))))))))

;;; --- styles ----------------------------------------------------------------------------

(define (scope s) (theme-scope-ref s))

(define (fg base name fallback)
  (let ([c (style->fg (scope name))]) (style-fg base (or c fallback))))

(define (popup-base)
  (let ([bg (style->bg (scope "ui.popup"))] [text (scope "ui.text")])
    (if bg (style-bg text bg) text)))

(define (ratio-style base r)
  (cond
    [(>= r 0.8) (fg base "diff.plus" Color/Green)]
    [(>= r 0.5) (fg base "warning" Color/Yellow)]
    [else (fg base "error" Color/Red)]))

(define (attrs->style base a)
  (let* ([color (lambda (c) (if (equal? (car c) 'idx) (Color/Indexed (cadr c)) (Color/rgb (cadr c) (caddr c) (list-ref c 3))))]
         [st (if (hash-ref a 'fg) (style-fg base (color (hash-ref a 'fg))) base)]
         [st (if (hash-ref a 'bg) (style-bg st (color (hash-ref a 'bg))) st)]
         [st (if (hash-ref a 'bold) (style-with-bold st) st)]
         [st (if (hash-ref a 'dim) (style-with-dim st) st)])
    st))

;;; --- rows ------------------------------------------------------------------------------

(define SORTS '(cover missed lines name))

(define (sort-less key)
  (cond
    [(equal? key 'name) (lambda (a b) (string<? (hash-ref a 'name) (hash-ref b 'name)))]
    [(equal? key 'missed) (lambda (a b) (> (hash-ref a 'missed) (hash-ref b 'missed)))]
    [(equal? key 'lines) (lambda (a b) (> (hash-ref a 'total) (hash-ref b 'total)))]
    [else (lambda (a b) (< (ratio a) (ratio b)))]))

(define (contains-ci? s sub) (string-contains? (string-downcase s) (string-downcase sub)))

(define (sorted-files v)
  (let* ([f (hash-ref v 'filter)]
         [rows (if (equal? f "") (hash-ref v 'rows) (filter (lambda (r) (contains-ci? (hash-ref r 'name) f)) (hash-ref v 'rows)))]
         [rows (sort rows (sort-less (hash-ref v 'sort)))])
    (if (hash-ref v 'reverse?) (reverse rows) rows)))

;; What is on screen, top to bottom: (hash 'kind 'file 'row r) and (hash 'kind 'range 'row r 'range (status from to)).
(define (display-rows v)
  (apply append
         (map (lambda (r)
                (cons (hash 'kind 'file 'row r)
                      (if (hash-contains? (hash-ref v 'expanded) (hash-ref r 'name))
                          (map (lambda (rg) (hash 'kind 'range 'row r 'range rg)) (hash-ref r 'ranges))
                          '())))
              (sorted-files v))))

(define (source-line v path line)
  (let* ([sources (hash-ref v 'sources)]
         [lines (or (hash-try-get sources path)
                    (let ([ls (with-handler (lambda (_) (vector))
                                            (let* ([p (open-input-file path)] [t (read-port-to-string p)])
                                              (list->vector (split-many t "\n"))))])
                      (set-box! *view* (hash-insert (unbox *view*) 'sources (hash-insert sources path ls)))
                      ls))])
    (if (and (>= line 1) (<= line (vector-length lines))) (trim (expand-tabs (vector-ref lines (- line 1)))) "")))

;;; --- drawing ---------------------------------------------------------------------------

(define (bar r width)
  (let ([full (exact (round (* r width)))])
    (string-append (make-string full #\█) (make-string (- width full) #\░))))

(define help-lines
  (list "j k  C-d C-u  gg G    move"
        "J K                   next / previous file with misses"
        "Enter                 open the file at its first miss, or jump to the range"
        "v  x                  open in a vertical / horizontal split"
        "l h  Tab              expand / collapse a file's missed ranges"
        "e E                   expand all / collapse all"
        "s  S                  next sort key / reverse the order"
        "1 2 3 4               sort by cover / missed / lines / name"
        "/                     filter by path (Enter keeps it, Esc clears it)"
        "t                     toggle the tint in the editor"
        "r                     run coverage again"
        "q  Esc                close"))

(define (render-table buffer v x y w h)
  (let* ([base (popup-base)]
         [dim (fg base "ui.text.inactive" Color/Gray)]
         [head (style-with-bold (fg base "ui.text.focus" Color/Cyan))]
         [sel (let ([s (style->bg (scope "ui.menu.selected"))]) (if s (style-bg base s) (style-with-reversed base)))]
         [rows (display-rows v)]
         [n (length rows)]
         [partial? (hash-ref v 'partial?)]
         [num-w 8]
         [bar-w (if (> w 60) 12 0)]
         [cols-w (+ (* num-w (if partial? 4 3)) (if (> bar-w 0) (+ bar-w 2) 0))]
         [name-w (max 10 (- w 4 cols-w))]
         [list-y (+ y 2)]
         [list-h (max 1 (- h 5))]
         [cur (max 0 (min (hash-ref v 'cursor) (- n 1)))]
         [scroll (let ([s (hash-ref v 'scroll)]) (cond [(< cur s) cur] [(>= cur (+ s list-h)) (+ (- cur list-h) 1)] [else s]))]
         [draw-file (lambda (ry row st expanded?)
                      (let* ([r (ratio row)]
                             [mark (cond [(null? (hash-ref row 'ranges)) "  "] [expanded? "▾ "] [else "▸ "])]
                             [cells (list (pad (string-append mark (hash-ref row 'name)) name-w)
                                          (pad-left (number->string (hash-ref row 'total)) num-w))]
                             [cx (+ x 2)])
                        (frame-set-string! buffer cx ry (apply string-append cells) st)
                        (let* ([cx (+ cx name-w num-w)]
                               [missed (hash-ref row 'missed)])
                          (frame-set-string! buffer cx ry (pad-left (number->string missed) num-w) (if (> missed 0) (fg st "error" Color/Red) st))
                          (let ([cx (+ cx num-w)])
                            (when partial?
                              (frame-set-string! buffer cx ry (pad-left (number->string (hash-ref row 'partial)) num-w)
                                                 (if (> (hash-ref row 'partial) 0) (fg st "warning" Color/Yellow) st)))
                            (let ([cx (+ cx (if partial? num-w 0))] [rst (ratio-style st r)])
                              (frame-set-string! buffer cx ry (pad-left (percent-text (hash-ref row 'covered) (hash-ref row 'total)) num-w) rst)
                              (when (> bar-w 0) (frame-set-string! buffer (+ cx num-w 2) ry (bar r bar-w) rst)))))))]
         [draw-range (lambda (ry row rg st)
                       (let* ([status (car rg)] [from (cadr rg)] [to (caddr rg)]
                              [label (if (= from to) (number->string from) (string-append (number->string from) "-" (number->string to)))]
                              [kind-st (if (equal? status 'partial) (fg st "warning" Color/Yellow) (fg st "error" Color/Red))]
                              [left (string-append "    " (if (equal? status 'partial) "◐ " "✘ ") (pad-right label 10))]
                              [src (source-line v (hash-ref row 'path) from)])
                         (frame-set-string! buffer (+ x 2) ry left kind-st)
                         (frame-set-string! buffer (+ x 2 (string-length left)) ry (fit-right src (- w 4 (string-length left))) (fg st "ui.text.inactive" Color/Gray))))])
    (set-box! *view* (hash-insert (hash-insert (hash-insert (unbox *view*) 'cursor cur) 'scroll scroll) 'height list-h))
    (frame-set-string! buffer (+ x 2) (+ y 1)
                       (string-append (pad "  File" name-w) (pad-left "Lines" num-w) (pad-left "Missed" num-w)
                                      (if partial? (pad-left "Partial" num-w) "") (pad-left "Cover" num-w))
                       head)
    (let loop ([i 0])
      (when (and (< i list-h) (< (+ scroll i) n))
        (let* ([idx (+ scroll i)] [dr (list-ref rows idx)] [ry (+ list-y i)] [st (if (= idx cur) sel base)] [row (hash-ref dr 'row)])
          (when (= idx cur) (buffer/clear-with buffer (area (+ x 1) ry (- w 2) 1) sel))
          (if (equal? (hash-ref dr 'kind) 'file)
              (draw-file ry row st (hash-contains? (hash-ref v 'expanded) (hash-ref row 'name)))
              (draw-range ry row (hash-ref dr 'range) st)))
        (loop (+ i 1))))
    (when (= n 0) (frame-set-string! buffer (+ x 2) list-y "No files match" dim))
    (frame-set-string! buffer (+ x 2) (+ y h -3) (make-string (- w 4) #\─) dim)
    (draw-file (+ y h -2) (hash-ref v 'total) (style-with-bold base) #f)))

(define (render-log buffer v x y w h)
  (let* ([base (popup-base)] [lines (hash-ref v 'log)] [inner (- h 2)] [n (vector-length lines)]
         [scroll (max 0 (min (hash-ref v 'scroll) (- n inner)))])
    (set-box! *view* (hash-insert (hash-insert v 'scroll scroll) 'height inner))
    (let loop ([i 0])
      (when (and (< i inner) (< (+ scroll i) n))
        (let ([segs (vector-ref lines (+ scroll i))] [ry (+ y 1 i)])
          (let draw ([ss segs] [cx (+ x 2)])
            (when (and (pair? ss) (< cx (+ x w -2)))
              (let ([t (expand-tabs (car (car ss)))])
                (frame-set-string! buffer cx ry (fit-right t (- (+ x w -2) cx)) (attrs->style base (cdr (car ss))))
                (draw (cdr ss) (+ cx (string-length t)))))))
        (loop (+ i 1))))))

(define (render _state rect buffer)
  (let ([v (unbox *view*)])
    (when v
      (let* ([log? (hash-ref v 'log)]
             [longest (if log? 0 (apply max (cons 10 (map (lambda (r) (string-length (hash-ref r 'name))) (hash-ref v 'rows)))))]
             [want-w (if log? 110 (max 70 (+ longest 8 (* 8 (if (hash-ref v 'partial?) 4 3)) 14)))]
             [w (max 50 (min (- (area-width rect) 4) want-w))]
             [want-h (if log? (+ 2 (vector-length (hash-ref v 'log))) (+ 5 (length (display-rows v))))]
             [h (max 9 (min (- (area-height rect) 2) want-h))]
             [x (+ (area-x rect) (quotient (- (area-width rect) w) 2))]
             [y (+ (area-y rect) (quotient (- (area-height rect) h) 2))]
             [base (popup-base)]
             [border (fg base "ui.window" Color/Gray)]
             [title-st (style-with-bold (fg base "ui.text.focus" Color/Cyan))]
             [dim (fg base "ui.text.inactive" Color/Gray)])
        (buffer/clear-with buffer (area x y w h) base)
        (block/render buffer (area x y w h) (make-block base border "all" "rounded"))
        (frame-set-string! buffer (+ x 2) y (fit-right (string-append " " (hash-ref v 'title) " ") (- w 4)) title-st)
        (if log? (render-log buffer v x y w h) (render-table buffer (unbox *view*) x y w h))
        (let* ([v (unbox *view*)]
               [footer (cond
                         [log? " j/k scroll  q close "]
                         [(hash-ref v 'filtering?) (string-append " /" (hash-ref v 'filter) "▏ ")]
                         [else (string-append (if (equal? (hash-ref v 'filter) "") "" (string-append " /" (hash-ref v 'filter) " "))
                                              " sort: " (symbol->string (hash-ref v 'sort)) (if (hash-ref v 'reverse?) " ↑" "")
                                              "  ? keys ")])])
          (frame-set-string! buffer (- (+ x w) (string-length footer) 2) (+ y h -1) footer dim))
        (when (and (not log?) (hash-ref (unbox *view*) 'help?))
          ;; centred on the screen, so it fits even when the table is short
          (let* ([bw (min (- (area-width rect) 4) (+ 4 (apply max (map string-length help-lines))))]
                 [bh (min (- (area-height rect) 2) (+ 2 (length help-lines)))]
                 [bx (+ (area-x rect) (quotient (- (area-width rect) bw) 2))]
                 [by (+ (area-y rect) (quotient (- (area-height rect) bh) 2))])
            (buffer/clear-with buffer (area bx by bw bh) base)
            (block/render buffer (area bx by bw bh) (make-block base title-st "all" "rounded"))
            (frame-set-string! buffer (+ bx 2) by " keys " title-st)
            (let loop ([ls help-lines] [i 0])
              (when (pair? ls)
                (frame-set-string! buffer (+ bx 2) (+ by 1 i) (fit-right (car ls) (- bw 4)) base)
                (loop (cdr ls) (+ i 1))))))))))

;;; --- keys ------------------------------------------------------------------------------

(define (key-name event)
  (let ([m (key-event-modifier event)] [ch (key-event-char event)])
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
      [ch (cond [(equal? m key-modifier-ctrl) (string-append "C-" (string ch))] [else (string ch)])]
      [else #f])))

(define (update! k v) (set-box! *view* (hash-insert (unbox *view*) k v)))

(define (move! d)
  (update! 'cursor (max 0 (+ (hash-ref (unbox *view*) 'cursor) d))))

(define (next-sort s)
  (let loop ([ss SORTS])
    (cond [(null? ss) 'cover] [(equal? (car ss) s) (if (null? (cdr ss)) (car SORTS) (cadr ss))] [else (loop (cdr ss))])))

(define (close!) (set-box! *view* #f) event-result/close)

(define (current-display-row v)
  (let ([rows (display-rows v)])
    (and (pair? rows) (list-ref rows (max 0 (min (hash-ref v 'cursor) (- (length rows) 1)))))))

;; Keep the cursor on `row` (a file row hash) after the display changed.
(define (cursor-to-file! name)
  (let loop ([rs (display-rows (unbox *view*))] [i 0])
    (when (pair? rs)
      (if (and (equal? (hash-ref (car rs) 'kind) 'file) (equal? (hash-ref (hash-ref (car rs) 'row) 'name) name))
          (update! 'cursor i)
          (loop (cdr rs) (+ i 1))))))

(define (set-expanded! name open?)
  (let ([e (hash-ref (unbox *view*) 'expanded)])
    (update! 'expanded (if open? (hash-insert e name #t) (hash-remove e name)))))

(define (open-at! dr how)
  (let* ([v (unbox *view*)]
         [row (hash-ref dr 'row)]
         [line (if (equal? (hash-ref dr 'kind) 'range)
                   (cadr (hash-ref dr 'range))
                   (let ([rs (hash-ref row 'ranges)]) (if (pair? rs) (cadr (car rs)) #f)))])
    (set-box! *view* #f)
    ((hash-ref v 'on-open) (hash-ref row 'path) line how)
    event-result/close))

(define (jump-file! d)
  (let* ([rows (display-rows (unbox *view*))] [n (length rows)])
    (let loop ([i (+ (hash-ref (unbox *view*) 'cursor) d)])
      (when (and (>= i 0) (< i n))
        (let ([dr (list-ref rows i)])
          (if (and (equal? (hash-ref dr 'kind) 'file) (> (hash-ref (hash-ref dr 'row) 'missed) 0))
              (update! 'cursor i)
              (loop (+ i d))))))))

(define (log-key! k v page)
  (let ([scroll! (lambda (d) (update! 'scroll (max 0 (+ (hash-ref v 'scroll) d))))])
    (cond
      [(member k '("j" "down")) (scroll! 1)]
      [(member k '("k" "up")) (scroll! -1)]
      [(member k '("C-d" "pgdn")) (scroll! page)]
      [(member k '("C-u" "pgup")) (scroll! (- page))]
      [(equal? k "g") (update! 'scroll 0)]
      [(equal? k "G") (update! 'scroll 1000000000)]
      [else void])
    event-result/consume))

(define (filter-key! k v)
  (cond
    [(equal? k "ret") (update! 'filtering? #f)]
    [(equal? k "esc") (update! 'filtering? #f) (update! 'filter "") (update! 'cursor 0)]
    [(equal? k "bs") (let ([f (hash-ref v 'filter)]) (update! 'filter (if (equal? f "") f (substring f 0 (- (string-length f) 1)))) (update! 'cursor 0))]
    [(= (string-length k) 1) (update! 'filter (string-append (hash-ref v 'filter) k)) (update! 'cursor 0)]
    [else void])
  event-result/consume)

(define (table-key! k v page)
  (let ([dr (current-display-row v)] [g? (hash-ref v 'pending-g?)])
    (update! 'pending-g? #f)
    (cond
      [(member k '("q" "esc")) (close!)]
      [(equal? k "?") (update! 'help? #t) event-result/consume]
      [(member k '("j" "down")) (move! 1) event-result/consume]
      [(member k '("k" "up")) (move! -1) event-result/consume]
      [(member k '("C-d" "pgdn")) (move! page) event-result/consume]
      [(member k '("C-u" "pgup")) (move! (- page)) event-result/consume]
      [(and g? (equal? k "g")) (update! 'cursor 0) event-result/consume]
      [(equal? k "g") (update! 'pending-g? #t) event-result/consume]
      [(equal? k "G") (update! 'cursor 1000000000) event-result/consume]
      [(equal? k "J") (jump-file! 1) event-result/consume]
      [(equal? k "K") (jump-file! -1) event-result/consume]
      [(equal? k "s") (update! 'sort (next-sort (hash-ref v 'sort))) (update! 'cursor 0) event-result/consume]
      [(equal? k "S") (update! 'reverse? (not (hash-ref v 'reverse?))) (update! 'cursor 0) event-result/consume]
      [(member k '("1" "2" "3" "4"))
       (update! 'sort (list-ref SORTS (- (string->number k) 1))) (update! 'reverse? #f) (update! 'cursor 0) event-result/consume]
      [(equal? k "/") (update! 'filtering? #t) event-result/consume]
      [(equal? k "e") (update! 'expanded (let loop ([rs (hash-ref v 'rows)] [h (hash)]) (if (null? rs) h (loop (cdr rs) (hash-insert h (hash-ref (car rs) 'name) #t))))) event-result/consume]
      [(equal? k "E") (update! 'expanded (hash)) (update! 'cursor 0) event-result/consume]
      [(equal? k "t") ((hash-ref v 'on-toggle)) event-result/consume]
      [(equal? k "r") (set-box! *view* #f) ((hash-ref v 'on-rerun)) event-result/close]
      [(not dr) event-result/consume]
      [(equal? k "ret") (open-at! dr 'open)]
      [(equal? k "v") (open-at! dr 'vsplit)]
      [(equal? k "x") (open-at! dr 'hsplit)]
      [(member k '("l" "right" "tab"))
       (let ([name (hash-ref (hash-ref dr 'row) 'name)])
         (if (and (equal? k "tab") (hash-contains? (hash-ref v 'expanded) name))
             (begin (set-expanded! name #f) (cursor-to-file! name))
             (when (pair? (hash-ref (hash-ref dr 'row) 'ranges)) (set-expanded! name #t))))
       event-result/consume]
      [(member k '("h" "left"))
       (let ([name (hash-ref (hash-ref dr 'row) 'name)])
         (set-expanded! name #f)
         (cursor-to-file! name))
       event-result/consume]
      [else event-result/consume])))

(define (handle-event _state event)
  (if (not (key-event? event))
      event-result/consume
      (let* ([k (key-name event)] [v (unbox *view*)] [page (max 1 (quotient (or (hash-try-get v 'height) 10) 2))])
        (cond
          [(not k) event-result/consume]
          [(hash-ref v 'log) (if (member k '("q" "esc")) (close!) (log-key! k v page))]
          [(hash-ref v 'help?) (update! 'help? #f) event-result/consume]
          [(hash-ref v 'filtering?) (filter-key! k v)]
          [else (table-key! k v page)]))))

(define (push!)
  (pop-last-component-by-name! COMPONENT-NAME)
  (push-component! (new-component! COMPONENT-NAME
                                   (box #f)
                                   render
                                   (hash "handle_event" handle-event
                                         "cursor" (lambda (_ _r) #f)
                                         "required_size" (lambda (_ size) size)))))

;; rows: list of (hash 'name 'path 'covered 'total 'missed 'partial 'ranges); total: one such hash.
;; `current` is the name of the row to start on (expanded). Callbacks:
;;   on-open (path line how)  how is 'open, 'vsplit or 'hsplit; line may be #f
;;   on-rerun ()  on-toggle ()
(define (show-summary! title rows total current on-open on-rerun on-toggle)
  (let* ([v (hash 'title title 'rows rows 'total total 'cursor 0 'scroll 0 'sort 'cover 'reverse? #f 'filter "" 'filtering? #f
                  'partial? (> (hash-ref total 'partial) 0) 'log #f 'on-open on-open 'on-rerun on-rerun 'on-toggle on-toggle
                  'expanded (if current (hash current #t) (hash)) 'help? #f 'pending-g? #f 'sources (hash))])
    (set-box! *view* v)
    (when current (cursor-to-file! current))
    (push!)))

;; Show the output of a coverage run that failed, colors included.
(define (show-log! title text)
  (let ([lines (let loop ([ls (split-many (trim-end text) "\n")] [attrs ansi-plain] [acc '()])
                 (if (null? ls)
                     (list->vector (reverse acc))
                     (let ([r (ansi-segments (car ls) attrs)])
                       (loop (cdr ls) (cdr r) (cons (car r) acc)))))])
    (set-box! *view* (hash 'title title 'log lines 'scroll 1000000000 'cursor 0 'help? #f))
    (push!)))
