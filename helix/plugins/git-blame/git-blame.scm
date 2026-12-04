;; git-blame: a port of git-blame.nvim (f-person/git-blame.nvim) to Helix's Steel plugin system.
;;
;; Shows who last changed the cursor line, as an inlay hint at the end of the line, set up
;; like lua/plugins/git.lua: on at startup, the same message template and date format.
;; Unsaved buffers are blamed as they are (`--contents`), so the hint stays on the right line
;; while editing, and changed lines show "Not Committed Yet".
;;
;; Load it from init.scm:
;;
;;   (require "plugins/git-blame/git-blame.scm")
;;
;; Commands: :git-blame-toggle, :git-blame-enable, :git-blame-disable, :git-blame-copy-sha
;;
;; Options (all optional), with the Neovim values as defaults:
;;
;;   (git-blame-configure! #:enabled? #t
;;                         #:message-template " <summary> • <date> • <author> • <<sha>>"
;;                         #:date-format "%m-%d-%Y %H:%M:%S"
;;                         #:message-when-not-committed "  Not Committed Yet"
;;                         #:delay 250)
;;
;; Template fields: <author> <committer> <date> <committer-date> <summary> <sha>.
;; Date format: os.date tokens (%Y %m %d %H %M %S %b %a %c ...) and %r for "2 days ago".
;;
;; Helix only has one kind of end-of-line virtual text, the inlay hints LSP servers fill, so
;; the blame shares them. See plugins/git-blame/README.md for what that means.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require (prefix-in helix.static. "helix/static.scm"))
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require-builtin helix/core/text as text.)
(require-builtin steel/time)
(require "plugins/git-blame/model.scm")

(provide git-blame-toggle
         git-blame-enable
         git-blame-disable
         git-blame-copy-sha
         git-blame-configure!)

;;; --- options ---------------------------------------------------------------------------

