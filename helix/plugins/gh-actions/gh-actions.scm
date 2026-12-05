;; gh-actions: a VSCode-style GitHub Actions panel for Helix, driven by the gh CLI.
;;
;; A panel docked on the right (about 40% of the screen) shows a tree of Workflows > Runs >
;; Jobs > Steps with colored status icons, then Secrets, Variables and Environments. Runs in
;; progress refresh by themselves. Logs open in a buffer; runs can be re-run, cancelled, deleted
;; and opened in the browser; workflows can be dispatched (it asks the ref and each input),
;; enabled and disabled; secrets and variables can be added, updated, deleted and copied.
;; Secret values go to gh on stdin and are never shown or logged.
;;
;; The panel draws its own prompts and reads its own keys (ui.scm, keys.scm and render.scm
;; follow mini-files), so every key can be changed in keys.scm.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/gh-actions/gh-actions.scm")
;;
;; Commands: :gh-actions-toggle, :gh-actions-open, :gh-actions-close, :gh-actions-refresh,
;; :gh-actions-runs, :gh-actions-logs, :gh-actions-dispatch, :gh-actions-secrets,
;; :gh-actions-variables, :gh-actions-rerun
;;
;; Options (all optional), with the defaults:
;;
;;   (gh-actions-configure! #:width-fraction 0.4 #:refresh-seconds 5)

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "model.scm")
(require "state.scm")
(require "actions.scm")
(require "render.scm")
(require "keys.scm")

(provide gh-actions-toggle
         gh-actions-open
         gh-actions-close
         gh-actions-refresh
         gh-actions-runs
         gh-actions-logs
         gh-actions-dispatch
         gh-actions-secrets
         gh-actions-variables
         gh-actions-rerun
         gh-actions-configure!)

;;@doc
;; Change gh-actions options. All keywords are optional.
(define (gh-actions-configure! #:width-fraction [fraction (unbox *width-fraction*)]
                               #:refresh-seconds [seconds (unbox *refresh-seconds*)])
  (set-box! *width-fraction* fraction)
  (set-box! *refresh-seconds* seconds))

;;; --- open / close ----------------------------------------------------------------------

(define (panel-open!)
  (unless (unbox *open?*)
    (set-box! *open?* #t)
    (set-box! *mode* 'tree)
    (when (null? (unbox *expanded*)) (set-box! *expanded* (default-expanded)))
    (set-clip! (desired-width (editor-width)))
    (push-component! (new-component! COMPONENT-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event" handle-event
                                           "cursor" (lambda (_ _r) #f)
                                           "required_size" (lambda (_ size) size))))
    (refresh-all! #f))
  (set-box! *focused?* #t))

(define (panel-close!)
  (when (unbox *open?*)
    (set-box! *open?* #f)
    (set-box! *focused?* #f)
    (set-box! *mode* 'tree)
    (set-box! *input-text* "")
    (set-box! *input-spec* #f)
    (pop-last-component-by-name! COMPONENT-NAME)
    (set-clip! 0)))

(set-box! *on-close* panel-close!)

;; The width of the screen, for the first clip: the render keeps it right from then on.
(define (editor-width)
  (let ([a (editor-focused-buffer-area)])
    (if a (+ (area-width a) (unbox *clip*)) 120)))

;;@doc
;; Toggle the GitHub Actions panel: open it, focus it, or close it when focused
(define (gh-actions-toggle)
  (cond
    [(not (unbox *open?*)) (panel-open!)]
    [(not (unbox *focused?*)) (set-box! *focused?* #t)]
    [else (panel-close!)])
  void)

;;@doc
;; Open the GitHub Actions panel and focus it
(define (gh-actions-open)
  (panel-open!)
  (set-box! *focused?* #t)
  void)

;;@doc
;; Close the GitHub Actions panel
(define (gh-actions-close)
  (panel-close!)
  void)

;;@doc
;; Load workflows, runs, secrets and variables from GitHub again
(define (gh-actions-refresh)
  (when (unbox *open?*) (refresh-all! #f))
  void)

;;@doc
;; Show the workflows and their runs in the panel
(define (gh-actions-runs)
  (panel-open!)
  (jump-section! "workflows")
  void)

;;@doc
;; Open the log of the run under the panel cursor, or of the latest run
(define (gh-actions-logs)
  (let ([row (and (unbox *open?*) (current-row (visible-rows)))])
    (show-logs! row #f)
    void))

;;@doc
;; Dispatch the workflow under the panel cursor (asks the ref and its inputs)
(define (gh-actions-dispatch)
  (panel-open!)
  (let ([row (current-row (visible-rows))])
    (if row
        (dispatch-row! row)
        (message! 'error "gh-actions: select a workflow in the panel, then press d"))
    void))

;;@doc
;; Show the secrets of the repository in the panel
(define (gh-actions-secrets)
  (panel-open!)
  (jump-section! "secrets")
  void)

;;@doc
;; Show the variables of the repository in the panel
(define (gh-actions-variables)
  (panel-open!)
  (jump-section! "variables")
  void)

;;@doc
;; Re-run the run under the panel cursor, or the latest run (asks first)
(define (gh-actions-rerun)
  (panel-open!)
  (rerun! (current-row (visible-rows)) #f)
  void)
