;; keys.scm: key handling for every mode of the panel. The panel draws its own prompts and
;; reads every key itself (no Helix prompts), like mini-files, so each key can be remapped here.
;; Part of diffview, see diffview.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (only-in "ui-utils.hx/line-edit.scm"
                  line-delete-back
                  line-delete-forward
                  line-delete-word-back
                  line-move-char
                  line-boundary))
(require "model.scm")
(require "state.scm")
(require "actions.scm")

(provide key-name
         handle-event)

;;; --- keys ------------------------------------------------------------------------------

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

;;; --- text input (filter and commit message) --------------------------------------------

(define (apply-edit! result)
  (set-box! *input-text* (car result))
  (set-box! *input-caret* (cdr result)))

(define (insert-string! s)
  (let ([t (unbox *input-text*)] [c (unbox *input-caret*)])
    (set-box! *input-text* (string-append (substring t 0 c) s (substring t c (string-length t))))
    (set-box! *input-caret* (+ c (string-length s)))))

(define (start-input! mode initial)
  (set-box! *mode* mode)
  (set-box! *input-text* initial)
  (set-box! *input-caret* (string-length initial)))

;; A filter applies as you type.
(define (sync-filter!)
  (when (equal? (unbox *mode*) 'filter) (set-box! *filter* (unbox *input-text*))))

(define (input-key! k)
  (let ([t (unbox *input-text*)] [c (unbox *input-caret*)])
    (cond
      [(equal? k "esc")
       (when (equal? (unbox *mode*) 'filter) (set-box! *filter* ""))
       (set-box! *mode* 'files)]
      [(equal? k "ret")
       (if (equal? (unbox *mode*) 'commit)
           (let ([msg t]) (set-box! *mode* 'files) (commit! msg))
           (set-box! *mode* 'files))]
      [(equal? k "bs") (apply-edit! (line-delete-back t c))]
      [(member k '("C-w" "C-bs")) (apply-edit! (line-delete-word-back t c))]
      [(equal? k "del") (apply-edit! (line-delete-forward t c))]
      [(equal? k "C-u")
       (set-box! *input-text* (substring t c (string-length t)))
       (set-box! *input-caret* 0)]
      [(equal? k "left") (set-box! *input-caret* (line-move-char t c -1))]
      [(equal? k "right") (set-box! *input-caret* (line-move-char t c 1))]
      [(member k '("home" "C-a")) (set-box! *input-caret* (line-boundary t 'start))]
      [(member k '("end" "C-e")) (set-box! *input-caret* (line-boundary t 'end))]
      [(= (string-length k) 1) (insert-string! k)]
      [else void])
    (sync-filter!)))

;;; --- event -----------------------------------------------------------------------------

(define (handle-event _state event)
  (cond
    [(not (unbox *open?*)) event-result/ignore]
    [(not (unbox *focused?*)) event-result/ignore]
    [(not (key-event? event))
     (when (and (member (unbox *mode*) '(filter commit)) (paste-event? event))
       (insert-string! (paste-event-string event))
       (sync-filter!))
     event-result/consume]
    [else
     (let ([k (key-name event)])
       (when k
         (case (unbox *mode*)
           [(filter commit) (input-key! k)]
           [(confirm)
            (cond
              [(member k '("y" "Y" "ret"))
               (let ([action (hash-ref (unbox *confirm*) 'action)])
                 (set-box! *confirm* #f)
                 (set-box! *mode* 'files)
                 (action))]
              [(member k '("n" "N" "q" "esc")) (set-box! *confirm* #f) (set-box! *mode* 'files)]
              [else void])]
           [(help) (set-box! *mode* (if (unbox *history-path*) 'history 'files))]
           [(history) (history-key! k)]
           [else (files-key! k)]))
       event-result/consume)]))

;;; --- the file list ---------------------------------------------------------------------

(define (half-page) (max 1 (quotient (unbox *height*) 2)))

(define (toggle-group! row)
  (let ([g (hash-ref row 'group)])
    (set-box! *collapsed* (if (member g (unbox *collapsed*))
                              (filter (lambda (x) (not (equal? x g))) (unbox *collapsed*))
                              (cons g (unbox *collapsed*))))
    ;; keep the cursor on the group's header
    (let loop ([rs (visible-rows)] [i 0])
      (when (pair? rs)
        (if (and (equal? (hash-ref (car rs) 'kind) 'header) (equal? (hash-ref (car rs) 'group) g))
            (set-box! *cursor* i)
            (loop (cdr rs) (+ i 1)))))))

(define (copy! text)
  (set-register! #\+ (list text))
  (message! 'info (string-append "copied " text)))

(define (open-file! row)
  (when (and row (equal? (hash-ref row 'kind) 'file))
    (set-box! *focused?* #f)
    (helix.open (abs-path (hash-ref (hash-ref row 'entry) 'path)))))

(define (files-key! k)
  (let* ([rows (visible-rows)]
         [n (length rows)]
         [row (current-row rows)]
         [pending (unbox *pending*)]
         [file? (and row (equal? (hash-ref row 'kind) 'file))])
    (set-box! *pending* #f)
    (set-box! *message* #f)
    (cond
      [(and (equal? pending "g") (equal? k "g")) (set-box! *cursor* 0)]
      [(and (equal? pending "z") (equal? k "a")) (when row (toggle-group! row))]
      [(member k '("g" "z")) (set-box! *pending* k)]
      [(member k '("j" "down")) (move! 1 n)]
      [(member k '("k" "up")) (move! -1 n)]
      [(member k '("C-d" "pgdn")) (move! (half-page) n)]
      [(member k '("C-u" "pgup")) (move! (- (half-page)) n)]
      [(member k '("G" "end")) (set-box! *cursor* (max 0 (- n 1)))]
      [(equal? k "home") (set-box! *cursor* 0)]
      [(equal? k "esc")
       (if (equal? (unbox *filter*) "") (set-box! *focused?* #f) (set-box! *filter* ""))]
      [(member k '("A-h" "A-l" "C-h" "C-l")) (set-box! *focused?* #f)]
      [(equal? k "q") ((unbox *on-close*))]
      [(equal? k "?") (set-box! *mode* 'help)]
      [(equal? k "R") (refresh! #f)]
      [(equal? k "S") (stage-all!)]
      [(equal? k "U") (unstage-all!)]
      [(equal? k "/") (start-input! 'filter (unbox *filter*))]
      [(equal? k "c") (start-input! 'commit "")]
      [(not row) void]
      [(member k '("ret" "l" "right" "o"))
       (if file? (open-row! row) (toggle-group! row))]
      [(member k '("h" "left" "tab")) (toggle-group! row)]
      [(equal? k "e") (open-file! row)]
      [(equal? k "s") (stage-rows! row)]
      [(equal? k "u") (unstage-rows! row)]
      [(equal? k "x") (restore-rows! row)]
      [(equal? k "O") (checkout-side! row "ours")]
      [(equal? k "T") (checkout-side! row "theirs")]
      [(and (equal? k "H") file?) (open-history! (hash-ref (hash-ref row 'entry) 'path))]
      [(and (equal? k "y") file?) (copy! (hash-ref (hash-ref row 'entry) 'path))]
      [(and (equal? k "Y") file?) (copy! (abs-path (hash-ref (hash-ref row 'entry) 'path)))]
      [else void])))

;;; --- the history list ------------------------------------------------------------------

(define (history-key! k)
  (let* ([commits (unbox *history*)]
         [n (length commits)]
         [commit (and (pair? commits) (list-ref commits (max 0 (min (unbox *cursor*) (- n 1)))))]
         [pending (unbox *pending*)])
    (set-box! *pending* #f)
    (cond
      [(and (equal? pending "g") (equal? k "g")) (set-box! *cursor* 0)]
      [(equal? k "g") (set-box! *pending* k)]
      [(member k '("j" "down")) (move! 1 n)]
      [(member k '("k" "up")) (move! -1 n)]
      [(member k '("C-d" "pgdn")) (move! (half-page) n)]
      [(member k '("C-u" "pgup")) (move! (- (half-page)) n)]
      [(member k '("G" "end")) (set-box! *cursor* (max 0 (- n 1)))]
      [(equal? k "home") (set-box! *cursor* 0)]
      [(member k '("esc" "q" "h" "left" "bs")) (close-history!)]
      [(equal? k "?") (set-box! *mode* 'help)]
      [(not commit) void]
      [(member k '("ret" "l" "right" "o")) (open-commit! commit)]
      [(equal? k "w") (open-since-commit! commit)]
      [(equal? k "y") (copy! (hash-ref commit 'hash))]
      [else void])))