(define *enabled?* #t)
(define *template* " <summary> • <date> • <author> • <<sha>>")
(define *date-format* "%m-%d-%Y %H:%M:%S")
(define *not-committed* "  Not Committed Yet")
(define *delay* 250)

;;@doc
;; Change git-blame options. All keywords are optional.
(define (git-blame-configure! #:enabled? [enabled? *enabled?*]
                              #:message-template [template *template*]
                              #:date-format [date-format *date-format*]
                              #:message-when-not-committed [not-committed *not-committed*]
                              #:delay [delay *delay*])
  (set! *template* template)
  (set! *date-format* date-format)
  (set! *not-committed* not-committed)
  (set! *delay* delay)
  (if enabled? (git-blame-enable) (git-blame-disable)))

;;; --- state -----------------------------------------------------------------------------

;; Bumped on every cursor-line change, edit, mode switch and toggle. A blame started under an
;; older generation is dropped when it finishes.
(define *gen* 0)
;; Where the cursor was when the current generation started: (list doc-key view line).
(define *target* #f)
;; The hint on screen: (hash 'key doc-key 'view view 'idx char-index 'text text 'info info), or #f.
(define *shown* #f)
;; Hints left in views that lost focus before they could be removed: list of such hashes.
(define *orphans* '())
;; doc-key -> instant its language servers were first seen ready.
(define *ready-since* (hash))
;; When the current generation started, and whether a key press started it.
(define *refresh-at* (instant/now))
(define *by-key?* #f)
;; Caches filled on the main thread: dir -> repo root (or 'none), sha -> UTC offset seconds.
(define *roots* (hash))
(define *offsets* (hash))

(define (doc-key doc-id) (doc-id->usize doc-id))
(define (focused-view) (editor-focus))
(define (focused-doc) (editor->doc-id (focused-view)))
(define (same-place? h key view) (and (equal? (hash-ref h 'key) key) (equal? (hash-ref h 'view) view)))

(define (insert-mode?) (equal? (editor-mode) (string->editor-mode "insert")))

;; Helix asks language servers for inlay hints only when the editor goes idle after a key
;; press, and skips views that already have a hint set with the current range. If our hint
;; created that set, the servers' hints would never be requested. So without an existing set,
;; ours is only added once a key press happened after the servers were ready: Helix has sent
;; its request by then, and the response replaces the set (reassert-later! puts ours back).
(define NO-HINT-INDEX 1099511627776)

;; #t when the focused view already has an inlay hint set. remove-inlay-hint returns #f only
;; when there is none, and removes nothing at an index no hint can have.
(define (hint-set-exists?) (remove-inlay-hint NO-HINT-INDEX ""))

(define (safe-to-add? key)
  (or (hint-set-exists?)
      (null? (get-active-lsp-clients))
      (let ([ready (hash-try-get *ready-since* key)])
        (and ready *by-key?* (> (duration->millis (instant/elapsed ready)) (duration->millis (instant/elapsed *refresh-at*)))))))

(define (lsp-ready?)
  (let loop ([cs (get-active-lsp-clients)])
    (cond
      [(null? cs) #t]
      [(lsp-client-initialized? (car cs)) (loop (cdr cs))]
      [else #f])))

;;; --- hints -----------------------------------------------------------------------------

;; Character index of the end of `line` (before its line break).
(define (line-end-index rope line)
  (let* ([lines (text.rope-len-lines rope)]
         [len (text.rope-len-chars rope)])
    (if (>= (+ line 1) lines)
        len
        (let* ([next (text.rope-line->char rope (+ line 1))]
               [end (- next 1)])
          (if (and (> end 0) (equal? (text.rope-char-ref rope (- end 1)) #\return)) (- end 1) end)))))

;; Remove the shown hint if it is in the focused view; otherwise keep it as an orphan.
(define (hide!)
  (when *shown*
    (let ([key (doc-key (focused-doc))]
          [view (focused-view)])
      (if (same-place? *shown* key view)
          (remove-inlay-hint (hash-ref *shown* 'idx) (hash-ref *shown* 'text))
          (set! *orphans* (cons *shown* *orphans*))))
    (set! *shown* #f)))

;; Remove orphans that belong to the focused view.
(define (sweep-orphans!)
  (let ([key (doc-key (focused-doc))]
        [view (focused-view)])
    (set! *orphans*
          (filter (lambda (h)
                    (if (same-place? h key view)
                        (begin
                          (remove-inlay-hint (hash-ref h 'idx) (hash-ref h 'text))
                          #f)
                        #t))
                  *orphans*))))

(define (show! key view line text info)
  (let* ([rope (editor->text (focused-doc))]
         [idx (and (< line (text.rope-len-lines rope)) (line-end-index rope line))])
    (when idx
      (add-inlay-hint idx text)
      (set! *shown* (hash 'key key 'view view 'idx idx 'text text 'info info))
      (helix.redraw))))

;; LSP inlay hint responses replace every hint in the view, ours included. Put ours back a
;; few times after showing it, as long as nothing else happened meanwhile.
(define (reassert-later! g)
  (for-each (lambda (ms)
              (enqueue-thread-local-callback-with-delay
               ms
               (lambda ()
                 (when (and (= g *gen*) *shown* (same-place? *shown* (doc-key (focused-doc)) (focused-view)))
                   (let ([h *shown*])
                     (remove-inlay-hint (hash-ref h 'idx) (hash-ref h 'text))
                     (set! *shown* #f)
                     (show! (hash-ref h 'key) (hash-ref h 'view) (list-ref *target* 2) (hash-ref h 'text) (hash-ref h 'info)))))))
            '(400 1200 3000)))

;;; --- git -------------------------------------------------------------------------------

;; Run a program and return its stdout, or #f when it can't start or exits non-zero.
(define (capture program args)
  (with-handler
   (lambda (_) #f)
   (let* ([child (Ok->value (~> (command "sh" (append (list "-c" "exec \"$@\" 2>/dev/null </dev/null" "sh" program) args))
                                with-stdout-piped
                                spawn-process))]
          [out (read-port-to-string (child-stdout child))]
          [status (wait child)])
     (and (Ok? status) (equal? (Ok->value status) 0) out))))

(define (tmp-dir)
  (let ([d (with-handler (lambda (_) #f) (env-var "XDG_RUNTIME_DIR"))])
    (if (and (string? d) (path-exists? d)) d "/tmp")))

;; Runs on a worker thread: only reads its arguments, returns a result hash.
(define (blame-job path line root contents tmp offsets)
  (let* ([root (or root (let ([out (capture "git" (list "-C" (parent-name path) "rev-parse" "--show-toplevel"))])
                          (if out (trim out) 'none)))])
    (if (eq? root 'none)
        (hash 'root 'none 'info #f)
        (let* ([contents-args (if contents
                                  (begin
                                    (let ([port (open-output-file tmp #:exists 'truncate)])
                                      (write-string contents port)
                                      (close-output-port port))
                                    (list "--contents" tmp))
                                  '())]
               [n (number->string (+ line 1))]
               [out (capture "git"
                             (append (list "-C" root "blame" "--porcelain" "-w" "-L" (string-append n "," n))
                                     contents-args
                                     (list "--" path)))]
               [_ (when contents (with-handler (lambda (_) void) (delete-file! tmp)))]
               [info (and out (parse-porcelain out))]
               [sha (and info (hash-ref info 'sha))]
               [offset (and info
                            (or (hash-try-get offsets sha)
                                (let ([z (capture "date" (list "-d" (string-append "@" (number->string (hash-ref info 'author-time))) "+%z"))])
                                  (if z (parse-tz-offset z) 0))))])
          (hash 'root root 'info info 'offset offset)))))

;;; --- scheduling ------------------------------------------------------------------------

(define (current-target)
  (list (doc-key (focused-doc)) (focused-view) (helix.static.get-current-line-number)))

;; Hide the hint now and blame the cursor line once it has stayed put for *delay* ms.
(define (refresh! . by-key)
  (set! *gen* (+ *gen* 1))
  (set! *refresh-at* (instant/now))
  (set! *by-key?* (or (null? by-key) (car by-key)))
  (hide!)
  (sweep-orphans!)
  (set! *target* (current-target))
  (when (and *enabled?* (not (insert-mode?)))
    (let ([g *gen*])
      (enqueue-thread-local-callback-with-delay *delay* (lambda () (when (= g *gen*) (start! g)))))))

(define (start! g . tries)
  (let* ([doc (focused-doc)]
         [key (doc-key doc)]
         [path (editor-document->path doc)]
         [tries (if (null? tries) 0 (car tries))]
         [retry! (lambda ()
                   (when (< tries 20)
                     (enqueue-thread-local-callback-with-delay 500 (lambda () (when (= g *gen*) (start! g (+ tries 1)))))))])
    (when (and (lsp-ready?) (not (hash-contains? *ready-since* key)))
      (set! *ready-since* (hash-insert *ready-since* key (instant/now))))
    (cond
      [(not (string? path)) void]
      [(not (lsp-ready?)) (retry!)]
      [(not (safe-to-add? key)) (retry!)]
      [else
       (let* ([dir (parent-name path)]
              [root (hash-try-get *roots* dir)]
              [contents (and (editor-document-dirty? doc) (text.rope->string (editor->text doc)))]
              [tmp (string-append (tmp-dir) "/hx-git-blame-" (number->string g) ".tmp")]
              [line (list-ref *target* 2)]
              [offsets *offsets*])
         (unless (eq? root 'none)
           (spawn-native-thread
            (lambda ()
              (let ([result (blame-job path line root contents tmp offsets)])
                (hx.with-context (lambda () (finish! g dir result))))))))])))

(define (finish! g dir result)
  (set! *roots* (hash-insert *roots* dir (hash-ref result 'root)))
  (let ([info (hash-ref result 'info)])
    (when info
      (set! *offsets* (hash-insert *offsets* (hash-ref info 'sha) (hash-ref result 'offset)))
      (when (and (= g *gen*) *enabled?* (not (insert-mode?)) (equal? *target* (current-target)))
        (let* ([offset (hash-ref result 'offset)]
               [now (current-second)]
               [text (render-message *template* *not-committed* info (lambda (t) (format-date *date-format* t offset now)))])
          (show! (list-ref *target* 0) (list-ref *target* 1) (list-ref *target* 2) text info)
          (reassert-later! g))))))

;;; --- keeping the hint index right across edits -----------------------------------------

;; Longest k <= limit with (slice a 0 k) = (slice b 0 k), by bisection on native slices.
(define (common-prefix a b limit)
  (let loop ([lo 0] [hi limit])
    (if (>= lo hi)
        lo
        (let ([mid (quotient (+ lo hi 1) 2)])
          (if (equal? (text.rope->string (text.rope->slice a 0 mid)) (text.rope->string (text.rope->slice b 0 mid)))
              (loop mid hi)
              (loop lo (- mid 1)))))))

(define (common-suffix a b limit)
  (let ([la (text.rope-len-chars a)]
        [lb (text.rope-len-chars b)])
    (let loop ([lo 0] [hi limit])
      (if (>= lo hi)
          lo
          (let ([mid (quotient (+ lo hi 1) 2)])
            (if (equal? (text.rope->string (text.rope->slice a (- la mid) la))
                        (text.rope->string (text.rope->slice b (- lb mid) lb)))
                (loop mid hi)
                (loop lo (- mid 1))))))))

;; Where Helix moved an inlay hint at `idx` when `old` became `new` (one contiguous change,
;; mapped with Assoc::After like Helix's ChangeSet::map_pos).
(define (mapped-index old new idx)
  (let* ([lo (text.rope-len-chars old)]
         [ln (text.rope-len-chars new)]
         [p (common-prefix old new (min lo ln))]
         [s (common-suffix old new (- (min lo ln) p))]
         [del-end (- lo s)]
         [delta (- ln lo)])
    (cond
      [(> p idx) idx] ; change after the hint
      [(and (= p idx) (> del-end idx)) idx] ; change starts at the hint and deletes after it
      [(<= del-end idx) (+ idx delta)] ; change before the hint, or an insertion at it
      [else (- ln s)]))) ; the hint was inside the deleted text

(define (on-document-changed doc-id old-text)
  (when (and *shown* (equal? (hash-ref *shown* 'key) (doc-key doc-id)))
    (let ([new-text (editor->text doc-id)])
      (set! *shown* (hash-insert *shown* 'idx (mapped-index old-text new-text (hash-ref *shown* 'idx))))))
  (refresh!))

;;; --- hooks -----------------------------------------------------------------------------

(define (on-selection-changed)
  (unless (and *target* (equal? *target* (current-target)))
    (refresh!)))

(register-hook 'selection-did-change (lambda (_view) (on-selection-changed)))
(register-hook 'document-changed (lambda (doc-id old-text) (on-document-changed doc-id old-text)))
(register-hook 'on-mode-switch (lambda (_event) (refresh!)))
;; Fires after focus moved: blame wherever the cursor is now.
(register-hook 'document-focus-lost (lambda (_doc) (enqueue-thread-local-callback refresh!)))
(register-hook 'document-opened (lambda (_doc) (enqueue-thread-local-callback refresh!)))
(register-hook 'document-saved (lambda (_doc) (enqueue-thread-local-callback refresh!)))

;;; --- commands --------------------------------------------------------------------------

;;@doc
;; Turn the blame hint on or off.
(define (git-blame-toggle)
  (if *enabled?* (git-blame-disable) (git-blame-enable)))

;;@doc
;; Show the blame hint.
(define (git-blame-enable)
  (set! *enabled?* #t)
  (set! *target* #f)
  (refresh!))

;;@doc
;; Hide the blame hint.
(define (git-blame-disable)
  (set! *enabled?* #f)
  (refresh!))

;;@doc
;; Copy the full SHA of the cursor line's commit to the clipboard.
(define (git-blame-copy-sha)
  (let ([info (and *shown* (hash-ref *shown* 'info))])
    (cond
      [(not info) (set-error! "git-blame: no blame for this line yet")]
      [(uncommitted? info) (set-error! "git-blame: line is not committed yet")]
      [else
       (set-register! #\+ (list (hash-ref info 'sha)))
       (set-status! (string-append "git-blame: copied " (substring (hash-ref info 'sha) 0 7)))])))

(enqueue-thread-local-callback (lambda () (refresh! #f)))
