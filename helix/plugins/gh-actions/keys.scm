;; keys.scm: key handling for every mode of the panel. The panel draws its own prompts and
;; reads every key itself (no Helix prompts), like mini-files, so each key can be remapped here.
;; Part of gh-actions, see gh-actions.scm.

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

;;; --- text input (filter and prompts) ---------------------------------------------------

(define (apply-edit! result)
  (set-box! *input-text* (car result))
  (set-box! *input-caret* (cdr result)))

(define (insert-string! s)
  (let ([t (unbox *input-text*)] [c (unbox *input-caret*)])
    (set-box! *input-text* (string-append (substring t 0 c) s (substring t c (string-length t))))
    (set-box! *input-caret* (+ c (string-length s)))))

(define (start-filter!)
  (set-box! *mode* 'filter)
  (set-box! *input-text* (unbox *filter*))
  (set-box! *input-caret* (string-length (unbox *filter*))))

;; A filter applies as you type.
(define (sync-filter!)
  (when (equal? (unbox *mode*) 'filter) (set-box! *filter* (unbox *input-text*))))

;; Forget what was typed: a secret must not linger in a box.
(define (clear-input!)
  (set-box! *input-text* "")
  (set-box! *input-caret* 0)
  (set-box! *input-spec* #f))

(define (submit-input!)
  (let ([text (unbox *input-text*)]
        [spec (unbox *input-spec*)])
    (clear-input!)
    (set-box! *mode* 'tree)
    (when spec ((hash-ref spec 'submit) text))))

(define (input-key! k)
  (let ([t (unbox *input-text*)] [c (unbox *input-caret*)])
    (cond
      [(equal? k "esc")
       (if (equal? (unbox *mode*) 'filter) (set-box! *filter* "") (clear-input!))
       (set-box! *mode* 'tree)]
      [(equal? k "ret")
       (if (equal? (unbox *mode*) 'input)
           (submit-input!)
           (set-box! *mode* 'tree))]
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
     (when (and (member (unbox *mode*) '(filter input)) (paste-event? event))
       (insert-string! (paste-event-string event))
       (sync-filter!))
     event-result/consume]
    [else
     (let ([k (key-name event)])
       (when k
         (case (unbox *mode*)
           [(filter input) (input-key! k)]
           [(confirm)
            (cond
              [(member k '("y" "Y" "ret"))
               (let ([action (hash-ref (unbox *confirm*) 'action)])
                 (set-box! *confirm* #f)
                 (set-box! *mode* 'tree)
                 (action))]
              [(member k '("n" "N" "q" "esc")) (set-box! *confirm* #f) (set-box! *mode* 'tree)]
              [else void])]
           [(help) (set-box! *mode* 'tree)]
           [(view)
            (when (and (equal? k "y") (unbox *view*))
              (set-register! #\+ (list (cdr (unbox *view*))))
              (message! 'info "copied the value"))
            (set-box! *view* #f)
            (set-box! *mode* 'tree)]
           [else (tree-key! k)]))
       event-result/consume)]))

;;; --- the tree --------------------------------------------------------------------------

(define (half-page) (max 1 (quotient (unbox *height*) 2)))

;; Move the cursor to the next / previous section header.
(define (jump-header! rows dir)
  (let ([n (length rows)])
    (let loop ([i (+ (unbox *cursor*) dir)])
      (cond
        [(or (< i 0) (>= i n)) void]
        [(equal? (hash-ref (list-ref rows i) 'kind) 'section) (set-box! *cursor* i)]
        [else (loop (+ i dir))]))))

(define (kind-in? row kinds) (and row (member (hash-ref row 'kind) kinds) #t))

(define (tree-key! k)
  (let* ([rows (visible-rows)]
         [n (length rows)]
         [row (current-row rows)]
         [kind (and row (hash-ref row 'kind))]
         [pending (unbox *pending*)]
         [section (and row (section-of-row row))])
    (set-box! *pending* #f)
    (set-box! *message* #f)
    (cond
      [(and (equal? pending "g") (equal? k "g")) (set-box! *cursor* 0)]
      [(member k '("g")) (set-box! *pending* k)]
      [(member k '("j" "down")) (move! 1 n)]
      [(member k '("k" "up")) (move! -1 n)]
      [(member k '("C-d" "pgdn")) (move! (half-page) n)]
      [(member k '("C-u" "pgup")) (move! (- (half-page)) n)]
      [(member k '("G" "end")) (set-box! *cursor* (max 0 (- n 1)))]
      [(equal? k "home") (set-box! *cursor* 0)]
      [(equal? k "}") (jump-header! rows 1)]
      [(equal? k "{") (jump-header! rows -1)]
      [(equal? k "esc")
       (if (equal? (unbox *filter*) "") (set-box! *focused?* #f) (set-box! *filter* ""))]
      [(member k '("A-h" "A-l" "C-h" "C-l")) (set-box! *focused?* #f)]
      [(equal? k "q") ((unbox *on-close*))]
      [(equal? k "?") (set-box! *mode* 'help)]
      [(equal? k "r") (refresh-all! #f)]
      [(equal? k "/") (start-filter!)]
      [(not row) void]
      [(member k '("tab" "o")) (toggle-row! row)]
      [(member k '("l" "right")) (if (kind-in? row '(job step)) (show-logs! row #f) (toggle-row! row))]
      [(member k '("h" "left")) (collapse-row! rows row)]
      [ (equal? k "ret")
        (cond
          [(kind-in? row '(job step)) (show-logs! row #f)]
          [(equal? kind 'secret) (update-secret! row)]
          [(equal? kind 'variable) (update-variable! row)]
          [else (toggle-row! row)])]
      [(equal? k "L") (when (kind-in? row '(run job step)) (show-logs! row #f))]
      [(equal? k "f") (when (kind-in? row '(run job step)) (show-logs! row #t))]
      [(equal? k "R") (when (kind-in? row '(run job step)) (rerun! row #f))]
      [(equal? k "F") (when (kind-in? row '(run job step)) (rerun! row #t))]
      [(equal? k "c") (cancel-run! row)]
      [(equal? k "D") (when (equal? kind 'run) (delete-run! row))]
      [(equal? k "w") (open-web! row)]
      [(equal? k "y") (copy-row! row)]
      [(equal? k "Y") (copy-id! row)]
      [(equal? k "d") (dispatch-row! row)]
      [(equal? k "e") (toggle-workflow! row)]
      [(member k '("a" "n"))
       (cond
         [(equal? section "secrets") (new-secret!)]
         [(equal? section "variables") (new-variable!)]
         [else (message! 'error "gh-actions: a / n add a secret or a variable, move to one of those sections")])]
      [(equal? k "u")
       (cond
         [(equal? kind 'secret) (update-secret! row)]
         [(equal? kind 'variable) (update-variable! row)]
         [else void])]
      [(equal? k "x") (delete-row! row)]
      [(equal? k "v") (when (equal? kind 'variable) (view-variable! row))]
      [else void])))
