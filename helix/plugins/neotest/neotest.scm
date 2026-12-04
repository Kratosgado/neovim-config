;; neotest: a port of neotest (nvim-neotest/neotest) to Helix's Steel plugin system.
;;
;; Runs the test under the cursor, the file, or the whole project: jest and vitest, pytest,
;; go test, cargo test, and dart or flutter test. Results show in a summary panel docked on the
;; left (a tree of files, groups and tests you can run and jump from) and in a floating output
;; window. See README.md.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/neotest/neotest.scm")
;;
;; Commands: :test-nearest, :test-file, :test-all, :test-last, :test-stop, :test-summary,
;;           :test-output, :test-output-last

(require "helix/editor.scm")
(require "helix/misc.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require "model.scm")
(require "runner.scm")
(require "output.scm")
(require "panel.scm")

(provide test-nearest
         test-file
         test-all
         test-last
         test-stop
         test-summary
         test-output
         test-output-last
         neotest-configure!)

;;@doc
;; Change neotest options. All keywords are optional.
;;   #:save-first?      write a modified buffer before running (#t)
;;   #:panel-width      width of the summary panel (42)
;;   #:panel-side       'right or 'left ('right)
;;   #:on-panel-resize  called with (side width) / (#f 0) when the panel opens / closes
(define (neotest-configure! #:save-first? [save-first? (unbox *save-first?*)]
                            #:panel-width [width (unbox *panel-width*)]
                            #:panel-side [side (unbox *panel-side*)]
                            #:on-panel-resize [on-resize (unbox *on-panel-resize*)])
  (set-box! *save-first?* save-first?)
  (set-box! *panel-width* width)
  (set-box! *panel-side* side)
  (set-box! *on-panel-resize* on-resize))

(set-box! *on-change* (lambda () (helix.redraw)))

(define (focused-doc) (editor->doc-id (editor-focus)))

(define (focused-path)
  (let ([p (editor-document->path (focused-doc))]) (and (string? p) p)))

;; The tree entry of the focused buffer, parsed from its current text, or #f after an error.
(define (focused-entry)
  (let ([path (focused-path)])
    (cond
      [(not path) (set-error! "test: this buffer has no file") #f]
      [(not (file-info path)) (set-error! (string-append "test: no test runner for " path)) #f]
      [else (or (load-buffer-tree! (focused-doc)) (hash 'nodes '()))])))

(define (nearest-node entry)
  (node-at-line (hash-ref entry 'nodes) (helix.static.get-current-line-number)))

;;@doc
;; Run the nearest test
(define (test-nearest)
  (let ([entry (focused-entry)])
    (when entry
      (let ([node (nearest-node entry)])
        (unless node (set-status! "test: no test at the cursor, running the file"))
        (run-node! (focused-path) node)))))

;;@doc
;; Run the tests in this file
(define (test-file)
  (when (focused-entry) (run-file! (focused-path))))

;;@doc
;; Run all tests
(define (test-all)
  (when (focused-entry) (run-all! (focused-path))))

;;@doc
;; Run the last test again
(define (test-last) (run-last!))

;;@doc
;; Stop the running tests
(define (test-stop) (stop!))

;;@doc
;; Toggle the test summary panel
(define (test-summary) (panel-toggle!))

;;@doc
;; Show the nearest test's output
(define (test-output)
  (let* ([path (focused-path)]
         [entry (and path (file-info path) (load-buffer-tree! (focused-doc)))]
         [node (and entry (nearest-node entry))])
    (if node
        (show-node-output! path node)
        (test-output-last))))

;;@doc
;; Show the last run's output
(define (test-output-last)
  (if (equal? (trim (unbox *log*)) "")
      (set-error! "test: no output yet")
      (show-output! "Last run" (unbox *log*) #t)))

;; Keep the tree in step with saved test files.
(register-hook 'document-saved
               (lambda (doc-id)
                 (enqueue-thread-local-callback
                  (lambda ()
                    (let ([p (editor-document->path doc-id)])
                      (when (and (string? p) (file-info p))
                        (load-buffer-tree! doc-id)
                        (helix.redraw)))))))
