;; keys.scm: key handling for every mode.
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
(require "plugins/mini-files/render.scm")

(provide key-name
         chord-first
         chord-second
         chord-hit?
         half-page
         handle-event
         insert-key!
         pending-key!
         normal-key!
         visual-key!)

;;; --- keys ----------------------------------------------------------------------------------

;; A key as a string: "j", "G", "C-d", "esc", "ret", "bs", ...
(define (key-name event)
  (let ([m (key-event-modifier event)]
        [ch (key-event-char event)])
    (cond
      [(key-event-escape? event) "esc"]
      [(key-event-enter? event) "ret"]
      [(key-event-backspace? event) (if (or (equal? m key-modifier-ctrl) (equal? m key-modifier-alt)) "C-bs" "bs")]
      [(key-event-delete? event) "del"]
      [(key-event-left? event) "left"]
      [(key-event-right? event) "right"]
      [(key-event-up? event) "up"]
      [(key-event-down? event) "down"]
      [(key-event-home? event) "home"]
      [(key-event-end? event) "end"]
      [(key-event-page-up? event) "pgup"]
      [(key-event-page-down? event) "pgdn"]
      [(key-event-tab? event) "tab"]
      [ch
       (cond
         [(equal? m key-modifier-ctrl) (string-append "C-" (string ch))]
         [(equal? m key-modifier-alt) (string-append "A-" (string ch))]
         [else (string ch)])]
      [else #f])))

(define (chord-first) (and (= (string-length (unbox *close-chord*)) 2) (substring (unbox *close-chord*) 0 1)))
(define (chord-second) (and (= (string-length (unbox *close-chord*)) 2) (substring (unbox *close-chord*) 1 2)))

(define (chord-hit? k)
  (and (unbox *chord-at*) (equal? k (chord-second)) (< (duration->millis (instant/elapsed (unbox *chord-at*))) (unbox *chord-ms*))))

(define (half-page) (max 1 (quotient (max-lines) 2)))

(define (handle-event _state event)
  (cond
    [(not (key-event? event))
     (if (and (eq? (unbox *mode*) 'insert) (paste-event? event))
         (begin
           (insert-string! (paste-event-string event))
           event-result/consume)
         event-result/consume)]
    [else
     (let ([k (key-name event)])
       (when k
         (case (unbox *mode*)
           [(insert) (insert-key! k)]
           [(search) (search-key! k)]
           [(confirm)
            (cond
              [(member k '("y" "Y" "ret")) (confirm-actions!)]
              [(member k '("n" "N" "q" "esc")) (set-box! *mode* 'normal)]
              [else void])]
           [(discard)
            (cond
              [(member k '("y" "Y")) (close!)]
              [(member k '("n" "N" "q" "esc")) (set-box! *mode* 'normal)]
              [else void])]
           [(help) (set-box! *mode* 'normal)]
           [else (normal-key! k)]))
       event-result/consume)]))

(define (insert-key! k)
  (cond
    [(equal? k "esc") (commit-insert!)]
    [(equal? k "ret")
     (commit-insert!)
     (open-line! #t)]
    [(equal? k "bs") (apply-edit! (line-delete-back (unbox *insert-text*) (unbox *insert-caret*)))]
    [(member k '("C-w" "C-bs")) (apply-edit! (line-delete-word-back (unbox *insert-text*) (unbox *insert-caret*)))]
    [(equal? k "del") (apply-edit! (line-delete-forward (unbox *insert-text*) (unbox *insert-caret*)))]
    [(equal? k "C-u")
     (set-box! *insert-text* (substring (unbox *insert-text*) (unbox *insert-caret*) (string-length (unbox *insert-text*))))
     (set-box! *insert-caret* 0)]
    [(equal? k "left") (set-box! *insert-caret* (line-move-char (unbox *insert-text*) (unbox *insert-caret*) -1))]
    [(equal? k "right") (set-box! *insert-caret* (line-move-char (unbox *insert-text*) (unbox *insert-caret*) 1))]
    [(member k '("home" "C-a")) (set-box! *insert-caret* (line-boundary (unbox *insert-text*) 'start))]
    [(member k '("end" "C-e")) (set-box! *insert-caret* (line-boundary (unbox *insert-text*) 'end))]
    [(= (string-length k) 1) (insert-string! k)]
    [else void]))

;; Second key of a two-key mapping.
(define (pending-key! first k)
  (set-box! *pending* #f)
  (cond
    [(equal? first "g")
     (cond
       [(equal? k "g") (set-cursor! (focused-view) 0)]
       [(equal? k "?") (set-box! *mode* 'help)]
       [(equal? k ".") (toggle-hidden!)]
       [(equal? k "c") (set-cwd!)]
       [else void])]
    [(equal? first "d")
     (when (equal? k "d")
       (let ([c (view-cursor (focused-view))]) (delete-range! c c)))]
    [(equal? first "y")
     (when (equal? k "y")
       (let ([c (view-cursor (focused-view))]) (yank-range! c c)))]
    [(equal? first "c") (when (member k '("c" "w")) (change-line!))]
    [(equal? first "m") (when (= (string-length k) 1) (mark-set! k))]
    [(equal? first "'") (when (= (string-length k) 1) (mark-goto! k))]
    [(equal? first "C-w")
     (cond
       [(equal? k "s") (open-in-split! 'hsplit #f)]
       [(equal? k "v") (open-in-split! 'vsplit #f)]
       [(equal? k "S") (open-in-split! 'hsplit #t)]
       [(equal? k "V") (open-in-split! 'vsplit #t)]
       [else void])]
    [else void]))

(define (normal-key! k)
  (let ([chord? (chord-hit? k)])
    ;; Any key but the chord's first one ends a chord in progress.
    (unless (equal? k (chord-first))
      (set-box! *chord-at* #f))
    (cond
      [chord?
       (set-cursor! (focused-view) (unbox *chord-cursor*))
       (set-box! *chord-at* #f)
       (request-close!)]
      [(unbox *pending*) (pending-key! (unbox *pending*) k)]
      [(eq? (unbox *mode*) 'visual) (visual-key! k)]
      [else
       (when (equal? k (chord-first))
         (set-box! *chord-at* (instant/now))
         (set-box! *chord-cursor* (view-cursor (focused-view))))
       (cond
         [(member k '("j" "down")) (move-cursor! 1)]
         [(member k '("k" "up")) (move-cursor! -1)]
         [(member k '("G" "end")) (set-cursor! (focused-view) (length (view-lines (focused-view))))]
         [(equal? k "home") (set-cursor! (focused-view) 0)]
         [(member k '("C-d" "pgdn")) (move-cursor! (half-page))]
         [(member k '("C-u" "pgup")) (move-cursor! (- (half-page)))]
         [(member k '("h" "left")) (go-out!)]
         [(equal? k "H")
          (go-out!)
          (trim-right!)]
         [(member k '("l" "right")) (go-in!)]
         [(member k '("L" "ret"))
          (let ([r (go-in!)])
            (cond
              [(eq? r 'file) (request-close!)]
              [r (trim-right!)]
              [else void]))]
         [(member k '("q" "esc")) (request-close!)]
         [(equal? k "<") (trim-left!)]
         [(equal? k ">") (trim-right!)]
         [(equal? k "bs") (reset!)]
         [(equal? k "@") (reveal-cwd!)]
         [(equal? k "=") (synchronize!)]
         [(member k '("g" "d" "y" "c" "m" "'" "C-w")) (set-box! *pending* k)]
         [(member k '("/" "?")) (start-search! (equal? k "/"))]
         [(equal? k "n") (search-next! (unbox *search-forward?*))]
         [(equal? k "N") (search-next! (not (unbox *search-forward?*)))]
         [(member k '("i" "I")) (start-insert! (lambda (_) 0))]
         [(equal? k "a") (start-insert! (lambda (t) (min 1 (string-length t))))]
         [(equal? k "A") (start-insert! (lambda (t) (string-length t)))]
         [(member k '("S" "C")) (change-line!)]
         [(equal? k "o") (open-line! #t)]
         [(equal? k "O") (open-line! #f)]
         [(equal? k "p") (paste! #t)]
         [(equal? k "P") (paste! #f)]
         [(equal? k "u") (undo!)]
         [(equal? k "V")
          (unless (null? (view-lines (focused-view)))
            (set-box! *visual-start* (view-cursor (focused-view)))
            (set-box! *mode* 'visual))]
         [else void])])))

(define (visual-key! k)
  (cond
    [(member k '("j" "down")) (move-cursor! 1)]
    [(member k '("k" "up")) (move-cursor! -1)]
    [(member k '("G" "end")) (set-cursor! (focused-view) (length (view-lines (focused-view))))]
    [(equal? k "home") (set-cursor! (focused-view) 0)]
    [(member k '("d" "x"))
     (let ([b (visual-bounds)])
       (set-box! *mode* 'normal)
       (delete-range! (car b) (cdr b)))]
    [(equal? k "y")
     (let ([b (visual-bounds)])
       (set-box! *mode* 'normal)
       (yank-range! (car b) (cdr b))
       (set-cursor! (focused-view) (car b)))]
    [(member k '("esc" "V" "q")) (set-box! *mode* 'normal)]
    [else void]))
