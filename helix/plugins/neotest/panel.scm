;; panel.scm: the summary panel, a tree of test files, groups and tests docked on the right
;; (or the left).
;; Part of neotest, see neotest.scm.
;;
;; The editor is clipped to make room (set-editor-clip-right! / -left!), so the panel never
;; covers code.
;; It takes keys only while focused; Esc gives them back to the editor.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require "model.scm")
(require "runner.scm")
(require "output.scm")
(require "ui.scm")

(provide panel-open!
         panel-close!
         panel-toggle!
         panel-open?
         panel-focused?
         panel-focus!
         *panel-width*
         *panel-side*
         *on-panel-resize*
         show-node-output!)

(define COMPONENT-NAME "neotest-summary")

(define *panel-width* (box 42))
(define *panel-side* (box 'right))
;; Called with (side width) when the panel opens and (#f 0) when it closes, so a statusline
;; plugin can keep out of its way (moka-set-forest-clip! fits).
(define *on-panel-resize* (box (lambda (side width) void)))

(define *open?* (box #f))
(define *focused?* (box #f))
(define *cursor* (box 0))
(define *scroll* (box 0))
(define *height* (box 20))
;; key -> #t / #f when the user expanded or collapsed it
(define *expanded* (box (hash)))
(define *marked* (box (hash)))
(define *help?* (box #f))
(define *searching?* (box #f))
(define *pending-g?* (box #f))
;; The file to expand by default: the one focused when the panel opened.
(define *home-file* (box #f))

(define (panel-open?) (unbox *open?*))
(define (panel-focused?) (and (unbox *open?*) (unbox *focused?*)))

;;; --- rows ------------------------------------------------------------------------------

;; A row: (hash 'kind 'file/'node 'path 'node 'key 'depth 'has-children?)

(define (expanded? key default)
  (let ([v (hash-try-get (unbox *expanded*) key)])
    (cond [(equal? v 'open) #t] [(equal? v 'closed) #f] [else default])))

(define (file-default-open? path)
  (or (equal? path (unbox *home-file*)) (equal? (file-status path) 'fail)))

(define (node-rows path nodes depth)
  (apply append
         (map (lambda (n)
                (let* ([kids (hash-ref n 'children)]
                       [row (hash 'kind 'node 'path path 'node n 'key (hash-ref n 'key) 'depth depth 'has-children? (pair? kids))])
                  (if (and (pair? kids) (expanded? (hash-ref n 'key) #t))
                      (cons row (node-rows path kids (+ depth 1)))
                      (list row))))
              nodes)))

(define (rows)
  (apply append
         (map (lambda (p)
                (let* ([key (file-key p)]
                       [row (hash 'kind 'file 'path p 'node #f 'key key 'depth 0 'has-children? #t)])
                  (if (expanded? key (file-default-open? p))
                      (cons row (node-rows p (file-nodes p) 1))
                      (list row))))
              (file-paths))))

(define (row-status row)
  (if (equal? (hash-ref row 'kind) 'file) (file-status (hash-ref row 'path)) (node-status (hash-ref row 'node))))

(define (current-row rs)
  (and (pair? rs) (list-ref rs (max 0 (min (unbox *cursor*) (- (length rs) 1))))))

;;; --- drawing ---------------------------------------------------------------------------

(define (base-style)
  (let ([bg (style->bg (scope "ui.background"))]
        [text (scope "ui.text")])
    (if bg (style-bg text bg) text)))

(define (counts)
  (let loop ([ps (file-paths)] [p 0] [f 0] [s 0])
    (if (null? ps)
        (list p f s)
        (let inner ([ns (tree-nodes (file-nodes (car ps)))] [p p] [f f] [s s])
          (cond
            [(null? ns) (loop (cdr ps) p f s)]
            [(not (equal? (hash-ref (car ns) 'kind) 'test)) (inner (cdr ns) p f s)]
            [else
             (let ([st (hash-try-get (unbox *status*) (hash-ref (car ns) 'key))])
               (cond [(equal? st 'pass) (inner (cdr ns) (+ p 1) f s)]
                     [(equal? st 'fail) (inner (cdr ns) p (+ f 1) s)]
                     [(equal? st 'skip) (inner (cdr ns) p f (+ s 1))]
                     [else (inner (cdr ns) p f s)]))])))))

(define (row-label row root)
  (if (equal? (hash-ref row 'kind) 'file)
      (relative-to root (hash-ref row 'path))
      (hash-ref (hash-ref row 'node) 'name)))

(define help-lines
  (list "ret   expand / collapse, or jump"
        "l h   expand / collapse"
        "e E   expand all / collapse all"
        "i     jump to the test"
        "r     run the test, group or file"
        "A     run all tests of its project"
        "m     mark          R  run marked"
        "M     clear marks"
        "o     output of the test"
        "O     output of the last run"
        "J K   next / previous failure"
        "u     stop the run"
        "esc   back to the editor"
        "q     close"))

(define (render _state rect buffer)
  (when (unbox *open?*)
    (let* ([w (min (unbox *panel-width*) (- (area-width rect) 10))]
           [h (- (area-height rect) 1)]
           [right? (equal? (unbox *panel-side*) 'right)]
           [x (if right? (- (+ (area-x rect) (area-width rect)) w) (area-x rect))]
           [y (area-y rect)]
           [base (base-style)]
           [dim (fg-style base "ui.text.inactive" Color/Gray)]
           [border (fg-style base "ui.window" Color/Gray)]
           [title (style-with-bold (fg-style base "ui.text.focus" Color/Cyan))]
           [sel (let ([s (style->bg (scope (if (unbox *focused?*) "ui.menu.selected" "ui.cursorline.primary")))])
                  (if s (style-bg base s) (style-with-reversed base)))]
           [root (project-root)]
           [rs (rows)]
           [n (length rs)]
           [list-top (+ y 2)]
           [list-h (max 1 (- h 3))]
           [cur (max 0 (min (unbox *cursor*) (- n 1)))]
           [scroll (let ([s (unbox *scroll*)])
                     (cond [(< cur s) cur] [(>= cur (+ s list-h)) (+ (- cur list-h) 1)] [else s]))]
           [tick (unbox *tick*)])
      (set-box! *cursor* cur)
      (set-box! *scroll* scroll)
      (set-box! *height* list-h)
      (buffer/clear-with buffer (area x y w h) base)
      (keep-clip! rect w)
      (block/render buffer (area x y w h) (make-block base border (if right? "left" "right") "plain"))
      (let* ([c (counts)]
             [head (string-append " Tests" (if (unbox *focused?*) "" " (unfocused)"))])
        (frame-set-string! buffer (+ x 1) y (fit head (- w 2)) title)
        (let ([summary (string-append " ✔ " (number->string (car c)) "  ✘ " (number->string (cadr c)) "  ↓ " (number->string (caddr c)))])
          (frame-set-string! buffer (+ x 1) (+ y 1) (fit summary (- w 2)) dim)))
      (cond
        [(and (= n 0) (unbox *searching?*)) (frame-set-string! buffer (+ x 2) list-top "Searching for tests…" dim)]
        [(= n 0) (frame-set-string! buffer (+ x 2) list-top "No tests found" dim)]
        [else
         (let loop ([i 0])
           (when (and (< i list-h) (< (+ scroll i) n))
             (let* ([idx (+ scroll i)]
                    [row (list-ref rs idx)]
                    [ry (+ list-top i)]
                    [selected? (= idx cur)]
                    [rb (if selected? sel base)]
                    [st (row-status row)]
                    [indent (make-string (* 2 (hash-ref row 'depth)) #\space)]
                    [arrow (cond [(not (hash-ref row 'has-children?)) "  "]
                                 [(expanded? (hash-ref row 'key) (if (equal? (hash-ref row 'kind) 'file) (file-default-open? (hash-ref row 'path)) #t)) "▾ "]
                                 [else "▸ "])]
                    [icon (status-icon st tick)]
                    [marked? (hash-contains? (unbox *marked*) (hash-ref row 'key))]
                    [label (row-label row root)]
                    [label-st (cond [marked? (style-with-bold (fg-style rb "warning" Color/Yellow))]
                                    [(equal? (hash-ref row 'kind) 'file) (fg-style rb "ui.text.directory" Color/Blue)]
                                    [else rb])]
                    [inner-w (- w 2)]
                    [x0 (if right? (+ x 1) x)]
                    [prefix (string-append " " indent arrow)]
                    [px (+ x0 (string-length prefix))])
               (when selected? (buffer/clear-with buffer (area x0 ry (- w 1) 1) rb))
               (frame-set-string! buffer x0 ry (fit prefix inner-w) (fg-style rb "ui.text.inactive" Color/Gray))
               (when (< (+ (string-length prefix) 2) inner-w)
                 (frame-set-string! buffer px ry icon (status-style rb st))
                 (frame-set-string! buffer (+ px 2) ry (fit (string-append (if marked? "● " "") label) (- inner-w (string-length prefix) 2)) label-st)))
             (loop (+ i 1))))])
      (frame-set-string! buffer (+ x 1) (+ y h -1) (fit (if (unbox *focused?*) "r run  o output  m mark  ? help" "<space>ts focus") (- w 2)) dim)
      (when (unbox *help?*)
        (let* ([bw (min (- w 2) (+ 4 (apply max (map string-length help-lines))))]
               [bh (+ 2 (length help-lines))]
               [bx (+ x 1)]
               [by (+ y 2)])
          (draw-box! buffer bx by bw bh "keys" (scope "ui.popup") (scope "ui.popup") title)
          (let loop ([ls help-lines] [i 0])
            (when (pair? ls)
              (frame-set-string! buffer (+ bx 2) (+ by 1 i) (fit (car ls) (- bw 4)) (scope "ui.text"))
              (loop (cdr ls) (+ i 1)))))))))

;;; --- actions ---------------------------------------------------------------------------

(define (move! d)
  (let ([n (length (rows))])
    (set-box! *cursor* (max 0 (min (- n 1) (+ (unbox *cursor*) d))))))

(define (default-open? row)
  (if (equal? (hash-ref row 'kind) 'file) (file-default-open? (hash-ref row 'path)) #t))

(define (set-expanded! row v)
  (set-box! *expanded* (hash-insert (unbox *expanded*) (hash-ref row 'key) (if v 'open 'closed))))

(define (toggle! row)
  (when (hash-ref row 'has-children?)
    (set-expanded! row (not (expanded? (hash-ref row 'key) (default-open? row))))))

(define (collapse-or-parent! row)
  (if (and (hash-ref row 'has-children?) (expanded? (hash-ref row 'key) (default-open? row)))
      (set-expanded! row #f)
      ;; go to the parent row
      (let* ([rs (rows)] [d (hash-ref row 'depth)])
        (let loop ([i (- (unbox *cursor*) 1)])
          (when (>= i 0)
            (if (< (hash-ref (list-ref rs i) 'depth) d)
                (set-box! *cursor* i)
                (loop (- i 1))))))))

(define (set-all! open?)
  (define v (if open? 'open 'closed))
  (set-box! *expanded*
            (let loop ([ps (file-paths)] [h (hash)])
              (if (null? ps)
                  h
                  (loop (cdr ps)
                        (let inner ([ns (tree-nodes (file-nodes (car ps)))] [h (hash-insert h (file-key (car ps)) v)])
                          (if (null? ns) h (inner (cdr ns) (hash-insert h (hash-ref (car ns) 'key) v)))))))))

(define (jump! row)
  (let ([path (hash-ref row 'path)] [node (hash-ref row 'node)])
    (set-box! *focused?* #f)
    (helix.open path)
    (when node
      (helix.goto (number->string (+ 1 (hash-ref node 'line))))
      (helix.static.align_view_center))))

(define (run-row! row)
  (if (equal? (hash-ref row 'kind) 'file)
      (run-file! (hash-ref row 'path))
      (run-node! (hash-ref row 'path) (hash-ref row 'node))))

(define (toggle-mark! row)
  (let ([k (hash-ref row 'key)])
    (set-box! *marked* (if (hash-contains? (unbox *marked*) k) (hash-remove (unbox *marked*) k) (hash-insert (unbox *marked*) k #t)))))

;; Every marked row, in tree order, whether or not it is visible.
(define (marked-rows)
  (let ([m (unbox *marked*)])
    (apply append
           (map (lambda (p)
                  (append (if (hash-contains? m (file-key p)) (list (hash 'kind 'file 'path p 'node #f 'key (file-key p))) '())
                          (filter (lambda (x) x)
                                  (map (lambda (n) (and (hash-contains? m (hash-ref n 'key)) (hash 'kind 'node 'path p 'node n 'key (hash-ref n 'key))))
                                       (tree-nodes (file-nodes p))))))
                (file-paths)))))

(define (run-marked!)
  (let ([ms (marked-rows)])
    (if (null? ms)
        (set-error! "test: nothing is marked (m marks a test)")
        (for-each run-row! ms))))

(define (show-node-output! path node)
  (let* ([key (hash-ref node 'key)]
         [msg (hash-try-get (unbox *messages*) key)]
         [st (node-status node)]
         [title (string-join (hash-ref node 'names) " › ")])
    (cond
      [(and msg (not (equal? (trim msg) "")))
       (show-output! (string-append (status-icon st 0) " " title) msg #f)]
      [(and st (not (equal? (trim (unbox *log*)) "")))
       (show-output! (string-append (status-icon st 0) " " title " (last run)") (unbox *log*) #t)]
      [else (set-status! "test: no output for this test yet")])))

(define (output-row! row)
  (if (equal? (hash-ref row 'kind) 'file)
      (show-output! "Last run" (unbox *log*) #t)
      (show-node-output! (hash-ref row 'path) (hash-ref row 'node))))

(define (jump-failure! d)
  (let* ([rs (rows)] [n (length rs)])
    (let loop ([i (+ (unbox *cursor*) d)])
      (when (and (>= i 0) (< i n))
        (if (and (equal? (hash-ref (list-ref rs i) 'kind) 'node)
                 (equal? (row-status (list-ref rs i)) 'fail)
                 (not (hash-ref (list-ref rs i) 'has-children?)))
            (set-box! *cursor* i)
            (loop (+ i d)))))))

(define (handle-event _state event)
  (cond
    [(not (unbox *open?*)) event-result/ignore]
    [(not (unbox *focused?*)) event-result/ignore]
    [(not (key-event? event)) event-result/consume]
    [(unbox *help?*) (set-box! *help?* #f) event-result/consume]
    [else
     (let* ([k (key-name event)]
            [rs (rows)]
            [row (current-row rs)]
            [g? (unbox *pending-g?*)])
       (set-box! *pending-g?* #f)
       (cond
         [(not k) void]
         [(member k '("j" "down")) (move! 1)]
         [(member k '("k" "up")) (move! -1)]
         [(member k '("C-d" "pgdn")) (move! (quotient (unbox *height*) 2))]
         [(member k '("C-u" "pgup")) (move! (- (quotient (unbox *height*) 2)))]
         [(and g? (equal? k "g")) (set-box! *cursor* 0)]
         [(equal? k "g") (set-box! *pending-g?* #t)]
         [(member k '("G" "end")) (set-box! *cursor* (max 0 (- (length rs) 1)))]
         [(equal? k "home") (set-box! *cursor* 0)]
         [(member k '("esc" "A-h" "A-l" "C-h" "C-l")) (set-box! *focused?* #f)]
         [(equal? k "q") (panel-close!)]
         [(equal? k "?") (set-box! *help?* #t)]
         [(equal? k "e") (set-all! #t)]
         [(equal? k "E") (set-all! #f) (set-box! *cursor* 0)]
         [(equal? k "M") (set-box! *marked* (hash))]
         [(equal? k "R") (run-marked!)]
         [(equal? k "u") (stop!)]
         [(equal? k "O") (show-output! "Last run" (unbox *log*) #t)]
         [(equal? k "J") (jump-failure! 1)]
         [(equal? k "K") (jump-failure! -1)]
         [(not row) void]
         [(member k '("ret" "tab")) (if (hash-ref row 'has-children?) (toggle! row) (jump! row))]
         [(member k '("l" "right")) (when (hash-ref row 'has-children?) (set-expanded! row #t))]
         [(member k '("h" "left")) (collapse-or-parent! row)]
         [(equal? k "i") (jump! row)]
         [(equal? k "r") (run-row! row)]
         [(equal? k "A") (run-all! (hash-ref row 'path))]
         [(equal? k "m") (toggle-mark! row) (move! 1)]
         [(equal? k "o") (output-row! row)]
         [else void])
       event-result/consume)]))

;;; --- open / close ----------------------------------------------------------------------

(define *clip* (box 0))

(define (set-clip! width)
  (set-box! *clip* width)
  (if (equal? (unbox *panel-side*) 'right) (set-editor-clip-right! width) (set-editor-clip-left! width)))

(define (resize! side width)
  (set-clip! width)
  (with-handler (lambda (_) void) ((unbox *on-panel-resize*) side width)))

;; Docked terminals (steel-pty) set the right clip too and reset it to 0 when they close. When
;; the editor has grown under the panel, take the room back.
(define (keep-clip! rect w)
  (let ([ed (editor-focused-buffer-area)])
    (when (and ed (> (unbox *clip*) 0))
      (if (equal? (unbox *panel-side*) 'right)
          (when (> (+ (area-x ed) (area-width ed)) (- (+ (area-x rect) (area-width rect)) w))
            (enqueue-thread-local-callback (lambda () (when (unbox *open?*) (set-clip! (unbox *clip*))))))
          (when (< (area-x ed) w)
            (enqueue-thread-local-callback (lambda () (when (unbox *open?*) (set-clip! (unbox *clip*))))))))))

;; Put the cursor on the row of `path` (and the node at `line` in it, when known).
(define (reveal! path line)
  (let* ([entry (hash-try-get (unbox *files*) path)]
         [node (and entry line (node-at-line (hash-ref entry 'nodes) line))])
    (when entry
      (set-box! *expanded* (hash-insert (unbox *expanded*) (file-key path) 'open))
      (let ([target (if node (hash-ref node 'key) (file-key path))])
        (let loop ([rs (rows)] [i 0])
          (when (pair? rs)
            (if (equal? (hash-ref (car rs) 'key) target)
                (set-box! *cursor* i)
                (loop (cdr rs) (+ i 1)))))))))

(define (panel-open!)
  (let* ([doc (editor->doc-id (editor-focus))]
         [path (editor-document->path doc)]
         [line (helix.static.get-current-line-number)])
    (when (string? path) (set-box! *home-file* path))
    (load-buffer-tree! doc)
    (unless (unbox *open?*)
      (set-box! *open?* #t)
      (resize! (unbox *panel-side*) (unbox *panel-width*))
      (push-component! (new-component! COMPONENT-NAME
                                       (box #f)
                                       render
                                       (hash "handle_event" handle-event
                                             "cursor" (lambda (_ _r) #f)
                                             "required_size" (lambda (_ size) size))))
      (set-box! *searching?* #t)
      (discover! (project-root)
                 (lambda ()
                   (set-box! *searching?* #f)
                   (when (string? path) (reveal! path line)))))
    (set-box! *focused?* #t)
    (when (string? path) (reveal! path line))))

(define (panel-focus!) (when (unbox *open?*) (set-box! *focused?* #t)))

(define (panel-close!)
  (when (unbox *open?*)
    (set-box! *open?* #f)
    (set-box! *focused?* #f)
    (set-box! *help?* #f)
    (pop-last-component-by-name! COMPONENT-NAME)
    (resize! #f 0)
    (set-box! *clip* 0)))

;; Closed: open and focus. Open but unfocused: focus. Focused: close.
(define (panel-toggle!)
  (cond
    [(not (unbox *open?*)) (panel-open!)]
    [(not (unbox *focused?*)) (panel-open!)]
    [else (panel-close!)])
  void)
