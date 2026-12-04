;; output.scm: a floating window that shows test output, like neotest's output window.
;; Part of neotest, see neotest.scm.
;;
;; Keys: j/k or arrows scroll, C-d/C-u half a page, g/G top and bottom, q or Esc closes.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "ui.scm")
(require "ansi.scm")
(require (only-in "model.scm" trim-end-newlines))

(provide show-output!
         output-open?)

(define COMPONENT-NAME "neotest-output")

;; (hash 'title 'lines 'scroll 'height), or #f when closed
(define *view* (box #f))

(define (output-open?) (and (unbox *view*) #t))

(define (line-style l base)
  (let ([t (trim l)])
    (cond
      [(or (starts-with? t "--- FAIL") (starts-with? t "FAIL") (starts-with? t "FAILED") (starts-with? t "E ")
           (starts-with? t "✘") (string-contains? t "panicked at") (starts-with? t "Error") (ends-with? t "... FAILED"))
       (fg-style base "error" Color/Red)]
      [(or (starts-with? t "--- PASS") (starts-with? t "PASS") (starts-with? t "ok ") (starts-with? t "PASSED")
           (starts-with? t "✔") (ends-with? t "... ok"))
       (fg-style base "diff.plus" Color/Green)]
      [(or (starts-with? t "--- SKIP") (starts-with? t "SKIPPED") (ends-with? t "... ignored")) (fg-style base "warning" Color/Yellow)]
      [(starts-with? t "$ ") (style-with-bold (fg-style base "ui.text.focus" Color/Cyan))]
      [else base])))

;; Style for ANSI attributes over `base`.
(define (attrs->style base a)
  (let* ([color (lambda (c) (if (equal? (car c) 'idx) (Color/Indexed (cadr c)) (Color/rgb (cadr c) (caddr c) (list-ref c 3))))]
         [st (if (hash-ref a 'fg) (style-fg base (color (hash-ref a 'fg))) base)]
         [st (if (hash-ref a 'bg) (style-bg st (color (hash-ref a 'bg))) st)]
         [st (if (hash-ref a 'bold) (style-with-bold st) st)]
         [st (if (hash-ref a 'dim) (style-with-dim st) st)]
         [st (if (hash-ref a 'italic) (style-with-italics st) st)])
    st))

;; A line is (cons plain-text segments-or-#f): segments when the runner colored it, else the
;; line is colored by what it says.
(define (draw-line! buffer x y w line base)
  (let ([segs (cdr line)])
    (if (not segs)
        (frame-set-string! buffer x y (fit (car line) w) (line-style (car line) base))
        (let loop ([ss segs] [cx x])
          (when (and (pair? ss) (< cx (+ x w)))
            (let* ([t (expand-tabs (car (car ss)))]
                   [room (- (+ x w) cx)])
              (frame-set-string! buffer cx y (fit t room) (attrs->style base (cdr (car ss))))
              (loop (cdr ss) (+ cx (string-length t)))))))))

(define (render _state rect buffer)
  (let ([v (unbox *view*)])
    (when v
      (let* ([w (max 20 (min (- (area-width rect) 4) (exact (round (* 0.85 (area-width rect))))))]
             [h (max 5 (min (- (area-height rect) 4) (exact (round (* 0.8 (area-height rect)))) (+ 2 (vector-length (hash-ref v 'lines)))))]
             [x (+ (area-x rect) (quotient (- (area-width rect) w) 2))]
             [y (+ (area-y rect) (quotient (- (area-height rect) h) 2))]
             [bg (scope "ui.popup")]
             [text (scope "ui.text")]
             [base (let ([b (style->bg bg)]) (if b (style-bg text b) text))]
             [lines (hash-ref v 'lines)]
             [n (vector-length lines)]
             [inner (- h 2)]
             [max-scroll (max 0 (- n inner))]
             [scroll (min (hash-ref v 'scroll) max-scroll)])
        (set-box! *view* (hash-insert (hash-insert v 'scroll scroll) 'height inner))
        (draw-box! buffer x y w h (hash-ref v 'title) bg (scope "ui.popup") (style-with-bold base))
        (let loop ([i 0])
          (when (and (< i inner) (< (+ scroll i) n))
            (draw-line! buffer (+ x 2) (+ y 1 i) (- w 4) (vector-ref lines (+ scroll i)) base)
            (loop (+ i 1))))
        (let ([footer (string-append " " (number->string (min n (+ scroll inner))) "/" (number->string n) "  q close ")])
          (frame-set-string! buffer (- (+ x w) (string-length footer) 2) (+ y h -1) footer (scope "ui.text.inactive")))))))

(define (scroll-by! d)
  (let ([v (unbox *view*)])
    (set-box! *view* (hash-insert v 'scroll (max 0 (+ (hash-ref v 'scroll) d))))))

(define (handle-event _state event)
  (if (not (key-event? event))
      event-result/consume
      (let* ([k (key-name event)]
             [v (unbox *view*)]
             [page (max 1 (quotient (or (hash-try-get v 'height) 10) 2))])
        (cond
          [(member k '("q" "esc")) (set-box! *view* #f) event-result/close]
          [(member k '("j" "down")) (scroll-by! 1) event-result/consume]
          [(member k '("k" "up")) (scroll-by! -1) event-result/consume]
          [(member k '("C-d" "pgdn" " ")) (scroll-by! page) event-result/consume]
          [(member k '("C-u" "pgup")) (scroll-by! (- page)) event-result/consume]
          [(member k '("g" "home")) (set-box! *view* (hash-insert v 'scroll 0)) event-result/consume]
          [(member k '("G" "end")) (set-box! *view* (hash-insert v 'scroll 1000000000)) event-result/consume]
          [else event-result/consume]))))

;; Split `text` into display lines, keeping color state across lines.
(define (to-lines text)
  (let loop ([ls (split-many text "\n")] [attrs ansi-plain] [acc '()])
    (if (null? ls)
        (reverse acc)
        (let* ([raw (let ([l (car ls)]) (if (ends-with? l "\r") (substring l 0 (- (string-length l) 1)) l))]
               [plain (expand-tabs (strip-ansi raw))])
          (if (string-contains? raw (string (integer->char 27)))
              (let ([r (ansi-segments raw attrs)])
                (loop (cdr ls) (cdr r) (cons (cons plain (car r)) acc)))
              (loop (cdr ls) attrs (cons (cons plain #f) acc)))))))

;; Show `text` in the output window. `at-end?` starts scrolled to the bottom.
(define (show-output! title text at-end?)
  (let ([lines (list->vector (to-lines (if (equal? (trim text) "") "(no output)" (trim-end-newlines text))))])
    (when (unbox *view*) (pop-last-component-by-name! COMPONENT-NAME))
    (set-box! *view* (hash 'title title 'lines lines 'scroll (if at-end? 1000000000 0)))
    (push-component! (new-component! COMPONENT-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event" handle-event
                                           "cursor" (lambda (_ _r) #f)
                                           "required_size" (lambda (_ size) size))))))
